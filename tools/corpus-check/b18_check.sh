#!/usr/bin/env bash
# B18 oracle: SpacePlan's prediction against the disk the real Swift pipeline actually uses. Runs enginecheck (no
# tamper, no vzip) under diskpeak.py, sampling the work folder, and compares with the plan's work-folder share:
# U + Z at packaging (the input IPA lives outside the work folder; installd's D only exists on a device).
#   tools/corpus-check/b18_check.sh NAME...        (IPA_DIR as engine_run.sh; prints TSV in MB)
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
IPA_DIR=${IPA_DIR:-build/corpus/ipa}
OUT=$ROOT/build/corpus-check/b18; mkdir -p "$OUT"
space() {
  timeout 600 docker run --rm -u 1000:1000 -e HOME=/tmp --memory 2g -v /opt/ios-toolkit:/opt/ios:ro \
    -v "$ROOT":/work -w /work ios-toolkit bash -c 'export PATH=/opt/ios/bin:$PATH; . /opt/ios/bin/ios-env;
    /work/.ios-cache/engine-linux/release/enginecheck space "$@"' _ "$@"
}
printf "ipa\tU_plan\tZ_plan\twork_plan\twork_measured\tmeasured/plan\tpeak_plan_download\theadroom\n"
for n in "$@"; do
  row=$(space "/work/$IPA_DIR/$n.ipa" | tail -1)
  U=$(cut -f3 <<<"$row"); Z=$(cut -f4 <<<"$row"); L=$(cut -f5 <<<"$row"); PD=$(cut -f6 <<<"$row")
  work=$ROOT/build/corpus-check/work/$n.engine
  ENGINE_ARGS=" " timeout 3600 python3 -I "$ROOT/tools/corpus-check/diskpeak.py" "$OUT/$n.peak" "$work" -- \
    "$ROOT/tools/corpus-check/engine_run.sh" "$n" > "$OUT/$n.log" 2>&1
  grep -q "^OK" "$OUT/$n.log" || { printf "%s\tengine run failed: %s\n" "$n" "$(grep -m1 FAIL "$OUT/$n.log")"; continue; }
  python3 -I - "$n" "$U" "$Z" "$L" "$PD" "$(cat "$OUT/$n.peak")" <<'PY'
import sys
n, U, Z, L, PD, M = sys.argv[1], *map(int, sys.argv[2:])
mb = 1 << 20
plan = U + Z
head = L + U // 100 + 50 * mb
print("%s\t%.1f\t%.1f\t%.1f\t%.1f\t%.3f\t%.1f\t%.1f" % (n, U / mb, Z / mb, plan / mb, M / mb, M / plan, PD / mb, head / mb))
PY
done
