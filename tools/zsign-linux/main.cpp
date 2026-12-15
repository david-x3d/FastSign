// fszsign: exercises FastSign's zsign C API on Linux, same pipeline as the app's engine:
// unzip -> sign (strict, per-bundle entitlements) -> verify every Mach-O -> zip (STORE).
#include "zsign_api.h"
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <dirent.h>
#include <sys/stat.h>

using namespace std;
static double now() { return chrono::duration<double>(chrono::steady_clock::now().time_since_epoch()).count(); }
static void logfn(int level, const char* msg, void*) { if (level <= 2 || getenv("FSZ_VERBOSE")) fprintf(stderr, "[%s] %s\n", level == 1 ? "E" : level == 2 ? "W" : "I", msg); }
static int fail(const char* what, int rc, const zs_error& e) { fprintf(stderr, "%s failed (%d): %s [%s]\n", what, rc, e.reason, e.file); return 1; }

static void walk(const string& dir, vector<string>& files) {
    DIR* d = opendir(dir.c_str()); if (!d) return;
    while (dirent* e = readdir(d)) {
        string n = e->d_name; if (n == "." || n == "..") continue;
        string p = dir + "/" + n; struct stat st; if (lstat(p.c_str(), &st)) continue;
        if (S_ISDIR(st.st_mode)) walk(p, files); else if (S_ISREG(st.st_mode)) files.push_back(p);
    }
    closedir(d);
}

int main(int argc, char** argv) {
    if (argc < 2) { fprintf(stderr, "usage: fszsign sign|p12|inspect|verify ...\n"); return 2; }
    string cmd = argv[1];
    if (cmd == "p12") {
        zs_identity id; zs_error e;
        int rc = zs_p12_open(argv[2], argc > 3 ? argv[3] : NULL, &id, &e);
        if (rc) return fail("p12", rc, e);
        printf("CN=%s\nserial=%s\nsha256=%s\nocsp=%s\nnotAfter=%lld\nissuer=%s\n", id.common_name, id.serial_hex, id.sha256_hex, id.ocsp_url, (long long)id.not_after, id.issuer_der ? "yes" : "no");
        if (id.issuer_der) { void* req; size_t len; printf("ocsp request: %s (%zu bytes)\n", zs_ocsp_request(id.leaf_der, id.leaf_der_len, id.issuer_der, id.issuer_der_len, &req, &len) ? "fail" : "ok", len); }
        zs_identity_free(&id); return 0;
    }
    if (cmd == "inspect") {
        zs_macho_info mi; zs_macho_inspect(argv[2], &mi);
        printf("macho=%d slices=%d type=%d encrypted=%d signed=%d arm64=%d arm64e=%d minos=%s\ndylibs:\n%s\nentitlements:\n%s\n", mi.is_macho, mi.slices, mi.file_type, mi.encrypted, mi.signed_, mi.has_arm64, mi.has_arm64e, mi.min_os, mi.dylibs ? mi.dylibs : "", mi.entitlements ? mi.entitlements : "");
        zs_macho_info_free(&mi); return 0;
    }
    if (cmd == "verify") {
        zs_error e; char* ent = NULL;
        int rc = zs_verify_macho(argv[2], argc > 3 ? argv[3] : NULL, &ent, &e);
        if (rc) return fail("verify", rc, e);
        printf("OK\n%s\n", ent ? ent : ""); free(ent); return 0;
    }
    if (cmd == "sign") {
        // fszsign sign IN.ipa OUT.ipa WORKDIR p12 password profile [--strict] [--id X] [--ent BUNDLE=PATH]...
        if (argc < 8) { fprintf(stderr, "usage: fszsign sign IN.ipa OUT.ipa WORKDIR P12 PASSWORD PROFILE [--strict] [--id X] [--name X] [--ent BUNDLE=PATH]...\n"); return 2; }
        string in = argv[2], out = argv[3], work = argv[4];
        vector<string> keys, paths; const char* bid = NULL; const char* name = NULL; bool strict = false;
        for (int i = 8; i < argc; i++) {
            if (!strcmp(argv[i], "--strict")) strict = true;
            else if (!strcmp(argv[i], "--id") && i + 1 < argc) bid = argv[++i];
            else if (!strcmp(argv[i], "--name") && i + 1 < argc) name = argv[++i];
            else if (!strcmp(argv[i], "--ent") && i + 1 < argc) { string kv = argv[++i]; size_t eq = kv.find('='); keys.push_back(kv.substr(0, eq)); paths.push_back(kv.substr(eq + 1)); }
        }
        zs_error e; double t0 = now();
        int rc = zs_unzip(in.c_str(), work.c_str(), ZS_UNZIP_STRICT | ZS_UNZIP_IPA, &e); if (rc) return fail("unzip", rc, e);
        double t1 = now();
        vector<const char*> kp, pp; for (auto& k : keys) kp.push_back(k.c_str()); for (auto& p : paths) pp.push_back(p.c_str());
        zs_sign_request r; memset(&r, 0, sizeof(r));
        r.app_path = work.c_str(); r.p12_path = argv[5]; r.password = argv[6]; r.profile_path = argv[7];
        r.bundle_id = bid; r.display_name = name; r.strict = strict; r.log = logfn;
        r.entitlement_bundles = kp.data(); r.entitlement_paths = pp.data(); r.entitlement_count = (int)kp.size();
        rc = zs_sign(&r, &e); if (rc) return fail("sign", rc, e);
        double t2 = now();
        vector<string> files; walk(work, files); int n = 0;
        for (auto& f : files) {
            zs_macho_info mi; zs_macho_inspect(f.c_str(), &mi); bool mach = mi.is_macho; zs_macho_info_free(&mi);
            if (!mach) continue;
            string dir = f.substr(0, f.rfind('/'));
            // Main executable of a bundle: same name as the bundle folder minus extension (good enough here).
            if (f.find(".dSYM/") != string::npos) continue; // zsign never signs debug symbols
            string base = f.substr(f.rfind('/') + 1), folder = dir.substr(dir.rfind('/') + 1);
            bool mainExe = folder.substr(0, folder.rfind('.')) == base;
            rc = zs_verify_macho(f.c_str(), mainExe ? dir.c_str() : NULL, NULL, &e); if (rc) return fail("verify", rc, e);
            n++;
        }
        double t3 = now();
        rc = zs_zip(work.c_str(), out.c_str(), 0, &e); if (rc) return fail("zip", rc, e);
        double t4 = now();
        printf("unzip %.2fs  sign %.2fs  verify %.2fs (%d Mach-O)  zip(store) %.2fs  total %.2fs\n", t1 - t0, t2 - t1, t3 - t2, n, t4 - t3, t4 - t0);
        return 0;
    }
    return 2;
}
