#!/usr/bin/env bash
# B23 stage 2 / B31 / B38 race check. Builds zsign with ThreadSanitizer, links race.cpp twice (with the API's
# g_lock, and with it removed), signs two synthetic apps concurrently and counts TSan reports.
# Expected today: 0 reports with the lock (it serialises every call), and a data race on ZArchO::s_uExecSegLimit
# without it. After B31 and B38 the no-lock build should report 0 (OpenSSL's own tables may still show up, as
# OpenSSL isn't instrumented). TSan needs an unlimited address space, so only timeout caps this run.
#   tools/corpus-check/race/tsan.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CERT=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
ZS=$ROOT/FastSign/Sources/ZSign
OSSL=$ROOT/.ios-cache/openssl-host/out
C=$ROOT/.ios-cache/zsign-tsan
W=$ROOT/build/corpus-check/race
mkdir -p "$W"
# Objects only (the fszsign link step fails without -fsanitize at link time; we don't need it).
timeout 1200 make -s -k -C "$ROOT/tools/zsign-linux" -j5 OUT="$C" EXTRA="-fsanitize=thread -g" > "$W/build.log" 2>&1
OBJS=$(find "$C/obj" -name '*.o' ! -name 'main.cpp.o' ! -name 'zsign_api.cpp.o')
F="-std=c++17 -O1 -g -fsanitize=thread -w -I$ZS -I$ZS/include -I$ZS/upstream -I$ZS/upstream/common -I$OSSL/include -DZSIGN_VERSION=1.1.3-fastsign"
g++ $F -c "$ROOT/tools/corpus-check/race/race.cpp" -o "$C/race.o" || exit 1
sed 's/std::lock_guard<std::mutex> guard(g_lock);/\/* race check: lock removed *\//' "$ZS/zsign_api.cpp" > "$C/zsign_api_nolock.cpp"
g++ $F -c "$ZS/zsign_api.cpp" -o "$C/api_lock.o" && g++ $F -c "$C/zsign_api_nolock.cpp" -o "$C/api_nolock.o" || exit 1
g++ -fsanitize=thread -o "$C/race-lock" "$C/race.o" "$C/api_lock.o" $OBJS "$OSSL/lib/libcrypto.a" -lz -lpthread -ldl || exit 1
g++ -fsanitize=thread -o "$C/race-nolock" "$C/race.o" "$C/api_nolock.o" $OBJS "$OSSL/lib/libcrypto.a" -lz -lpthread -ldl || exit 1
for v in lock nolock; do
  rm -rf "$W/A" "$W/B"; python3 -I "$ROOT/tools/corpus-check/race/race_apps.py" "$W" > /dev/null
  TSAN_OPTIONS="halt_on_error=0 report_signal_unsafe=0" timeout 600 "$C/race-$v" "$CERT/cert.p12" "$(cat "$CERT/password.txt")" \
    "$CERT/cert.mobileprovision" "$W/A" "$W/B" 1 > "$W/tsan-$v.txt" 2>&1
  echo "$v: $(grep -c 'WARNING: ThreadSanitizer' "$W/tsan-$v.txt") TSan reports; globals: $(grep -o "Location is global '[^']*'" "$W/tsan-$v.txt" | sort -u | tr '\n' ' ')"
done
