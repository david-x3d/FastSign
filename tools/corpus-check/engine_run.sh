#!/usr/bin/env bash
# Runs the app's real Swift pipeline (SignPipeline.run via tools/engine-linux enginecheck) over corpus IPAs in
# the iOS toolkit. The test certificate folder is mounted read-only; nothing is copied.
#   tools/corpus-check/engine_run.sh [NAME...]     (default: every IPA in build/corpus/ipa)
# Build first: bin/ios 'cd /work/tools/engine-linux && swift build -c release --scratch-path /work/.ios-cache/engine-linux'
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CERT=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
OUT=$ROOT/build/corpus-check/engine; mkdir -p "$OUT"
names=("$@"); [ ${#names[@]} -gt 0 ] || names=($(cd "$ROOT/build/corpus/ipa" && ls *.ipa | sed 's/\.ipa$//'))
for n in "${names[@]}"; do
  echo "== $n"
  set +e
  echo | timeout 3600 docker run -i --rm -u 1000:1000 -e HOME=/tmp --memory 6g \
    -v /opt/ios-toolkit:/opt/ios:ro -v "$ROOT":/work -v "$CERT":/cert:ro -w /work ios-toolkit \
    bash -c 'export PATH=/opt/ios/bin:$PATH; . /opt/ios/bin/ios-env; /work/.ios-cache/engine-linux/release/enginecheck /work/build/corpus/ipa/'"$n"'.ipa /cert/cert.p12 "$(cat /cert/password.txt)" /cert/cert.mobileprovision /work/build/corpus-check/work/'"$n"'.engine --tamper' > "$OUT/$n.log" 2>&1
  echo "rc=$?" >> "$OUT/$n.log"
  set -e
  rm -rf "$ROOT/build/corpus-check/work/$n.engine"
  grep -E "^(OK|FAIL|tamper|rc=)|error|Error|failed" "$OUT/$n.log" | grep -v "^log: zsign: " | head -4
done
