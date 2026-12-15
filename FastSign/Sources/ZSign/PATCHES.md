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

Not ported yet: zsign #418 (leaks: ZSignAsset never frees its key/cert; one leak per signing run), #415
(ExtensionKit points: upstream's plugin rename already walks Extensions/*.appex; the remaining part is unclear without
the PR text).
