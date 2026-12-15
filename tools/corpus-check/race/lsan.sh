#!/usr/bin/env bash
# B2 / zsign #418 leak check. Builds fszsign with AddressSanitizer (LeakSanitizer on exit), signs the synthetic
# `base` and `nested_bundles` cases (the second makes bundle.cpp copy the signing asset per bundle), and counts
# leaked bytes allocated under zsign code (zsign_leaked) apart from OpenSSL's once-per-process provider tables.
# Expected: zsign_leaked=0 after the fix; before it, the leak grows with every signed Mach-O. With BEFORE=1 it also builds master's
# openssl.{h,cpp} for comparison. ASan needs an unlimited address space, so only timeout caps this run.
#   python3 -I tools/corpus-check/gen_synthetic.py build/synthetic; tools/corpus-check/race/lsan.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CERT=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
OSSL=$ROOT/.ios-cache/openssl-host/out
W=$ROOT/build/corpus-check/lsan
mkdir -p "$W"
build() {  # $1 = output dir, $2 = optional ZS override dir
  local C=$1 ZS=${2:-$ROOT/FastSign/Sources/ZSign}
  timeout 1500 make -s -k -C "$ROOT/tools/zsign-linux" -j4 OUT="$C" ZS="$ZS" EXTRA="-fsanitize=address -fno-omit-frame-pointer -g" > "$W/build-$(basename "$C").log" 2>&1
  g++ -fsanitize=address -o "$C/fszsign" $(find "$C/obj" -name '*.o') "$OSSL/lib/libcrypto.a" -lz -lpthread -ldl || return 1
}
run() {  # $1 = binary, $2 = tag
  local n
  for n in base nested_bundles; do
    rm -rf "$W/$n.work" "$W/$n.ipa"
    ASAN_OPTIONS=detect_leaks=1:fast_unwind_on_malloc=0:malloc_context_size=40 timeout 600 "$1" sign "$ROOT/build/synthetic/$n.ipa" "$W/$n.ipa" "$W/$n.work" \
      "$CERT/cert.p12" "$(cat "$CERT/password.txt")" "$CERT/cert.mobileprovision" --strict > "$W/$2-$n.txt" 2>&1
    echo "$2 $n: rc=$? $(python3 -I - "$W/$2-$n.txt" <<'PY'
import re, sys
t = open(sys.argv[1], errors="replace").read()
ours = once = 0
for b in re.split(r"\n(?=(?:Direct|Indirect) leak of)", t)[1:]:
    n = int(re.match(r"\w+ leak of (\d+)", b).group(1))
    m = re.search(r" in ([A-Za-z_][\w:]*) \S*/(?:ZSign|zsign-linux)/\S+", b)
    if "LoadProviders" in b or "ossl_method_construct" in b:
        once += n   # OpenSSL's provider and method tables, built once per process
    elif m:
        ours += n
print("zsign_leaked=%d openssl_once=%d" % (ours, once))
PY
)"
    rm -rf "$W/$n.work" "$W/$n.ipa"
  done
}
build "$ROOT/.ios-cache/zsign-asan" || exit 1
run "$ROOT/.ios-cache/zsign-asan/fszsign" after
if [ -n "${BEFORE:-}" ]; then
  B=$ROOT/build/corpus-check/lsan/zs-before
  rm -rf "$B"; cp -r "$ROOT/FastSign/Sources/ZSign" "$B"
  git -C "$ROOT" show master:FastSign/Sources/ZSign/upstream/openssl.h > "$B/upstream/openssl.h"
  git -C "$ROOT" show master:FastSign/Sources/ZSign/upstream/openssl.cpp > "$B/upstream/openssl.cpp"
  build "$ROOT/.ios-cache/zsign-asan-before" "$B" || exit 1
  run "$ROOT/.ios-cache/zsign-asan-before/fszsign" before
  rm -rf "$B"
fi
