#!/usr/bin/env bash
# The reference virtual STORE zip (vzip.py) of a signed folder must unpack to exactly what ZS.zip produces, pass
# unzip -t, bsdtar and Python zipfile, pass verify.py, and serve exact bytes over HTTP for full, ranged and resumed
# fetches. The app's VirtualZip.swift follows the same layout.
#   tools/corpus-check/vzip_check.sh NAME
set -uo pipefail
. "$(dirname "$0")/lib.sh"
n=$1
W=$ROOT/build/corpus-check/vzip/$n; rm -rf "$W"; mkdir -p "$W"
zsign_sign "$ZSIGN_DIR/fszsign" "$(corpus_ipa "$n")" "$W/zs.ipa" "$W/folder" > "$W/sign.log" 2>&1 \
  || { echo "sign failed: $(tail -1 "$W/sign.log")"; exit 1; }
timeout 1800 python3 -I "$HARNESS/vzip.py" write "$W/folder" "$W/v.ipa" 2>&1 | sed 's/^/vzip: /'
echo "sizes: ZS.zip $(stat -c %s "$W/zs.ipa")  vzip $(stat -c %s "$W/v.ipa")"
unzip -tqq "$W/v.ipa" > "$W/unzip.txt" 2>&1 && echo "unzip -t: ok" || echo "unzip -t: FAIL $(head -2 "$W/unzip.txt")"
bsdtar -tf "$W/v.ipa" > /dev/null 2>"$W/bsdtar.txt" && echo "bsdtar -t: ok" || echo "bsdtar -t: FAIL $(head -2 "$W/bsdtar.txt")"
python3 -I -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); b=z.testzip(); print('zipfile testzip:', 'ok' if b is None else 'FAIL '+b); print('data descriptors:', sum(1 for i in z.infolist() if i.flag_bits & 8))" "$W/v.ipa"
python3 -I "$HARNESS/cmp_trees.py" "$W/zs.ipa" "$W/v.ipa" | tail -4 | sed 's/^/ZS.zip vs vzip: /'
timeout 1800 python3 -I "$HARNESS/verify.py" "$W/v.ipa" -q | tail -1 | sed 's/^/verify vzip: /'
# HTTP: exact Content-Length, full body, a resumed fetch and a tail-only range.
PORT=$((20000 + RANDOM % 20000))
timeout 300 python3 -I "$HARNESS/vzip.py" serve "$W/folder" $PORT 120 2>/dev/null &
SP=$!
for i in $(seq 50); do curl -s -o /dev/null -I "http://127.0.0.1:$PORT/a.ipa" && break; sleep 0.2; done
len=$(curl -sI "http://127.0.0.1:$PORT/a.ipa" | tr -d '\r' | awk 'tolower($1)=="content-length:"{print $2}')
echo "HEAD Content-Length $len (file $(stat -c %s "$W/v.ipa"))"
curl -s "http://127.0.0.1:$PORT/a.ipa" -o "$W/get.ipa"; cmp -s "$W/get.ipa" "$W/v.ipa" && echo "GET body: identical" || echo "GET body: DIFFERS"
half=$((len / 2))
curl -s -r 0-$((half - 1)) "http://127.0.0.1:$PORT/a.ipa" -o "$W/part.ipa"; curl -s -C $half "http://127.0.0.1:$PORT/a.ipa" -o "$W/part.ipa"
cmp -s "$W/part.ipa" "$W/v.ipa" && echo "resumed fetch: identical" || echo "resumed fetch: DIFFERS"
curl -s -r -1000 "http://127.0.0.1:$PORT/a.ipa" -o "$W/tail.bin"; tail -c 1000 "$W/v.ipa" | cmp -s - "$W/tail.bin" && echo "suffix range: identical" || echo "suffix range: DIFFERS"
code=$(curl -s -o /dev/null -w '%{http_code}' -r $((len + 5))- "http://127.0.0.1:$PORT/a.ipa"); echo "range past end: HTTP $code"
kill $SP 2>/dev/null; wait $SP 2>/dev/null
timeout 600 python3 -I "$HARNESS/vzip.py" rangetest "$W/folder" 200 2>/dev/null | sed 's/^/range mapper: /'
rm -rf "$W"
