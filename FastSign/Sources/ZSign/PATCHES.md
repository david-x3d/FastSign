# FastSign patches to upstream zsign

Base: zhlynn/zsign v1.1.3 (commit 9299685, 2026-10-20), MIT (upstream/LICENSE). Unmodified import is commit
fc53194; every change since is marked `FASTSIGN` in the source.

| File | Change | Why |
|---|---|---|
| common/log.{h,cpp} | `ZLog::SetSink`: all output goes to a callback, errors/warnings always delivered | Library use: no stdout, errors captured with file + reason for strict mode |
| common/json.{h,cpp} | `jpreader::_xml_unescape` on every decoded plist string/key | zsign #419: `&amp;` read back raw, then escaped again on write (`&amp;amp;`), breaking installs |
| bundle.{h,cpp} | `m_mapEntitlements` (per-bundle entitlements by relative path, "/" = app) | zsign #420 style: one entitlements blob per executable instead of the profile's on everything |
| bundle.{h,cpp} | `m_setRemoveBundles` | Strip chosen extensions / App Clips before signing |
| bundle.{h,cpp} | `m_bStrict`; Info.plist write failures and plugin Info.plist read failures now fail; unparseable Mach-O fails in strict | Upstream ignored these return values |
| common/archive.cpp | Level 0 writes STORE entries (method 0), Unix modes in external attributes (made-by Unix), 256 KB write buffer; extraction restores Unix modes and fails on CRC mismatch | Speed for the local install server; executables keep +x; detect corrupt downloads |

| openssl.cpp | `CMSError` reports the OpenSSL error queue through ZLog warnings | Was printed to stdout |
| common/archive.cpp | Mach-O entries are always zipped with 0755 | Source zips without Unix modes (Windows) must not produce non-executable binaries |
| macho.{h,cpp} | `ZMachO::Classify`/`ProbeFile`: fat headers bounds-checked (nfat 1..32, every slice inside the file and starting with a Mach-O magic) before use; FAT_MAGIC_64 detected and refused by name; `m_strError` says why Init/Sign failed | B29: a Java class (CA FE BA BE) crashed zsign; B36: FAT_MAGIC_64 shipped unsigned; B40: bare "Failed!" |
| archo.{h,cpp} | `Init` bounds-checks every load command, section and the signature offset; load command free space measured to the first section or segment data (not `__text` only); LC_CODE_SIGNATURE needs 16 free bytes (was 4) | B29/B40: truncated Mach-Os read past the end; B30: 4 to 15 free bytes let the new command overwrite code |
| bundle.cpp | Mach-O detection uses `ZMachO::ProbeFile`; loose Mach-Os are signed with no entitlements unless `m_mapEntitlements` names the file; every signing error is "reason: path" | B29, B41 (helpers got the main app's entitlements), B40 |
| zsign_api.cpp | `GetSlices` requires each fat slice to start with a Mach-O magic; `zs_macho_kind` exposes the probe to Swift | B29: Swift and zsign agree on what is code |
| archo.{h,cpp} | `s_uExecSegLimit` (static) is now the member `m_uExecSegLimit` | B31: every slice of a fat file got the last slice's __TEXT size as execSegLimit, and concurrent signing raced on it |
| common/archive.{h,cpp} | Symlinks: zipped as S_IFLNK entries holding the target (lstat, not followed); extracted only in IPA mode, after every file, and refused when the target is absolute or leaves Payload/X.app (following the archive's own links, 40 hops) | B27: links were followed on zip (duplicates, or a loop) and lost on unzip |
| common/archive.{h,cpp} | IPA mode (`Extract(..., true)`) skips entries outside Payload/; `Archive(..., true)` writes only Payload/ | B35: __MACOSX, iTunesMetadata.plist and stray files went into the signed IPA |
| common/archive.cpp | Methods other than store and deflate, encrypted entries, names with NUL or over PATH_MAX, and duplicate names fail with the method name and the path; names are no longer trimmed | B32: deflate64/bzip2/LZMA/zstd entries were written as garbage; trimmed names collided |
| common/archive.cpp | General-purpose bit 11 (UTF-8) set on non-ASCII names | B33: other unzippers read the names as CP437 |
| common/fs.cpp | `EnumFolder` DT_UNKNOWN fallback uses `lstat` | B27: a link to a folder was walked into |
| bundle.cpp | Symlinks are sealed in files2 as `{symlink: target}` (left out of v1 `files`) and never treated as Mach-O; .xpc, and .bundle with a CFBundleExecutable that exists, are bundles (YTLite.bundle names one it never shipped, so it is sealed as resources); a bundle-looking folder with no flat Info.plist, ID or executable is refused in strict mode (resource-only frameworks skipped); a bundle the entitlement plan doesn't name is signed with none | B27, B36 (.xpc shipped unsigned, macOS-style frameworks), B41, B42 |
| zsign_api.cpp | `zs_unzip` flags (`ZS_UNZIP_STRICT`, `ZS_UNZIP_IPA`); `zs_zip` writes only Payload/ | B27, B35 |
| zsign_api.cpp | `zs_sign` refuses `bundle_id`, `display_name` and `bundle_version`: Info.plist edits happen in Swift (InfoPlistEditor) before signing; `zs_sha256_file` for verify()'s seal check | B28: zsign's plist writer turned emoji into CESU-8, shifted dates 8 h, overwrote CFBundleName; B34 |
| bundle.cpp | CodeResources hashing (`GenerateCodeResources`) runs on up to 4 threads into per-file slots; the plist is still built serially in sorted order | B23 stage 1: signing time on big resource sets. Output is byte-identical to the serial build (tools/corpus-check/determinism.sh) |
| zsign_api.cpp | `zs_crc32_file` (zlib) | B20: the virtual zip needs each file's CRC-32 without writing a zip |
| openssl.{h,cpp} | `ZSignAsset` owns its key, certificate and chain (refcounted copy, assignment and destructor, since bundle.cpp copies the asset per bundle); `Init` frees on every error path; `GenerateCMS` frees its certs, BIOs, CMS and attributes through one scratch struct; `GetCMSContent` frees its BIO and CMS | zsign #418 plus the CMS leaks it missed: about 125 KB per run, measured with ASan/LSan (tools/corpus-check/sanitizers/lsan.sh: before 124871 bytes zsign-owned, after 0) |
| common/fs.cpp, common/archive.cpp, macho.cpp, archo.cpp | Every write is checked, including the flush on `fclose`, `zipCloseFileInZip` and `zipClose`; failures log `strerror`; the fat re-layout (`.fato`) stops and cleans up on a failed write instead of renaming a truncated file over the original | B22: with the disk full, unzip left short files and reported success, zsign signed a truncated fat file, and zip returned a truncated IPA as success (tools/corpus-check/enospc.sh: 2/10 before, 17/17 after) |
| zsign_api.{h,cpp} | `ZS_ERR_NOSPACE` when any error in the call was ENOSPC or EDQUOT; `zs_zip` removes a partial IPA | B22: the app says "Not enough space", not "damaged" or "try again" |
| zsign_api.cpp (`zs_ocsp_parse`) | The OCSP answer counts only when `OCSP_basic_verify` accepts it against the issuer (directly, or a responder certificate the issuer made with id-kp-OCSPSigning, as Apple does) and `OCSP_check_validity` says it is current (5 minutes' clock slack); otherwise unknown | H1/C10: a hostile network could forge "good" or "revoked", or replay an old "good". tools/cert-linux: 16 OCSP cases, 7.3k fuzzed answers with no good/revoked flip, and a real answer from ocsp.apple.com verifies (`run --ocsp`) |

#415 (ExtensionKit points) is covered by B15 in Swift. #419 is tested end to end by the `ent_escape` synthetic case
(`& < > " '` and a literal `&amp;` survive the entitlements round trip).
