#!/usr/bin/env bash
# The parallel-hash signer must produce the same signed tree, byte for byte, as a serial build. The wall clock is
# frozen with .ios-cache/fixtime.so (fixtime/fixtime.c) so even the CMS signing time matches.
#   tools/corpus-check/determinism.sh NAME [RUNS]     (default 3 parallel runs)
# SERIAL_BIN (default fszsign-serial) is a build with serial CodeResources hashing; PAR_BIN defaults to fszsign.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
n=$1; runs=${2:-3}; SERIAL_BIN=${SERIAL_BIN:-fszsign-serial}; PAR_BIN=${PAR_BIN:-fszsign}
ipa=$(corpus_ipa "$n")
W=$ROOT/build/corpus-check/determinism/$n; rm -rf "$W"; mkdir -p "$W"
sign() { # SIGNER TAG: signs into $W/TAG and reports time and peak RSS
  local bin=$1 tag=$2
  zsign_sign "$ZSIGN_DIR/$bin" "$ipa" "$W/$tag.ipa" "$W/$tag" \
    env LD_PRELOAD="$ROOT/.ios-cache/fixtime.so" python3 -I "$HARNESS/rss_peak.py" "$W/$tag.rss" > "$W/$tag.log" 2>&1 \
    || { echo "$tag: sign failed: $(tail -1 "$W/$tag.log")"; return 1; }
  echo "$tag: $(grep -o 'sign [0-9.]*s' "$W/$tag.log"), peak RSS $(cat "$W/$tag.rss") KB"
  rm -f "$W/$tag.ipa"
}
sign "$SERIAL_BIN" serial-a
sign "$SERIAL_BIN" serial-b
python3 -I "$HARNESS/cmp_trees.py" "$W/serial-a" "$W/serial-b" | tail -1 | sed 's/^/serial vs serial: /'
for r in $(seq 1 "$runs"); do
  sign "$PAR_BIN" "par-$r"
  python3 -I "$HARNESS/cmp_trees.py" "$W/serial-a" "$W/par-$r" | tail -3 | sed "s/^/serial vs parallel run $r: /"
  diff -rq --no-dereference "$W/serial-a" "$W/par-$r" > /dev/null && echo "serial vs parallel run $r: raw bytes identical (CMS included)" || echo "serial vs parallel run $r: RAW DIFF"
  rm -rf "$W/par-$r"
done
rm -rf "$W"
