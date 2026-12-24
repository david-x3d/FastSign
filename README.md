# FastSign

FastSign signs and installs iOS apps on the iPhone itself. Give it an IPA and your own Apple developer certificate, and
it signs the app and hands it to iOS. Nothing you sign is uploaded anywhere, and neither is your certificate.

It's written in SwiftUI for iOS 17 and later, and looks its best on iOS 26.

- **Two signers.** zsign, patched, signs anything. Burrow, our own, signs an IPA without unpacking it (Settings, Faster
  signing) and leaves whatever is unusual to zsign.
- **Sources.** Reads AltStore and Feather sources, hundreds of megabytes of them if need be.
- **Tweaked apps.** Fixes the usual reasons they close on opening: load paths, missing libraries, bundles iOS refuses.
- **Says what went wrong.** When iOS turns an app down, FastSign works out why and what to do about it.

You can get the app at [app.fastsign.dev](https://app.fastsign.dev), or build it.

## Building

You need Swift 6.4 or Xcode 27, and [xtool](https://xtool.sh), which builds iOS apps on Linux and macOS.

    bin/build                # build/FastSign.ipa, unsigned, with the debug screens
    bin/build --release      # the optimised build

Sign the IPA with whatever you normally use. From then on, FastSign can sign itself.

Some things are only in the builds we publish:

- The store. Its client isn't in this repository, so your build opens on Sources, with none added. Everything else works
  the same, with any source you add or any IPA you open.
- Your build doesn't look for updates, since ours would replace it.

## How an install works

1. **Sign.** `SignPipeline` works out the entitlements each bundle gets, applies what you asked for, repairs what would
   stop the app from opening, signs every bundle and checks the result.
2. **Serve.** iOS only installs over the web, so a small server on the iPhone serves the signed app at
   `http://127.0.0.1`, on a random port and path. Only that iPhone can reach it.
3. **Ask iOS.** iOS wants an HTTPS address for the manifest that names the app. A stateless Worker answers with one, and
   can only ever point an iPhone at itself (`server/manifest`).
4. **Confirm.** Every signed app gets a private URL scheme, which is how FastSign knows that it landed.

`InstallRun` drives the four. [docs/BURROW.md](docs/BURROW.md) explains how Burrow signs.

## Finding your way around

| Path | What |
|---|---|
| `FastSign/Sources/FastSign/Contract.swift` | The types the screens and the engine share, and the `SigningEngine` protocol |
| `FastSign/Sources/FastSign/Engine/` | Certificates, signing, installing, working out what went wrong. No SwiftUI |
| `FastSign/Sources/FastSign/Feed/` | The catalogue and sources |
| `FastSign/Sources/FastSign/Model/` | The app's state: Library, catalogue, the install under way |
| `FastSign/Sources/FastSign/Views/` | The screens. `Views/Design` has the colours, type and shared parts |
| `FastSign/Sources/FastSign/Debug/` | Debug builds only: any screen, in any state, with made-up data |
| `FastSign/Sources/Burrow/` | Burrow, in C++, with a C API (`include/burrow.h`) |
| `FastSign/Sources/ZSign/` | zsign with a C API. `PATCHES.md` lists what we changed |
| `FastSign/Vendor/openssl/` | OpenSSL's libcrypto for iOS, made by `scripts/build-openssl.sh` |
| `server/manifest/` | The manifest Worker |
| `tools/` | The tests |
| `docs/` | What isn't obvious from the code |

## Tests

    bin/test                 # everything, on Linux
    bin/test engine sources  # some of it

They compile the app's own files and need no iPhone and no certificate: the ones they sign with are made on the spot.
`node server/manifest/test.mjs` tests the Worker. `tools/corpus-check` signs real apps, and small ones built to break a
signer, and checks the result with code that shares nothing with either signer.

## On an iPhone

    bin/ship                 # build, sign, install over Wi-Fi, open
    bin/look                 # a screenshot, into build/shots
    bin/tap X Y              # and bin/drag X1 Y1 X2 Y2
    bin/dev ...              # any pymobiledevice3 command

These need [pymobiledevice3](https://github.com/doronz88/pymobiledevice3), a paired iPhone (`FS_UDID`), zsign, and a
folder with `cert.p12`, `cert.mobileprovision` and `password.txt` (`FASTSIGN_TEST_CERT`).

Debug builds open on any screen in any state: `-FSLens <name>` as a launch argument, with the names listed in `Debug/`.

## Licence

FastSign is [AGPL-3.0](LICENSE): use it, change it and share it, but share your changes the same way, also
when your version runs on a server. The name FastSign, its icon and the groundhog aren't part of that, so give your
version its own.

It includes [zsign](https://github.com/zhlynn/zsign) (MIT) with minizip (zlib),
[OpenSSL](https://github.com/openssl/openssl) (Apache 2.0), [ElleKit](https://github.com/tealbathingsuit/ellekit)
(BSD 3-Clause) and IBM Plex Mono (SIL OFL 1.1, renamed as it asks).

Only sign apps you're allowed to, with a certificate that's yours to use.
