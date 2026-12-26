// A C API for zsign 1.1.3 with our small patches (see ../PATCHES.md). Only call one of these at a time, zsign keeps
// global state. Never logs or returns the .p12's password.

#ifndef FASTSIGN_ZSIGN_API_H
#define FASTSIGN_ZSIGN_API_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    ZS_OK = 0,
    ZS_ERR_INPUT = 1,        // bad arguments, missing files
    ZS_ERR_IDENTITY = 2,     // p12 / profile could not be loaded or don't pair
    ZS_ERR_SIGN = 3,         // zsign failed
    ZS_ERR_STRICT = 4,       // zsign reported an error it tolerated; strict mode refuses the result
    ZS_ERR_NEEDS_PASSWORD = 5,
    ZS_ERR_WRONG_PASSWORD = 6,
    ZS_ERR_ZIP = 7,
    ZS_ERR_VERIFY = 8,
    ZS_ERR_PARSE = 9,
    ZS_ERR_NOSPACE = 10,     // the disk filled up while unzipping, signing or zipping
};

/// Error detail. `file` is relative to the app when it can be worked out.
typedef struct zs_error {
    char reason[512];
    char file[1024];
} zs_error;

/// level: 1 error, 2 warning, 3 info.
typedef void (*zs_log_fn)(int level, const char *message, void *ctx);

typedef struct zs_sign_request {
    const char *app_path;            // folder containing Payload/X.app, Payload, or the .app itself
    const char *p12_path;
    const char *password;            // NULL = ""
    const char *profile_path;
    const char *bundle_id;           // must be NULL: Info.plist edits happen in Swift before signing
    const char *display_name;        // must be NULL
    const char *bundle_version;      // must be NULL
    const char *default_entitlements_path; // NULL = the profile's entitlements
    const char *const *entitlement_bundles; // bundle paths relative to the app ("/" = the app)
    const char *const *entitlement_paths;   // entitlements plist per bundle (same count)
    int entitlement_count;
    const char *const *remove_bundles;      // nested bundles to delete, relative to the app
    int remove_count;
    int remove_all_extensions;
    int remove_watch;
    int strict;
    zs_log_fn log;                   // may be NULL
    void *log_ctx;
} zs_sign_request;

/// Signs in place. Returns ZS_OK or an error code with `err` filled.
int zs_sign(const zs_sign_request *req, zs_error *err);

enum {
    ZS_UNZIP_STRICT = 1,   // any skipped entry or duplicate name fails
    ZS_UNZIP_IPA = 2,      // only Payload/ is extracted; symlinks are created (refused if they leave the app)
};
/// Unzips an app. Refuses files that try to get out of the folder, and keeps Unix modes and names as they are. STORE
/// and deflate only. Leaves out symlinks unless you pass ZS_UNZIP_IPA.
int zs_unzip(const char *zip_path, const char *dest_dir, int flags, zs_error *err);
/// Zips `folder`, which has to have Payload/ in it. Level 0 is STORE. Symlinks stay symlinks, and names that aren't
/// ASCII get the UTF-8 flag.
int zs_zip(const char *folder, const char *zip_path, int level, zs_error *err);

/// Content of a CMS (DER) blob, e.g. the plist inside a .mobileprovision. Free with zs_free.
int zs_cms_content(const void *data, size_t len, void **out, size_t *out_len);
void zs_free(void *p);

/// What we read from a .p12.
typedef struct zs_identity {
    char common_name[256];
    char serial_hex[80];
    char ocsp_url[512];
    char sha256_hex[65];             // of the leaf DER
    int64_t not_before;              // unix seconds
    int64_t not_after;
    unsigned char *leaf_der;  size_t leaf_der_len;    // free with zs_identity_free
    unsigned char *issuer_der; size_t issuer_der_len; // WWDR intermediate (p12 chain or built in), may be NULL
} zs_identity;

/// Opens a .p12. ZS_ERR_NEEDS_PASSWORD if it has one and you didn't give it, ZS_ERR_WRONG_PASSWORD if it's wrong.
int zs_p12_open(const char *p12_path, const char *password, zs_identity *out, zs_error *err);
void zs_identity_free(zs_identity *id);

/// Certificate facts from DER (used for profile DeveloperCertificates).
int zs_cert_info(const void *der, size_t len, zs_identity *out);

/// OCSP: makes the request, and reads the answer. status is 0 good, 1 revoked, 2 unknown. revoked_at is a unix time or
/// 0. If the wrong people signed the answer, or it's out of date, you get ZS_ERR_PARSE.
int zs_ocsp_request(const void *leaf, size_t leaf_len, const void *issuer, size_t issuer_len, void **out, size_t *out_len);
int zs_ocsp_parse(const void *resp, size_t resp_len, const void *leaf, size_t leaf_len, const void *issuer, size_t issuer_len,
                  int *status, int64_t *revoked_at);

/// Mach-O facts (every slice).
typedef struct zs_macho_info {
    int is_macho;
    int slices;
    int file_type;                   // MH_EXECUTE = 2, MH_DYLIB = 6, MH_BUNDLE = 8 (first slice)
    int encrypted;                   // a slice today's devices run has cryptid != 0: 64-bit ones, or any when there are none
    int signed_;                     // every slice has LC_CODE_SIGNATURE
    int has_arm64;
    int has_arm64e;
    char min_os[32];                 // highest minimum OS across slices, "" if none
    char *entitlements;              // XML from the first signed slice, NULL if none. free with zs_macho_info_free
    char *dylibs;                    // LC_LOAD_(WEAK_)DYLIB names, newline separated
} zs_macho_info;

int zs_macho_inspect(const char *path, zs_macho_info *out);

/// What kind of file this is. 0 isn't a Mach-O (Java classes start with the same bytes), 1 is one we can sign, 2 is a
/// FAT_MAGIC_64 file, which we refuse. zs_sign asks the same thing.
int zs_macho_kind(const char *path);
/// SHA-256 of a whole file. ZS_OK, or ZS_ERR_INPUT if we can't read it.
int zs_sha256_file(const char *path, unsigned char out[32]);
/// The CRC-32 a zip wants, of a whole file. ZS_OK, or ZS_ERR_INPUT if we can't read it.
int zs_crc32_file(const char *path, uint32_t *out);
void zs_macho_info_free(zs_macho_info *info);

/// Checks a signed Mach-O: the page hashes, the entitlements, and that the CMS part can be read. With bundle_dir, and
/// if this is its main executable, it checks Info.plist and CodeResources too. entitlements_out gets the XML if you
/// want it.
int zs_verify_macho(const char *path, const char *bundle_dir, char **entitlements_out, zs_error *err);

#ifdef __cplusplus
}
#endif

#endif
