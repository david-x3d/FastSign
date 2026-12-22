#!/usr/bin/env bash
# What the flash signer keeps ready between a page opening and the tap, and what it must not (enginecheck flash-desk).
#   tools/corpus-check/flash_desk.sh IPA_A IPA_B      two IPAs inside the repo that the flash signer signs
set -euo pipefail
. "$(dirname "$0")/lib.sh"
toolkit "${LIMIT:-1200}" --memory "${MEMORY:-8g}" -v "$ROOT":/work -v "$CERT":/cert:ro -- \
  "SWIFT_DETERMINISTIC_HASHING=1 LD_PRELOAD=/work/.ios-cache/fixtime.so $ENGINECHECK flash-desk /cert/cert.p12 \"\$(cat /cert/password.txt)\" /cert/cert.mobileprovision /work/build/corpus-check/work/desk.$$ $*"
