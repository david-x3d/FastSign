#!/usr/bin/env bash
# Signs IPAs with the flash signer and the classic path, through the app's own Swift pipeline, and compares every byte
# (enginecheck flash-compare). The clock is frozen so signing times match, and
# hashing is fixed so both write their plists in the same order.
#   tools/corpus-check/flash_compare.sh OPTIONS IPA...      OPTIONS: see FlashCompare.swift; IPA paths inside the repo
#   SYNTH=/path/to/synthetic mounts that folder at /synthetic
set -euo pipefail
. "$(dirname "$0")/lib.sh"
options=$1; shift
mounts=(-v "$ROOT":/work -v "$CERT":/cert:ro)
[ -z "${SYNTH:-}" ] || mounts+=(-v "$SYNTH":/synthetic:ro)
toolkit "${LIMIT:-3600}" --memory "${MEMORY:-8g}" "${mounts[@]}" -- \
  "SWIFT_DETERMINISTIC_HASHING=1 LD_PRELOAD=/work/.ios-cache/fixtime.so $ENGINECHECK flash-compare /cert/cert.p12 \"\$(cat /cert/password.txt)\" /cert/cert.mobileprovision /work/build/corpus-check/work/compare.$$ /work/tools/flash-linux/same_ipa.py $options $*"
