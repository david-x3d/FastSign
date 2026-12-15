#!/usr/bin/env bash
# B23 oracle (clock frozen with .ios-cache/fixtime.so, built from fixtime/fixtime.c): the parallel-hash signer
# (fszsign, 4 threads since B23 stage 1 shipped) must produce the same signed tree, byte for byte, as a serial build.
#   tools/corpus-check/b23_determinism.sh NAME [RUNS]     (default 3 parallel runs)
# SERIAL_BIN (default fszsign-serial) is a build from before B23 stage 1; PAR_BIN defaults to fszsign.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CERT=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
n=$1; runs=${2:-3}; SERIAL_BIN=${SERIAL_BIN:-fszsign-serial}; PAR_BIN=${PAR_BIN:-fszsign}
ipa=$ROOT/build/corpus/ipa/$n.ipa; [ -f "$ipa" ] || ipa=$ROOT/build/synthetic/$n.ipa
W=$ROOT/build/corpus-check/b23/$n; rm -rf "$W"; mkdir -p "$W"
PW=$(cat "$CERT/password.txt")
s() { # signer tag env
  local bin=$1 tag=$2; shift 2
  local t0=$(date +%s.%N)
  ( ulimit -v 12000000; env LD_PRELOAD="$ROOT/.ios-cache/fixtime.so" "$@" python3 -I "$ROOT/tools/corpus-check/peak.py" "$W/$tag.rss" timeout 1800 "$ROOT/.ios-cache/zsign-linux/$bin" sign "$ipa" "$W/$tag.ipa" "$W/$tag" "$CERT/cert.p12" "$PW" "$CERT/cert.mobileprovision" --strict ) > "$W/$tag.log" 2>&1 || { echo "$tag: sign failed: $(tail -1 "$W/$tag.log")"; return 1; }
  echo "$tag: $(grep -o 'sign [0-9.]*s' "$W/$tag.log"), peak RSS $(cat "$W/$tag.rss") KB"
  rm -f "$W/$tag.ipa"
}
s "$SERIAL_BIN" serial-a
s "$SERIAL_BIN" serial-b
python3 -I "$ROOT/tools/corpus-check/cmp_trees.py" "$W/serial-a" "$W/serial-b" | tail -1 | sed 's/^/serial vs serial: /'
for r in $(seq 1 "$runs"); do
  s "$PAR_BIN" "par-$r"
  python3 -I "$ROOT/tools/corpus-check/cmp_trees.py" "$W/serial-a" "$W/par-$r" | tail -3 | sed "s/^/serial vs parallel run $r: /"
  diff -rq --no-dereference "$W/serial-a" "$W/par-$r" > /dev/null && echo "serial vs parallel run $r: raw bytes identical (CMS included)" || echo "serial vs parallel run $r: RAW DIFF"
  rm -rf "$W/par-$r"
done
rm -rf "$W"
