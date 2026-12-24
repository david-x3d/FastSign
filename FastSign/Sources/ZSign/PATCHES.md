# FastSign's changes to zsign

`upstream/` is [zsign](https://github.com/zhlynn/zsign) 1.1.3 (commit 9299685, MIT, see `upstream/LICENSE`) with the
changes below. Each one is marked `FASTSIGN` in the source. zsign's `main.cpp` is left out: the app calls it through
`zsign_api.h`.

`tools/corpus-check` is where most of these are tested, on real apps and on small ones built to break a signer.

## Being a library

| File | Change | Why |
|---|---|---|
| common/log | `ZLog::SetSink` sends every message to a callback, and errors and warnings always reach it | Nothing goes to stdout, and an error arrives with its file and reason |
| common/log | `ZLog::Quiet` mutes one thread while it exists | Burrow uses a few of zsign's helpers on its own threads, and their messages mustn't reach a zsign run on another |
| openssl | `CMSError` reports OpenSSL's error queue as warnings | It was printed to stdout |
| openssl | `ZSignAsset` owns its key, certificate and chain, and `GenerateCMS` and `GetCMSContent` free what they make | About 125 KB leaked per signing (also zsign #418) |
| openssl | `ZSignAsset::PrivateKey()` | Burrow signs with the key directly |
| bundle | `m_bStrict`: an Info.plist that can't be read or written, or a Mach-O that can't be parsed, fails the signing | These errors were ignored, and the app didn't open |
| bundle, macho, archo | Every error is "reason: path" | Failures said only "Failed!" |
| zsign_api | `zs_sign` refuses a new bundle ID, name or version | FastSign edits Info.plist itself: zsign's plist writer broke emoji, shifted dates and overwrote CFBundleName |

## What is signed, and with what

| File | Change | Why |
|---|---|---|
| bundle | `m_mapEntitlements`: entitlements per bundle | Every executable got the profile's (zsign #420), command-line helpers too. A file the map doesn't name is signed with none |
| bundle | `m_setRemoveBundles`: extensions and App Clips to leave out | They go before anything is signed |
| bundle | `.xpc`, and a `.bundle` whose named executable exists and is a Mach-O, are signed as bundles. Any other `.bundle` is sealed as files | `.xpc` shipped unsigned, and some tweaks name an executable they never included |
| bundle | A folder that looks like a bundle but has no readable Info.plist, ID or executable is refused in strict mode, unless it holds no code | iOS refuses the app |
| bundle | `.dSYM` folders, `.DS_Store` and `locversion.plist` are matched by whole name | A name that only contained one of them was left out of the seal |
| bundle | Symlinks are sealed as links and never read as code | They were followed, so the seal didn't match |
| macho | `Classify` and `ProbeFile` decide what is code: fat headers are checked before use, and object files and GPU code are sealed as files | A Java class starts with the same bytes as a fat binary and crashed zsign. A leftover `.o` made the whole app fail |
| macho | 64-bit fat headers are refused by name | They shipped unsigned |

## Correct signatures

| File | Change | Why |
|---|---|---|
| archo | `Init` checks every load command, section and the signature's offset against the file | A truncated Mach-O was read past its end |
| archo | Room for a new load command is measured to the first section or segment with data, and 16 bytes are needed | With 4 to 15 bytes free, the new command overwrote code |
| archo | Room for a signature is what the load command says, not only what the file has. A file with room it doesn't mention is laid out again | iOS reads only what the load command says, so the end of the signature was cut off |
| archo | `execSegLimit` belongs to each slice | All slices of a fat binary got the last one's, and two signings at once raced on it |
| signing | DER entitlements: integers get their real length, and data is an octet string | Any integer but 1 gave entitlements iOS can't read |
| common/json | XML entities are decoded in every plist string and key | `&amp;` was escaped again on the way out (zsign #419) |
| bundle | CodeResources is hashed on up to four threads | Speed. The result is the same, byte for byte |

## Zip files

| File | Change | Why |
|---|---|---|
| common/archive | Level 0 writes stored entries, with Unix modes and a 256 KB buffer | The signed IPA only travels inside the phone |
| common/archive | Mach-O files are always executable (0755) | Zips made on Windows carry no modes |
| common/archive | Symlinks are zipped as links, and extracted last, only if they stay inside the app | They were followed or lost |
| common/archive | IPA mode reads and writes only `Payload/` | `__MACOSX` and iTunes files ended up in the signed IPA |
| common/archive | Extraction fails, naming the file, on a wrong checksum, encryption, an unknown compression method, a bad name, or two different files with one name. The same file twice is fine | Damaged files were written as if nothing was wrong |
| common/archive | Names outside ASCII are marked as UTF-8 | Other unzippers misread them |
| common/archive | A colon in a name is refused only on Windows | Real apps have them |
| common/fs | `EnumFolder` doesn't follow links when the file system gives no type | A link to a folder was walked into |

## Running out of space

Every write is checked, down to closing the file. A full disk is `ZS_ERR_NOSPACE`, and a half-written IPA is deleted.
Before, unzipping left short files and signing could replace a good binary with a cut one, both reported as success.

## Added to the C API

`zs_macho_kind`, `zs_macho_inspect`, `zs_sha256_file` and `zs_crc32_file` give the app zsign's own view of a file.
`zs_ocsp_parse` only believes an answer that Apple signed and that is current; anything else is "unknown".
