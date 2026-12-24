#!/usr/bin/env bash
# Runs the app's real Swift pipeline (SignPipeline.run, through tools/engine-linux's enginecheck) over corpus IPAs.
#   tools/corpus-check/engine_run.sh [NAME...]     (default: every IPA in build/corpus/ipa)
#   IPA_DIR=build/synthetic ENGINE_ARGS="--id com.x --name X" tools/corpus-check/engine_run.sh plist_fidelity
#   KEEP_WORK=1 keeps build/corpus-check/work/NAME.engine (with --vzip: vzip.ipa and zs.ipa, ZS.zip of the same folder)
# ENGINE_ARGS is split on spaces, so no argument can contain one.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
IPA_DIR=${IPA_DIR:-build/corpus/ipa}
ENGINE_ARGS=${ENGINE_ARGS:---tamper}
OUT=$ROOT/build/corpus-check/engine; mkdir -p "$OUT"
names=("$@"); [ ${#names[@]} -gt 0 ] || names=($(cd "$ROOT/$IPA_DIR" && ls *.ipa | sed 's/\.ipa$//'))
for n in "${names[@]}"; do
  echo "== $n"
  set +e
  toolkit 3600 \
    "$ENGINECHECK $R/$IPA_DIR/$n.ipa $C/cert.p12 \"\$(cat $C/password.txt)\" $C/cert.mobileprovision $R/build/corpus-check/work/$n.engine $ENGINE_ARGS" \
    > "$OUT/$n.log" 2>&1
  echo "rc=$?" >> "$OUT/$n.log"
  set -e
  [ -n "${KEEP_WORK:-}" ] || rm -rf "$ROOT/build/corpus-check/work/$n.engine"
  grep -E "^(OK|FAIL|FAILED|tamper|rc=)|error|Error|failed" "$OUT/$n.log" | grep -v "^log: zsign: " | head -6
done
