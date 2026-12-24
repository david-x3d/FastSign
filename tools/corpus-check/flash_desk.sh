#!/usr/bin/env bash
# What the flash signer keeps ready between a page opening and the tap, and what it must not (enginecheck flash-desk).
#   tools/corpus-check/flash_desk.sh IPA_A IPA_B      two IPAs inside the repo that the flash signer signs
set -euo pipefail
. "$(dirname "$0")/lib.sh"
toolkit "${LIMIT:-1200}" \
  "SWIFT_DETERMINISTIC_HASHING=1 LD_PRELOAD=$R/.ios-cache/fixtime.so $ENGINECHECK flash-desk $C/cert.p12 \"\$(cat $C/password.txt)\" $C/cert.mobileprovision $R/build/corpus-check/work/desk.$$ $*"
