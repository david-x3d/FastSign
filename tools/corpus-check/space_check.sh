#!/usr/bin/env bash
# SpacePlan's prediction against the disk the real Swift pipeline uses. Runs enginecheck (no tamper, no virtual zip)
# under disk_peak.py, sampling the work folder, and compares the peak with the plan's work-folder share: unpacked
# app (U) plus the STORE zip (Z) at packaging. The input IPA lives outside the work folder, and installd's copy
# only exists on a device.
#   tools/corpus-check/space_check.sh NAME...        (IPA_DIR as engine_run.sh; prints TSV in MB)
set -uo pipefail
. "$(dirname "$0")/lib.sh"
IPA_DIR=${IPA_DIR:-build/corpus/ipa}
OUT=$ROOT/build/corpus-check/space; mkdir -p "$OUT"
printf "ipa\tU_plan\tZ_plan\twork_plan\twork_measured\tmeasured/plan\tpeak_plan_download\theadroom\n"
for n in "$@"; do
  row=$(toolkit 600 --memory 2g -v "$ROOT":/work -- "$ENGINECHECK space /work/$IPA_DIR/$n.ipa" | tail -1)
  U=$(cut -f3 <<<"$row"); Z=$(cut -f4 <<<"$row"); L=$(cut -f5 <<<"$row"); PD=$(cut -f6 <<<"$row")
  work=$ROOT/build/corpus-check/work/$n.engine
  ENGINE_ARGS=" " timeout 3600 python3 -I "$HARNESS/disk_peak.py" "$OUT/$n.peak" "$work" -- \
    "$HARNESS/engine_run.sh" "$n" > "$OUT/$n.log" 2>&1
  grep -q "^OK" "$OUT/$n.log" || { printf "%s\tengine run failed: %s\n" "$n" "$(grep -m1 FAIL "$OUT/$n.log")"; continue; }
  python3 -I - "$n" "$U" "$Z" "$L" "$PD" "$(cat "$OUT/$n.peak")" <<'PY'
import sys
name, unpacked, zipped, largest, peak_download, measured = sys.argv[1], *map(int, sys.argv[2:])
mb = 1 << 20
plan = unpacked + zipped
headroom = largest + unpacked // 100 + 50 * mb
print("%s\t%.1f\t%.1f\t%.1f\t%.1f\t%.3f\t%.1f\t%.1f" % (name, unpacked / mb, zipped / mb, plan / mb, measured / mb,
                                                       measured / plan, peak_download / mb, headroom / mb))
PY
done
