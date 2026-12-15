#!/usr/bin/env bash
# Runs the app's real Swift pipeline (SignPipeline.run via tools/engine-linux enginecheck) over corpus IPAs in
# the iOS toolkit. The test certificate folder is mounted read-only; nothing is copied.
#   tools/corpus-check/engine_run.sh [NAME...]     (default: every IPA in build/corpus/ipa)
#   IPA_DIR=build/synthetic ENGINE_ARGS="--id com.x --name X" tools/corpus-check/engine_run.sh plist_fidelity
#   KEEP_WORK=1 keeps build/corpus-check/work/NAME.engine (with --vzip: vzip.ipa and zs.ipa, ZS.zip of the same folder)
# Build first: bin/ios 'cd /work/tools/engine-linux && swift build -c release --scratch-path /work/.ios-cache/engine-linux'
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CERT=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
IPA_DIR=${IPA_DIR:-build/corpus/ipa}
ENGINE_ARGS=${ENGINE_ARGS:---tamper}
OUT=$ROOT/build/corpus-check/engine; mkdir -p "$OUT"
names=("$@"); [ ${#names[@]} -gt 0 ] || names=($(cd "$ROOT/$IPA_DIR" && ls *.ipa | sed 's/\.ipa$//'))
for n in "${names[@]}"; do
  echo "== $n"
  set +e
  echo | timeout 3600 docker run -i --rm -u 1000:1000 -e HOME=/tmp --memory 6g \
    -v /opt/ios-toolkit:/opt/ios:ro -v "$ROOT":/work -v "$CERT":/cert:ro -w /work ios-toolkit \
    bash -c 'export PATH=/opt/ios/bin:$PATH; . /opt/ios/bin/ios-env; /work/.ios-cache/engine-linux/release/enginecheck /work/'"$IPA_DIR/$n"'.ipa /cert/cert.p12 "$(cat /cert/password.txt)" /cert/cert.mobileprovision /work/build/corpus-check/work/'"$n"'.engine '"$ENGINE_ARGS" > "$OUT/$n.log" 2>&1
  echo "rc=$?" >> "$OUT/$n.log"
  set -e
  [ -n "${KEEP_WORK:-}" ] || rm -rf "$ROOT/build/corpus-check/work/$n.engine"
  grep -E "^(OK|FAIL|FAILED|tamper|rc=)|error|Error|failed" "$OUT/$n.log" | grep -v "^log: zsign: " | head -6
done
