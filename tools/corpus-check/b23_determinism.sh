#!/usr/bin/env bash
# B23 oracle (clock frozen with .ios-cache/fixtime.so, built from fixtime/fixtime.c): the parallel-hash signer must produce the same signed tree as the serial one, at every thread count.
#   tools/corpus-check/b23_determinism.sh NAME [THREADS...]     (default threads: 1 2 6 16)
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CERT=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
n=$1; shift; th=("$@"); [ ${#th[@]} -gt 0 ] || th=(1 2 6 16)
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
s fszsign serial-a
s fszsign serial-b
python3 -I "$ROOT/tools/corpus-check/cmp_trees.py" "$W/serial-a" "$W/serial-b" | tail -1 | sed 's/^/serial vs serial: /'
for t in "${th[@]}"; do
  s fszsign-b23 "b23-t$t" ZS_THREADS=$t
  python3 -I "$ROOT/tools/corpus-check/cmp_trees.py" "$W/serial-a" "$W/b23-t$t" | tail -3 | sed "s/^/serial vs b23 t=$t: /"
  diff -rq --no-dereference "$W/serial-a" "$W/b23-t$t" > /dev/null && echo "serial vs b23 t=$t: raw bytes identical (CMS included)" || echo "serial vs b23 t=$t: RAW DIFF"
  rm -rf "$W/b23-t$t"
done
rm -rf "$W"
