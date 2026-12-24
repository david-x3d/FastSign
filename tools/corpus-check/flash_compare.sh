#!/usr/bin/env bash
# Signs IPAs with the flash signer and the classic path, through the app's own Swift pipeline, and compares every byte
# (enginecheck flash-compare). The clock is frozen so signing times match, and
# hashing is fixed so both write their plists in the same order.
#   tools/corpus-check/flash_compare.sh OPTIONS IPA...      OPTIONS: see FlashCompare.swift; IPA paths inside the repo
set -euo pipefail
. "$(dirname "$0")/lib.sh"
options=$1; shift
toolkit "${LIMIT:-3600}" \
  "SWIFT_DETERMINISTIC_HASHING=1 LD_PRELOAD=$R/.ios-cache/fixtime.so $ENGINECHECK flash-compare $C/cert.p12 \"\$(cat $C/password.txt)\" $C/cert.mobileprovision $R/build/corpus-check/work/compare.$$ $R/tools/flash-linux/same_ipa.py $options $*"
