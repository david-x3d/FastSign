# corpus-check: signing regression harness

Checks that FastSign's signer still produces IPAs installd will accept, on real apps and on hand-built edge cases,
without trusting zsign's own verdict. Linux only. Two signers are under test:

- **fszsign**, FastSign's zsign C API built for Linux (tools/zsign-linux): unzip, sign, verify and STORE zip, the
  same calls the app makes.
- **enginecheck**, the app's whole Swift pipeline (`SignPipeline.run` from tools/engine-linux), run in the
  iOS toolkit container. It covers what FastSign does around zsign: bundle hygiene, tweak fixes, refusals, the
  space plan and the virtual zip.

Independent checkers judge the output: `verify.py` (zip readers, Mach-O signatures, CodeResources seals,
entitlements, profile), optionally `rcodesign verify`, and `cmp_trees.py` for byte-level comparisons.

## Setup

    scripts/build-openssl.sh --host                 # host OpenSSL for the Linux zsign build
    make -C tools/zsign-linux -j5                   # .ios-cache/zsign-linux/fszsign
    bin/ios 'cd /work/tools/engine-linux && swift build -c release --scratch-path /work/.ios-cache/engine-linux'
    gcc -shared -fPIC -O2 -o .ios-cache/fixtime.so tools/corpus-check/fixtime/fixtime.c   # determinism.sh only

Other signer builds (a serial build for determinism.sh, an older one for before/after numbers) sit next to fszsign
in `.ios-cache/zsign-linux` under their own names: build into another folder with `make OUT=DIR` and copy its
fszsign across.

The test certificate folder holds `cert.p12`, `password.txt` and `cert.mobileprovision`. It comes from
`FASTSIGN_TEST_CERT` (default `~/.local/share/fastsign-signer/test-cert`) and is never copied into the repo.

## Inputs

    tools/corpus-check/fetch.sh                      # real IPAs from manifest.tsv into build/corpus/ipa, SHA-256 checked
    python3 -I tools/corpus-check/gen_synthetic.py   # synthetic edge cases into build/synthetic (CASES.tsv lists them)

The corpus is about 3.7 GB. The synthetic set is small and deterministic: names, symlinks, zip quirks, nested
bundles, FAT and dSYM Mach-Os, plist formats, encrypted binaries and so on.

## Scripts

Scripts that take a NAME look in build/corpus/ipa first, then build/synthetic.

| Script | Checks |
|---|---|
| `run.sh [--signer B] [--only NAME] [--keep] [--rcodesign]` | Signs every corpus IPA with fszsign and runs verify.py (and rcodesign) on each. Writes summary.tsv. |
| `synth_check.py SYNTH_DIR WORK_DIR [--gate]` | Every synthetic case through fszsign plus a case-specific check. `--gate` fails on any departure from the promised behaviour. |
| `engine_run.sh [NAME...]` | The Swift pipeline over corpus IPAs, `--tamper` by default (a flipped byte must fail verification). |
| `engine_synth.sh` | The synthetic cases FastSign handles in Swift, through the pipeline, then verify.py. |
| `enospc.sh` | Fills the work folder's disk mid-unzip, mid-sign and mid-package. Every run must end OK or "Not enough space". |
| `space_check.sh NAME...` | SpacePlan's prediction against the work folder's measured peak disk use. |
| `determinism.sh NAME [RUNS]` | The parallel-hash signer against a serial build, byte for byte, CMS included (clock frozen with fixtime.so). |
| `perf.sh "BUILD..." NAME...` | Before/after table per build: whole command and sign step time, peak RSS, peak disk. |
| `vzip_check.sh NAME` | The reference virtual zip (vzip.py) against ZS.zip: same files, three zip readers, verify.py, exact HTTP ranges. |
| `vzip_edge_check.sh` | The virtual zip on symlinks, a sparse 4.6 GB file (zip64 sizes and offsets) and an NFD name. |
| `changeset.py ORIGINAL SIGNED` | Lists what signing changed and whether a zip-native signer's extraction rule covers it. |
| `device_proof.sh [--big]` | Builds signed IPAs into build/device-proof for cases only a real device can judge. |
| `flash_compare.sh OPTIONS IPA...` | Every byte the flash signer ships against the classic path's, through the app's own pipeline. OPTIONS are described in FlashCompare.swift; a number picks random install options from that seed. |
| `flash_desk.sh IPA_A IPA_B` | What the flash signer keeps ready between a page opening and the tap: used only for the same app and options, right with 8 threads at once, stopped when the IPA changes on disk. |
| `gen_random.py OUTDIR FIRSTSEED COUNT` | Small random apps, many of them odd or broken, to feed flash_compare.sh. |
| `sanitizers/lsan.sh` | LeakSanitizer on the signing path; zsign-owned leaks must be 0. |
| `sanitizers/tsan.sh` | ThreadSanitizer on two concurrent signs, with and without zsign_api's global lock. |

Helpers: `lib.sh` (paths, `zsign_sign`, `toolkit`, `corpus_ipa`), `macho.py` (Mach-O and code signature parser),
`verify.py`, `cmp_trees.py`, `rcs_verify.py`, `survey.py` (zip and bundle features per IPA), `rss_peak.py` and
`disk_peak.py` (peak memory and disk of a command), `vzip.py` (reference virtual STORE zip that VirtualZip.swift
follows).

## Rules

- Everything big lives under build/ (gitignored, on disk). Never /tmp, which can be RAM.
- Every step runs under `timeout`. fszsign also runs under a 12 GB address-space `ulimit` and the container under
  a docker memory cap. The sanitizer builds need unlimited address space, so only the timeout caps them.
- The certificate password goes to the signer as an argument and is never printed or logged.
- Delete build/corpus and build/corpus-check when done.
