// FastSign C API over upstream zsign. See include/zsign_api.h.

#include "zsign_api.h"

#include "common.h"
#include "archive.h"
#include "bundle.h"
#include "macho.h"
#include "openssl.h"

#include <openssl/bio.h>
#include <openssl/cms.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/ocsp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/provider.h>
#include <openssl/sha.h>
#include <openssl/x509v3.h>

#include <cerrno>
#include <cstring>
#include <mutex>
#include <zlib.h>
#include <sys/mman.h>
#include <time.h>

namespace {

std::mutex g_lock;

struct LogCapture {
    zs_log_fn user = nullptr;
    void* userCtx = nullptr;
    string lastError;
    int errors = 0;
    int warnings = 0;
    bool noSpace = false;   // B22: an error said the disk is full (zsign logs strerror on every failed write)
};

string Clean(const char* msg)
{
    string s = msg ? msg : "";
    while (!s.empty() && (s.back() == '\n' || s.back() == '\r' || s.back() == ' ' || s.back() == '\t')) s.pop_back();
    size_t start = 0;
    while (start < s.size() && (s[start] == '>' || s[start] == ' ' || s[start] == '\t')) start++;
    s = s.substr(start);
    ZUtil::StringReplace(s, "\t", " ");
    return s;
}

void Sink(int level, const char* msg, void* ctx)
{
    LogCapture* cap = (LogCapture*)ctx;
    if (!cap) return;
    string s = Clean(msg);
    if (s.empty()) return;
    if (level == ZLog::E_ERROR) {
        cap->errors++;
        cap->lastError = s;
        if (s.find(strerror(ENOSPC)) != string::npos || s.find(strerror(EDQUOT)) != string::npos) cap->noSpace = true;
    } else if (level == ZLog::E_WARN) {
        cap->warnings++;
    }
    if (cap->user) cap->user(level, s.c_str(), cap->userCtx);
}

// Installs the capture sink for the lifetime of one API call (caller holds g_lock).
struct Scope {
    LogCapture cap;
    explicit Scope(zs_log_fn fn = nullptr, void* ctx = nullptr)
    {
        cap.user = fn;
        cap.userCtx = ctx;
        ZLog::SetLogLever(ZLog::E_INFO);
        ZLog::SetSink(Sink, &cap);
    }
    ~Scope() { ZLog::SetSink(Sink, nullptr); }
};

void SetErr(zs_error* err, const string& reason, const string& file = "")
{
    if (!err) return;
    snprintf(err->reason, sizeof(err->reason), "%s", reason.c_str());
    snprintf(err->file, sizeof(err->file), "%s", file.c_str());
}

// B22: a full disk is its own error, whatever failed first, so the app can say "free up space" and not "damaged".
bool NoSpace(zs_error* err, const LogCapture& cap)
{
    if (!cap.noSpace) return false;
    SetErr(err, "The device ran out of storage space.", "");
    return true;
}

// Splits a zsign message into reason + file relative to appFolder.
void SetErrFromLog(zs_error* err, const string& msg, const string& appFolder, const string& fallback)
{
    string reason = msg.empty() ? fallback : msg;
    string file;
    string root = appFolder;
    if (!root.empty()) {
        size_t pos = reason.find(root);
        if (pos != string::npos) {
            file = reason.substr(pos + root.size());
            while (!file.empty() && file[0] == '/') file.erase(0, 1);
            if (file.empty()) file = "/";
            reason = reason.substr(0, pos);
            while (!reason.empty() && (reason.back() == ' ' || reason.back() == ':' || reason.back() == '!')) {
                if (reason.back() == '!') { break; }
                reason.pop_back();
            }
        }
    }
    SetErr(err, reason, file);
}

void LoadProviders()
{
    static std::once_flag once;
    std::call_once(once, [] {
        OSSL_PROVIDER_load(NULL, "default");
        OSSL_PROVIDER_load(NULL, "legacy");
    });
}

bool ReadAll(const char* path, string& out) { return ZFile::ReadFile(path, out); }

int64_t AsnTimeToUnix(const ASN1_TIME* t)
{
    if (!t) return 0;
    struct tm tmv;
    memset(&tmv, 0, sizeof(tmv));
    if (1 != ASN1_TIME_to_tm(t, &tmv)) return 0;
    return (int64_t)timegm(&tmv);
}

void FillCert(X509* cert, zs_identity* out)
{
    X509_NAME* subj = X509_get_subject_name(cert);
    int idx = X509_NAME_get_index_by_NID(subj, NID_commonName, -1);
    if (idx >= 0) {
        ASN1_STRING* data = X509_NAME_ENTRY_get_data(X509_NAME_get_entry(subj, idx));
        unsigned char* utf8 = NULL;
        int n = ASN1_STRING_to_UTF8(&utf8, data);
        if (n > 0) snprintf(out->common_name, sizeof(out->common_name), "%.*s", n, (const char*)utf8);
        OPENSSL_free(utf8);
    }
    BIGNUM* bn = ASN1_INTEGER_to_BN(X509_get0_serialNumber(cert), NULL);
    if (bn) {
        char* hex = BN_bn2hex(bn);
        if (hex) { snprintf(out->serial_hex, sizeof(out->serial_hex), "%s", hex); OPENSSL_free(hex); }
        BN_free(bn);
    }
    STACK_OF(OPENSSL_STRING)* ocsp = X509_get1_ocsp(cert);
    if (ocsp && sk_OPENSSL_STRING_num(ocsp) > 0) {
        snprintf(out->ocsp_url, sizeof(out->ocsp_url), "%s", sk_OPENSSL_STRING_value(ocsp, 0));
    }
    X509_email_free(ocsp);
    unsigned char md[EVP_MAX_MD_SIZE];
    unsigned int mdlen = 0;
    if (X509_digest(cert, EVP_sha256(), md, &mdlen)) {
        for (unsigned int i = 0; i < mdlen && i < 32; i++) snprintf(out->sha256_hex + i * 2, 3, "%02x", md[i]);
    }
    out->not_before = AsnTimeToUnix(X509_get0_notBefore(cert));
    out->not_after = AsnTimeToUnix(X509_get0_notAfter(cert));
    unsigned char* der = NULL;
    int len = i2d_X509(cert, &der);
    if (len > 0) {
        out->leaf_der = (unsigned char*)malloc((size_t)len);
        memcpy(out->leaf_der, der, (size_t)len);
        out->leaf_der_len = (size_t)len;
    }
    OPENSSL_free(der);
}

X509* DerToX509(const void* der, size_t len)
{
    const unsigned char* p = (const unsigned char*)der;
    return d2i_X509(NULL, &p, (long)len);
}

X509* FindIssuer(X509* leaf, STACK_OF(X509)* ca)
{
    for (int i = 0; ca && i < sk_X509_num(ca); i++) {
        X509* c = sk_X509_value(ca, i);
        if (X509_V_OK == X509_check_issued(c, leaf)) return X509_dup(c);
    }
    const char* pem = ZSignAsset::WWDRIntermediatePEM(X509_issuer_name_hash(leaf));
    if (!pem) return NULL;
    BIO* bio = BIO_new_mem_buf(pem, (int)strlen(pem));
    X509* c = bio ? PEM_read_bio_X509(bio, NULL, 0, NULL) : NULL;
    BIO_free(bio);
    return c;
}

// ---- Mach-O helpers ------------------------------------------------------------------------------------------

struct Mapped {
    uint8_t* base = nullptr;
    size_t size = 0;
    bool open(const char* path)
    {
        base = (uint8_t*)ZFile::MapFile(path, 0, 0, &size, true);
        return base != nullptr;
    }
    ~Mapped() { if (base) ZFile::UnmapFile(base, size); }
};

inline uint32_t RdLE32(const uint8_t* p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
inline uint32_t RdBE32(const uint8_t* p) { return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3]; }
inline uint64_t RdBE64(const uint8_t* p) { return ((uint64_t)RdBE32(p) << 32) | RdBE32(p + 4); }

struct Slice { const uint8_t* p; size_t len; };

bool GetSlices(const uint8_t* base, size_t size, vector<Slice>& out)
{
    if (size < 8) return false;
    uint32_t magicBE = RdBE32(base);
    if (magicBE == 0xcafebabe || magicBE == 0xcafebabf) {
        bool is64 = magicBE == 0xcafebabf;
        uint32_t n = RdBE32(base + 4);
        if (n == 0 || n > 64) return false;
        size_t entry = is64 ? 32 : 20;
        if (8 + (size_t)n * entry > size) return false;
        for (uint32_t i = 0; i < n; i++) {
            const uint8_t* a = base + 8 + i * entry;
            uint64_t off = is64 ? RdBE64(a + 8) : RdBE32(a + 8);
            uint64_t len = is64 ? RdBE64(a + 16) : RdBE32(a + 12);
            if (off + len > size || len < 32) return false;
            // FASTSIGN: a slice must itself start with a Mach-O magic, or this is not a fat file.
            uint32_t sm = RdLE32(base + off);
            if (sm != 0xfeedfacf && sm != 0xfeedface) return false;
            out.push_back({ base + off, (size_t)len });
        }
        return true;
    }
    uint32_t magic = RdLE32(base);
    if (magic == 0xfeedfacf || magic == 0xfeedface) {
        out.push_back({ base, size });
        return true;
    }
    return false;
}

struct SliceInfo {
    bool ok = false;
    bool is64 = false;
    uint32_t cputype = 0, cpusubtype = 0, filetype = 0;
    bool encrypted = false;
    uint32_t minos = 0;
    uint32_t csOff = 0, csSize = 0;
    bool hasCS = false;
    vector<string> dylibs;
};

SliceInfo ParseSlice(const Slice& s)
{
    SliceInfo si;
    if (s.len < 28) return si;
    uint32_t magic = RdLE32(s.p);
    si.is64 = magic == 0xfeedfacf;
    if (!si.is64 && magic != 0xfeedface) return si;
    si.cputype = RdLE32(s.p + 4);
    si.cpusubtype = RdLE32(s.p + 8);
    si.filetype = RdLE32(s.p + 12);
    uint32_t ncmds = RdLE32(s.p + 16);
    uint32_t sizeofcmds = RdLE32(s.p + 20);
    size_t hdr = si.is64 ? 32 : 28;
    if (hdr + (size_t)sizeofcmds > s.len) return si;
    const uint8_t* lc = s.p + hdr;
    const uint8_t* end = lc + sizeofcmds;
    for (uint32_t i = 0; i < ncmds; i++) {
        if (lc + 8 > end) return si;
        uint32_t cmd = RdLE32(lc), cmdsize = RdLE32(lc + 4);
        if (cmdsize < 8 || lc + cmdsize > end) return si;
        switch (cmd) {
        case 0x21: case 0x2C: // LC_ENCRYPTION_INFO(_64)
            if (cmdsize >= 20 && RdLE32(lc + 16) != 0) si.encrypted = true;
            break;
        case 0x32: // LC_BUILD_VERSION
            if (cmdsize >= 16) si.minos = RdLE32(lc + 12);
            break;
        case 0x25: // LC_VERSION_MIN_IPHONEOS
            if (cmdsize >= 12 && si.minos == 0) si.minos = RdLE32(lc + 8);
            break;
        case 0x0C: case 0x80000018: case 0x8000001F: case 0x20: { // LOAD, WEAK, REEXPORT, LAZY
            if (cmdsize >= 12) {
                uint32_t off = RdLE32(lc + 8);
                if (off < cmdsize) {
                    string name((const char*)lc + off, strnlen((const char*)lc + off, cmdsize - off));
                    si.dylibs.push_back(name);
                }
            }
            break;
        }
        case 0x1D: // LC_CODE_SIGNATURE
            if (cmdsize >= 16) {
                si.csOff = RdLE32(lc + 8);
                si.csSize = RdLE32(lc + 12);
                si.hasCS = si.csSize > 0 && (size_t)si.csOff + si.csSize <= s.len;
            }
            break;
        }
        lc += cmdsize;
    }
    si.ok = true;
    return si;
}

string VersionString(uint32_t v)
{
    char buf[32];
    uint32_t major = v >> 16, minor = (v >> 8) & 0xff, patch = v & 0xff;
    if (patch) snprintf(buf, sizeof(buf), "%u.%u.%u", major, minor, patch);
    else snprintf(buf, sizeof(buf), "%u.%u", major, minor);
    return buf;
}

// Blob lookup inside the code signature SuperBlob. Returns pointer + length of the blob (including its header).
bool FindBlob(const uint8_t* sb, uint32_t sbLen, uint32_t type, const uint8_t** blob, uint32_t* blobLen)
{
    if (sbLen < 12 || RdBE32(sb) != 0xfade0cc0) return false;
    uint32_t count = RdBE32(sb + 8);
    if (12 + (uint64_t)count * 8 > sbLen) return false;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t t = RdBE32(sb + 12 + i * 8), off = RdBE32(sb + 16 + i * 8);
        if (t != type) continue;
        if ((uint64_t)off + 8 > sbLen) return false;
        uint32_t len = RdBE32(sb + off + 4);
        if (len < 8 || (uint64_t)off + len > sbLen) return false;
        *blob = sb + off;
        *blobLen = len;
        return true;
    }
    return false;
}

bool Hash(int type, const uint8_t* data, size_t len, uint8_t* out, size_t* outLen)
{
    switch (type) {
    case 1: SHA1(data, len, out); *outLen = 20; return true;
    case 2: SHA256(data, len, out); *outLen = 32; return true;
    case 3: { uint8_t tmp[32]; SHA256(data, len, tmp); memcpy(out, tmp, 20); *outLen = 20; return true; }
    case 4: SHA384(data, len, out); *outLen = 48; return true;
    }
    return false;
}

bool HashFile(int type, const string& path, uint8_t* out, size_t* outLen)
{
    string data;
    if (!ZFile::ReadFile(path.c_str(), data)) return false;
    return Hash(type, (const uint8_t*)data.data(), data.size(), out, outLen);
}

} // namespace

// ---- API --------------------------------------------------------------------------------------------------------

extern "C" int zs_sign(const zs_sign_request* req, zs_error* err)
{
    if (err) memset(err, 0, sizeof(*err));
    if (!req || !req->app_path || !req->p12_path || !req->profile_path) {
        SetErr(err, "Missing app, certificate or profile path.");
        return ZS_ERR_INPUT;
    }
    std::lock_guard<std::mutex> guard(g_lock);
    LoadProviders();
    Scope scope(req->log, req->log_ctx);

    if (!ZFile::IsFolder(req->app_path)) { SetErr(err, "App folder not found.", req->app_path); return ZS_ERR_INPUT; }
    if (!ZFile::IsFileExists(req->p12_path)) { SetErr(err, "Certificate file not found."); return ZS_ERR_INPUT; }
    if (!ZFile::IsFileExists(req->profile_path)) { SetErr(err, "Provisioning profile not found."); return ZS_ERR_INPUT; }

    string password = req->password ? req->password : "";
    string entFile = req->default_entitlements_path ? req->default_entitlements_path : "";
    ZSignAsset asset;
    bool ok = asset.Init("", req->p12_path, req->profile_path, entFile, password, false, true, false);
    // Scrub our copy of the password as soon as zsign has the key.
    std::fill(password.begin(), password.end(), '\0');
    if (!ok) {
        SetErrFromLog(err, scope.cap.lastError, "", "Couldn't load the certificate and profile.");
        return ZS_ERR_IDENTITY;
    }

    // FASTSIGN: zsign's plist writer corrupts binary Info.plists (CESU-8 emoji, dates shifted 8 h,
    // CFBundleName overwritten). Every Info.plist edit happens in Swift (InfoPlistEditor) before signing.
    if ((req->bundle_id && *req->bundle_id) || (req->display_name && *req->display_name) || (req->bundle_version && *req->bundle_version)) {
        SetErr(err, "Info.plist changes go through InfoPlistEditor, not zs_sign.");
        return ZS_ERR_INPUT;
    }
    ZBundle bundle;
    bundle.m_bStrict = req->strict != 0;
    bundle.m_bRemoveExtensions = req->remove_all_extensions != 0;
    bundle.m_bRemoveWatchApp = req->remove_watch != 0;
    for (int i = 0; i < req->remove_count; i++) {
        if (req->remove_bundles[i]) bundle.m_setRemoveBundles.insert(req->remove_bundles[i]);
    }
    for (int i = 0; i < req->entitlement_count; i++) {
        const char* key = req->entitlement_bundles[i];
        const char* path = req->entitlement_paths[i];
        if (!key || !path) continue;
        string data;
        if (!ReadAll(path, data) || data.empty()) {
            SetErr(err, "Couldn't read the entitlements planned for this bundle.", key);
            return ZS_ERR_INPUT;
        }
        bundle.m_mapEntitlements[key] = data;
    }

    vector<string> noDylibs;
    ok = bundle.SignFolder(&asset, req->app_path,
                           req->bundle_id ? req->bundle_id : "",
                           req->bundle_version ? req->bundle_version : "",
                           req->display_name ? req->display_name : "",
                           noDylibs, noDylibs, true, false, false, false);
    if ((!ok || scope.cap.errors > 0) && NoSpace(err, scope.cap)) return ZS_ERR_NOSPACE;
    if (!ok) {
        SetErrFromLog(err, scope.cap.lastError, bundle.m_strAppFolder, "Signing failed.");
        return ZS_ERR_SIGN;
    }
    if (req->strict && scope.cap.errors > 0) {
        SetErrFromLog(err, scope.cap.lastError, bundle.m_strAppFolder, "Signing reported an error.");
        return ZS_ERR_STRICT;
    }
    return ZS_OK;
}

extern "C" int zs_unzip(const char* zip_path, const char* dest_dir, int flags, zs_error* err)
{
    if (err) memset(err, 0, sizeof(*err));
    if (!zip_path || !dest_dir) { SetErr(err, "Missing path."); return ZS_ERR_INPUT; }
    bool strict = (flags & ZS_UNZIP_STRICT) != 0;
    std::lock_guard<std::mutex> guard(g_lock);
    Scope scope;
    bool extracted = Zip::Extract(zip_path, dest_dir, (flags & ZS_UNZIP_IPA) != 0);
    if ((!extracted || scope.cap.errors > 0) && NoSpace(err, scope.cap)) return ZS_ERR_NOSPACE;
    if (!extracted) {
        SetErrFromLog(err, scope.cap.lastError, dest_dir, "The file isn't a readable zip archive.");
        return ZS_ERR_ZIP;
    }
    if (strict && scope.cap.errors > 0) {
        SetErrFromLog(err, scope.cap.lastError, dest_dir, "The archive contains an unsafe path.");
        ZFile::RemoveFolder(dest_dir);
        return ZS_ERR_STRICT;
    }
    return ZS_OK;
}

extern "C" int zs_zip(const char* folder, const char* zip_path, int level, zs_error* err)
{
    if (err) memset(err, 0, sizeof(*err));
    if (!folder || !zip_path) { SetErr(err, "Missing path."); return ZS_ERR_INPUT; }
    std::lock_guard<std::mutex> guard(g_lock);
    Scope scope;
    ZFile::RemoveFile(zip_path);
    if (!Zip::Archive(folder, zip_path, level, true)) {
        ZFile::RemoveFile(zip_path);   // B22: never leave a partial IPA behind
        if (NoSpace(err, scope.cap)) return ZS_ERR_NOSPACE;
        SetErrFromLog(err, scope.cap.lastError, folder, "Couldn't write the signed app archive.");
        return ZS_ERR_ZIP;
    }
    return ZS_OK;
}

extern "C" int zs_cms_content(const void* data, size_t len, void** out, size_t* out_len)
{
    if (!data || !len || !out || !out_len) return ZS_ERR_INPUT;
    std::lock_guard<std::mutex> guard(g_lock);
    LoadProviders();
    Scope scope;
    string in((const char*)data, len), content;
    if (!ZSignAsset::GetCMSContent(in, content) || content.empty()) return ZS_ERR_PARSE;
    *out = malloc(content.size());
    if (!*out) return ZS_ERR_PARSE;
    memcpy(*out, content.data(), content.size());
    *out_len = content.size();
    return ZS_OK;
}

extern "C" void zs_free(void* p) { free(p); }

extern "C" int zs_p12_open(const char* p12_path, const char* password, zs_identity* out, zs_error* err)
{
    if (err) memset(err, 0, sizeof(*err));
    if (!p12_path || !out) { SetErr(err, "Missing path."); return ZS_ERR_INPUT; }
    memset(out, 0, sizeof(*out));
    std::lock_guard<std::mutex> guard(g_lock);
    LoadProviders();
    Scope scope;

    BIO* bio = BIO_new_file(p12_path, "rb");
    if (!bio) { SetErr(err, "Couldn't read the .p12 file."); return ZS_ERR_INPUT; }
    PKCS12* p12 = d2i_PKCS12_bio(bio, NULL);
    BIO_free(bio);
    if (!p12) { SetErr(err, "This isn't a valid .p12 file."); return ZS_ERR_IDENTITY; }

    const char* pass = password ? password : "";
    bool given = pass[0] != 0;
    const char* usePass = pass;
    if (!PKCS12_mac_present(p12)) {
        // No MAC: nothing to check up front; PKCS12_parse below decides.
    } else if (!PKCS12_verify_mac(p12, pass, -1)) {
        if (!given && PKCS12_verify_mac(p12, NULL, 0)) {
            usePass = NULL;
        } else {
            PKCS12_free(p12);
            ERR_clear_error();
            SetErr(err, given ? "The certificate password is wrong." : "This certificate needs a password.");
            return given ? ZS_ERR_WRONG_PASSWORD : ZS_ERR_NEEDS_PASSWORD;
        }
    }

    EVP_PKEY* pkey = NULL;
    X509* cert = NULL;
    STACK_OF(X509)* ca = NULL;
    if (!PKCS12_parse(p12, usePass, &pkey, &cert, &ca)) {
        PKCS12_free(p12);
        unsigned long e = ERR_peek_last_error();
        char buf[256] = { 0 };
        ERR_error_string_n(e, buf, sizeof(buf));
        ERR_clear_error();
        SetErr(err, string("The .p12 couldn't be opened (") + buf + ").");
        return given ? ZS_ERR_WRONG_PASSWORD : ZS_ERR_IDENTITY;
    }
    PKCS12_free(p12);

    int rc = ZS_OK;
    if (!pkey || !cert) {
        SetErr(err, "The .p12 has no certificate with a private key.");
        rc = ZS_ERR_IDENTITY;
    } else if (!X509_check_private_key(cert, pkey)) {
        SetErr(err, "The .p12's private key doesn't match its certificate.");
        rc = ZS_ERR_IDENTITY;
    } else {
        FillCert(cert, out);
        X509* issuer = FindIssuer(cert, ca);
        if (issuer) {
            unsigned char* der = NULL;
            int len = i2d_X509(issuer, &der);
            if (len > 0) {
                out->issuer_der = (unsigned char*)malloc((size_t)len);
                memcpy(out->issuer_der, der, (size_t)len);
                out->issuer_der_len = (size_t)len;
            }
            OPENSSL_free(der);
            X509_free(issuer);
        }
    }
    EVP_PKEY_free(pkey);
    X509_free(cert);
    sk_X509_pop_free(ca, X509_free);
    ERR_clear_error();
    return rc;
}

extern "C" void zs_identity_free(zs_identity* id)
{
    if (!id) return;
    free(id->leaf_der);
    free(id->issuer_der);
    id->leaf_der = id->issuer_der = NULL;
    id->leaf_der_len = id->issuer_der_len = 0;
}

extern "C" int zs_cert_info(const void* der, size_t len, zs_identity* out)
{
    if (!der || !len || !out) return ZS_ERR_INPUT;
    memset(out, 0, sizeof(*out));
    X509* cert = DerToX509(der, len);
    if (!cert) return ZS_ERR_PARSE;
    FillCert(cert, out);
    X509* issuer = FindIssuer(cert, NULL);
    if (issuer) {
        unsigned char* d = NULL;
        int l = i2d_X509(issuer, &d);
        if (l > 0) {
            out->issuer_der = (unsigned char*)malloc((size_t)l);
            memcpy(out->issuer_der, d, (size_t)l);
            out->issuer_der_len = (size_t)l;
        }
        OPENSSL_free(d);
        X509_free(issuer);
    }
    X509_free(cert);
    return ZS_OK;
}

extern "C" int zs_ocsp_request(const void* leaf, size_t leaf_len, const void* issuer, size_t issuer_len, void** out, size_t* out_len)
{
    if (!leaf || !issuer || !out || !out_len) return ZS_ERR_INPUT;
    LoadProviders();
    X509* l = DerToX509(leaf, leaf_len);
    X509* i = DerToX509(issuer, issuer_len);
    int rc = ZS_ERR_PARSE;
    if (l && i) {
        OCSP_CERTID* id = OCSP_cert_to_id(EVP_sha1(), l, i);
        OCSP_REQUEST* req = OCSP_REQUEST_new();
        if (id && req && OCSP_request_add0_id(req, id)) {
            id = NULL; // owned by req now
            unsigned char* der = NULL;
            int len = i2d_OCSP_REQUEST(req, &der);
            if (len > 0) {
                *out = malloc((size_t)len);
                memcpy(*out, der, (size_t)len);
                *out_len = (size_t)len;
                rc = ZS_OK;
            }
            OPENSSL_free(der);
        }
        OCSP_CERTID_free(id);
        OCSP_REQUEST_free(req);
    }
    X509_free(l);
    X509_free(i);
    ERR_clear_error();
    return rc;
}

extern "C" int zs_ocsp_parse(const void* resp, size_t resp_len, const void* leaf, size_t leaf_len, const void* issuer,
                             size_t issuer_len, int* status, int64_t* revoked_at)
{
    if (!resp || !leaf || !issuer || !status) return ZS_ERR_INPUT;
    LoadProviders();
    *status = 2;
    if (revoked_at) *revoked_at = 0;
    const unsigned char* p = (const unsigned char*)resp;
    OCSP_RESPONSE* r = d2i_OCSP_RESPONSE(NULL, &p, (long)resp_len);
    if (!r) return ZS_ERR_PARSE;
    int rc = ZS_ERR_PARSE;
    if (OCSP_response_status(r) == OCSP_RESPONSE_STATUS_SUCCESSFUL) {
        OCSP_BASICRESP* bs = OCSP_response_get1_basic(r);
        X509* l = DerToX509(leaf, leaf_len);
        X509* i = DerToX509(issuer, issuer_len);
        if (bs && l && i) {
            OCSP_CERTID* id = OCSP_cert_to_id(EVP_sha1(), l, i);
            int st = 0, reason = 0;
            ASN1_GENERALIZEDTIME *rev = NULL, *thisupd = NULL, *nextupd = NULL;
            // FASTSIGN H1: believe the answer only when the issuer signed it (directly, or through a responder
            // certificate it issued for OCSP signing) and it is current, so a network can't forge "good" or
            // "revoked", or replay an old "good". Anything else stays unknown.
            X509_STORE* store = X509_STORE_new();
            STACK_OF(X509)* extra = sk_X509_new_null();
            bool trusted = false;
            if (store && extra && X509_STORE_add_cert(store, i) == 1 && sk_X509_push(extra, i) > 0) {
                X509_STORE_set_flags(store, X509_V_FLAG_PARTIAL_CHAIN);
                trusted = OCSP_basic_verify(bs, extra, store, 0) == 1;
            }
            sk_X509_free(extra);
            X509_STORE_free(store);
            if (trusted && id && OCSP_resp_find_status(bs, id, &st, &reason, &rev, &thisupd, &nextupd)
                && OCSP_check_validity(thisupd, nextupd, 5 * 60, -1) == 1) {
                *status = (st == V_OCSP_CERTSTATUS_GOOD) ? 0 : (st == V_OCSP_CERTSTATUS_REVOKED ? 1 : 2);
                if (revoked_at && rev) *revoked_at = AsnTimeToUnix(rev);
                rc = ZS_OK;
            }
            OCSP_CERTID_free(id);
        }
        X509_free(l);
        X509_free(i);
        OCSP_BASICRESP_free(bs);
    }
    OCSP_RESPONSE_free(r);
    ERR_clear_error();
    return rc;
}

extern "C" int zs_macho_inspect(const char* path, zs_macho_info* out)
{
    if (!path || !out) return ZS_ERR_INPUT;
    memset(out, 0, sizeof(*out));
    Mapped m;
    if (!m.open(path)) return ZS_ERR_INPUT;
    vector<Slice> slices;
    if (!GetSlices(m.base, m.size, slices)) return ZS_OK; // not a Mach-O
    out->is_macho = 1;
    out->slices = (int)slices.size();
    out->signed_ = 1;
    uint32_t maxMin = 0;
    // Decrypting tools often leave the 32-bit slice encrypted. No device from iOS 11 on loads it, so it says nothing.
    bool wide = false, wideEncrypted = false, anyEncrypted = false;
    set<string> dylibs;
    string dylibList;
    for (size_t k = 0; k < slices.size(); k++) {
        SliceInfo si = ParseSlice(slices[k]);
        if (!si.ok) { out->signed_ = 0; continue; }
        if (k == 0) out->file_type = (int)si.filetype;
        anyEncrypted |= si.encrypted;
        if (!si.hasCS) out->signed_ = 0;
        if (si.cputype == 0x0100000c) {
            wide = true;
            wideEncrypted |= si.encrypted;
            if ((si.cpusubtype & 0x00ffffff) == 2) out->has_arm64e = 1; else out->has_arm64 = 1;
        }
        if (si.minos > maxMin) maxMin = si.minos;
        for (const string& d : si.dylibs) {
            if (dylibs.insert(d).second) { dylibList += d; dylibList += "\n"; }
        }
        if (!out->entitlements && si.hasCS) {
            const uint8_t* blob = NULL;
            uint32_t blen = 0;
            if (FindBlob(slices[k].p + si.csOff, si.csSize, 5, &blob, &blen) && blen > 8) {
                out->entitlements = (char*)malloc(blen - 8 + 1);
                memcpy(out->entitlements, blob + 8, blen - 8);
                out->entitlements[blen - 8] = 0;
            }
        }
    }
    out->encrypted = wide ? wideEncrypted : anyEncrypted;
    if (maxMin) snprintf(out->min_os, sizeof(out->min_os), "%s", VersionString(maxMin).c_str());
    if (!dylibList.empty()) out->dylibs = strdup(dylibList.c_str());
    return ZS_OK;
}

extern "C" int zs_macho_kind(const char* path)
{
    if (!path) return 0;
    return (int)ZMachO::ProbeFile(path);
}

// FASTSIGN: SHA-256 of a whole file for verify()'s seal check (Linux Swift has no CryptoKit).
extern "C" int zs_sha256_file(const char* path, unsigned char out[32])
{
    if (!path || !out) return ZS_ERR_INPUT;
    FILE* f = fopen(path, "rb");
    if (!f) return ZS_ERR_INPUT;
    EVP_MD_CTX* ctx = EVP_MD_CTX_new();
    int rc = (ctx && EVP_DigestInit_ex(ctx, EVP_sha256(), NULL) == 1) ? ZS_OK : ZS_ERR_VERIFY;
    std::vector<unsigned char> buf(1 << 20);
    while (rc == ZS_OK) {
        size_t n = fread(buf.data(), 1, buf.size(), f);
        if (n > 0 && EVP_DigestUpdate(ctx, buf.data(), n) != 1) rc = ZS_ERR_VERIFY;
        if (n < buf.size()) { if (ferror(f)) rc = ZS_ERR_INPUT; break; }
    }
    unsigned int len = 0;
    if (rc == ZS_OK && (EVP_DigestFinal_ex(ctx, out, &len) != 1 || len != 32)) rc = ZS_ERR_VERIFY;
    EVP_MD_CTX_free(ctx);
    fclose(f);
    return rc;
}

// FASTSIGN: CRC-32 of a whole file for the virtual zip's headers (a separate pass after signing).
extern "C" int zs_crc32_file(const char* path, uint32_t* out)
{
    if (!path || !out) return ZS_ERR_INPUT;
    FILE* f = fopen(path, "rb");
    if (!f) return ZS_ERR_INPUT;
    std::vector<unsigned char> buf(1 << 20);
    uLong crc = crc32(0L, Z_NULL, 0);
    int rc = ZS_OK;
    for (;;) {
        size_t n = fread(buf.data(), 1, buf.size(), f);
        if (n > 0) crc = crc32(crc, buf.data(), (uInt)n);
        if (n < buf.size()) { if (ferror(f)) rc = ZS_ERR_INPUT; break; }
    }
    fclose(f);
    *out = (uint32_t)crc;
    return rc;
}

extern "C" void zs_macho_info_free(zs_macho_info* info)
{
    if (!info) return;
    free(info->entitlements);
    free(info->dylibs);
    info->entitlements = info->dylibs = NULL;
}

extern "C" int zs_verify_macho(const char* path, const char* bundle_dir, char** entitlements_out, zs_error* err)
{
    if (err) memset(err, 0, sizeof(*err));
    if (entitlements_out) *entitlements_out = NULL;
    if (!path) { SetErr(err, "Missing path."); return ZS_ERR_INPUT; }
    LoadProviders();
    Mapped m;
    if (!m.open(path)) { SetErr(err, "Couldn't open the file.", path); return ZS_ERR_INPUT; }
    vector<Slice> slices;
    if (!GetSlices(m.base, m.size, slices)) { SetErr(err, "Not a Mach-O file.", path); return ZS_ERR_VERIFY; }

    for (size_t k = 0; k < slices.size(); k++) {
        const Slice& s = slices[k];
        SliceInfo si = ParseSlice(s);
        if (!si.ok) { SetErr(err, "Mach-O load commands are damaged.", path); return ZS_ERR_VERIFY; }
        if (!si.hasCS) { SetErr(err, "Not signed.", path); return ZS_ERR_VERIFY; }
        const uint8_t* sb = s.p + si.csOff;
        uint32_t sbLen = si.csSize;

        const uint8_t *ent = NULL, *der = NULL, *reqs = NULL, *cms = NULL;
        uint32_t entLen = 0, derLen = 0, reqsLen = 0, cmsLen = 0;
        FindBlob(sb, sbLen, 5, &ent, &entLen);
        FindBlob(sb, sbLen, 7, &der, &derLen);
        FindBlob(sb, sbLen, 2, &reqs, &reqsLen);
        bool hasCMS = FindBlob(sb, sbLen, 0x10000, &cms, &cmsLen);

        uint32_t cdTypes[] = { 0, 0x1000, 0x1001, 0x1002, 0x1003, 0x1004 };
        int cdCount = 0;
        const uint8_t* primaryCD = NULL;
        uint32_t primaryLen = 0;
        for (uint32_t t : cdTypes) {
            const uint8_t* cd = NULL;
            uint32_t cdLen = 0;
            if (!FindBlob(sb, sbLen, t, &cd, &cdLen)) continue;
            if (cdLen < 44 || RdBE32(cd) != 0xfade0c02) { SetErr(err, "Code directory is damaged.", path); return ZS_ERR_VERIFY; }
            if (t == 0) { primaryCD = cd; primaryLen = cdLen; }
            cdCount++;
            uint32_t hashOffset = RdBE32(cd + 16);
            uint32_t nSpecial = RdBE32(cd + 24);
            uint32_t nCode = RdBE32(cd + 28);
            uint32_t codeLimit = RdBE32(cd + 32);
            uint8_t hashSize = cd[36], hashType = cd[37], pageLog = cd[39];
            uint32_t version = RdBE32(cd + 8);
            uint64_t limit = codeLimit;
            if (version >= 0x20300 && cdLen >= 64) {
                uint64_t l64 = RdBE64(cd + 56);
                if (l64) limit = l64;
            }
            if (limit > s.len || limit > si.csOff) { SetErr(err, "Code limit is outside the binary.", path); return ZS_ERR_VERIFY; }
            if ((uint64_t)hashOffset + (uint64_t)nCode * hashSize > cdLen || (uint64_t)nSpecial * hashSize > hashOffset) {
                SetErr(err, "Code directory hash table is damaged.", path);
                return ZS_ERR_VERIFY;
            }
            size_t page = pageLog ? ((size_t)1 << pageLog) : (size_t)limit;
            uint64_t expectPages = page ? (limit + page - 1) / page : 0;
            if (expectPages != nCode) { SetErr(err, "Code directory page count doesn't match the binary.", path); return ZS_ERR_VERIFY; }
            uint8_t h[64];
            size_t hl = 0;
            for (uint32_t pi = 0; pi < nCode; pi++) {
                uint64_t off = (uint64_t)pi * page;
                size_t len = (size_t)((off + page > limit) ? (limit - off) : page);
                if (!Hash(hashType, s.p + off, len, h, &hl) || hl != hashSize) { SetErr(err, "Unsupported hash type.", path); return ZS_ERR_VERIFY; }
                if (0 != memcmp(h, cd + hashOffset + (size_t)pi * hashSize, hashSize)) {
                    char msg[128];
                    snprintf(msg, sizeof(msg), "Page %u hash doesn't match (slice %zu).", pi, k);
                    SetErr(err, msg, path);
                    return ZS_ERR_VERIFY;
                }
            }
            auto checkSpecial = [&](uint32_t slot, const uint8_t* data, size_t len, const char* what) -> bool {
                if (slot > nSpecial) return true;
                const uint8_t* expect = cd + hashOffset - (size_t)slot * hashSize;
                uint8_t hh[64];
                size_t hhl = 0;
                if (data) {
                    Hash(hashType, data, len, hh, &hhl);
                } else {
                    memset(hh, 0, sizeof(hh));
                }
                if (0 != memcmp(hh, expect, hashSize)) {
                    SetErr(err, string(what) + " hash doesn't match the signature.", path);
                    return false;
                }
                return true;
            };
            if (!checkSpecial(5, ent, entLen, "Entitlements")) return ZS_ERR_VERIFY;
            if (!checkSpecial(7, der, derLen, "DER entitlements")) return ZS_ERR_VERIFY;
            if (!checkSpecial(2, reqs, reqsLen, "Requirements")) return ZS_ERR_VERIFY;
            if (bundle_dir && bundle_dir[0]) {
                string info = string(bundle_dir) + "/Info.plist";
                string res = string(bundle_dir) + "/_CodeSignature/CodeResources";
                uint8_t fh[64];
                size_t fl = 0;
                if (nSpecial >= 1 && HashFile(hashType, info, fh, &fl) && 0 != memcmp(fh, cd + hashOffset - hashSize, hashSize)) {
                    SetErr(err, "Info.plist changed after signing.", path);
                    return ZS_ERR_VERIFY;
                }
                if (nSpecial >= 3) {
                    if (!HashFile(hashType, res, fh, &fl)) { SetErr(err, "CodeResources is missing.", path); return ZS_ERR_VERIFY; }
                    if (0 != memcmp(fh, cd + hashOffset - 3 * (size_t)hashSize, hashSize)) {
                        SetErr(err, "CodeResources doesn't match the signature.", path);
                        return ZS_ERR_VERIFY;
                    }
                }
            }
        }
        if (cdCount == 0 || !primaryCD) { SetErr(err, "No code directory.", path); return ZS_ERR_VERIFY; }
        if (!hasCMS || cmsLen <= 8) { SetErr(err, "No CMS signature (ad hoc only).", path); return ZS_ERR_VERIFY; }
        {
            const unsigned char* cp = cms + 8;
            BIO* bin = BIO_new_mem_buf(cp, (int)(cmsLen - 8));
            CMS_ContentInfo* ci = bin ? d2i_CMS_bio(bin, NULL) : NULL;
            BIO_free(bin);
            if (!ci) { ERR_clear_error(); SetErr(err, "CMS signature doesn't parse.", path); return ZS_ERR_VERIFY; }
            BIO* content = BIO_new_mem_buf(primaryCD, (int)primaryLen);
            int vok = CMS_verify(ci, NULL, NULL, content, NULL, CMS_NO_SIGNER_CERT_VERIFY | CMS_BINARY);
            BIO_free(content);
            CMS_ContentInfo_free(ci);
            ERR_clear_error();
            if (vok != 1) { SetErr(err, "CMS signature doesn't match the code directory.", path); return ZS_ERR_VERIFY; }
        }
        if (k == 0 && entitlements_out && ent && entLen > 8) {
            *entitlements_out = (char*)malloc(entLen - 8 + 1);
            memcpy(*entitlements_out, ent + 8, entLen - 8);
            (*entitlements_out)[entLen - 8] = 0;
        }
    }
    return ZS_OK;
}
