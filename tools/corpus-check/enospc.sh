#!/usr/bin/env bash
# B22 fault injection: runs the app's real Swift pipeline (enginecheck) with its work folder on a small tmpfs, at
# sizes from "can't even unzip" to "plenty", so the disk fills mid-unzip, mid-sign and mid-package. Every run must
# end in either OK or a plain "Not enough space" failure (never "damaged", never a crash, never silence).
#   bin/ios 'cd /work/tools/engine-linux && swift build -c release --scratch-path /work/.ios-cache/engine-linux'
#   tools/corpus-check/enospc.sh
# The tmpfs is tiny (a few MB of RAM) and goes with the container.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CERT=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
OUT=$ROOT/build/corpus-check/enospc; mkdir -p "$OUT"
IPA=$OUT/bulk.ipa
# 4 MB of incompressible resources, a 1 MB executable and a 1 MB fat dylib, so each stage needs a few MB.
python3 -I -c '
import os, random, sys, zipfile
sys.path.insert(0, sys.argv[1])
import gen_synthetic as g
f = g.base_files()
f[g.APP + "Syn"] = g.mk_macho(g.MH_EXECUTE, text_size=1 << 20, loads=["@rpath/Foo", "/usr/lib/libSystem.B.dylib"], rpaths=["@executable_path/Frameworks"])
# A fat dylib with no room for the signature in place, so zsign re-lays it out (the .fato path).
f[g.APP + "Frameworks/Fat.dylib"] = g.mk_fat([g.mk_macho(g.MH_DYLIB, text_size=1 << 19, dylib_id="@rpath/Fat.dylib", linkedit=0x4000),
                                             g.mk_macho(g.MH_DYLIB, text_size=1 << 19, sub=g.SUB_E, dylib_id="@rpath/Fat.dylib", linkedit=0x4000)])
r = random.Random(7)
for i in range(256):
    f[g.APP + "Resources/r%03d.bin" % i] = bytes(r.getrandbits(8) for _ in range(16384))
g.write(sys.argv[2], f)
' "$ROOT/tools/corpus-check" "$IPA"
U=$(python3 -I -c 'import sys, zipfile; print(sum(i.file_size for i in zipfile.ZipFile(sys.argv[1]).infolist()))' "$IPA")
echo "bulk.ipa: $(stat -c %s "$IPA") bytes, unpacked $U"
bad=0; n=0
sizes=""
for pct in 10 40 70 95 100 103 106 110 115 120 130 160 190 205 215 220 300; do
  size=$(( U * pct / 100 / 1024 + 64 ))k
  log=$OUT/t$pct.log
  echo | timeout 600 docker run -i --rm -u 1000:1000 -e HOME=/tmp --memory 2g \
    --tmpfs /fill:rw,size=$size,uid=1000,gid=1000,mode=0755 \
    -v /opt/ios-toolkit:/opt/ios:ro -v "$ROOT":/work:ro -v "$CERT":/cert:ro -w /work ios-toolkit \
    bash -c 'export PATH=/opt/ios/bin:$PATH; . /opt/ios/bin/ios-env; stdbuf -oL /work/.ios-cache/engine-linux/release/enginecheck /work/build/corpus-check/enospc/bulk.ipa /cert/cert.p12 "$(cat /cert/password.txt)" /cert/cert.mobileprovision /fill/work' \
    > "$log" 2>&1
  echo "rc=$?" >> "$log"
  n=$((n + 1))
  res=$(grep -m1 -E '^(OK |FAILED: )' "$log")
  if [ -z "$res" ]; then
    echo "FAIL ${pct}% ($size): no result line, $(tail -1 "$log")"; bad=$((bad + 1))
  elif [[ "$res" == FAILED:* ]] && ! grep -q "Not enough space\|Free up space" <<< "$res"; then
    echo "FAIL ${pct}% ($size): wrong message: $res"; bad=$((bad + 1))
  else
    echo "PASS ${pct}% ($size): ${res:0:150}"
    [[ "$res" == OK* ]] && sizes="$sizes $(awk '{print $5}' <<< "$res")"
  fi
done
# Every run that finished must have produced the same IPA: a short write that slipped through shows here.
if [ "$(tr ' ' '\n' <<< "$sizes" | sed '/^$/d' | sort -u | wc -l)" -gt 1 ]; then
  echo "FAIL: finished runs disagree on the IPA size:$sizes"; bad=$((bad + 1))
fi
echo "enospc: $((n - bad))/$n PASS"
[ $bad = 0 ]
