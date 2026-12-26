#!/usr/bin/env bash
# Signs IPAs with Burrow and the classic path, through the app's own Swift pipeline, and compares every byte
# (enginecheck burrow-compare). The clock is frozen so signing times match, and hashing is fixed so both write their
# plists in the same order.
#   tools/corpus-check/burrow_compare.sh OPTIONS IPA...      OPTIONS: see BurrowCompare.swift; IPA paths inside the repo
set -euo pipefail
. "$(dirname "$0")/lib.sh"
options=$1; shift
toolkit "${LIMIT:-3600}" \
  "SWIFT_DETERMINISTIC_HASHING=1 LD_PRELOAD=$R/.ios-cache/fixtime.so $ENGINECHECK burrow-compare $C/cert.p12 \"\$(cat $C/password.txt)\" $C/cert.mobileprovision $R/build/corpus-check/work/compare.$$ $R/FastSign/Sources/Burrow/tests/same_ipa.py $options $*"
