#!/usr/bin/env bash
# Concurrency check for zsign. Builds it with ThreadSanitizer, links race.cpp twice (with zsign_api's g_lock, and
# with it removed), signs two synthetic apps concurrently and counts TSan reports. With the lock there should be
# none, as it serialises every call. Without it, TSan reports whatever state zsign still shares between calls (the log
# sink, for one); OpenSSL isn't instrumented, so its own tables may show up too. TSan needs an unlimited address
# space, so only timeout caps this run.
#   tools/corpus-check/sanitizers/tsan.sh
set -uo pipefail
. "$(dirname "$0")/../lib.sh"
ZS=$ROOT/FastSign/Sources/ZSign
OSSL=$ROOT/.ios-cache/openssl-host/out
C=$ROOT/.ios-cache/zsign-tsan
W=$ROOT/build/corpus-check/tsan
mkdir -p "$W"
# Objects only: the fszsign link step fails without -fsanitize at link time, and race.cpp replaces main.cpp.
timeout 1200 make -s -k -C "$ROOT/tools/zsign-linux" -j5 OUT="$C" EXTRA="-fsanitize=thread -g" > "$W/build.log" 2>&1
OBJS=$(find "$C/obj" -name '*.o' ! -name 'main.cpp.o' ! -name 'zsign_api.cpp.o')
F="-std=c++17 -O1 -g -fsanitize=thread -w -I$ZS -I$ZS/include -I$ZS/upstream -I$ZS/upstream/common -I$OSSL/include -DZSIGN_VERSION=1.1.3-fastsign"
g++ $F -c "$HARNESS/sanitizers/race.cpp" -o "$C/race.o" || exit 1
sed 's/std::lock_guard<std::mutex> guard(g_lock);/\/* race check: lock removed *\//' "$ZS/zsign_api.cpp" > "$C/zsign_api_nolock.cpp"
g++ $F -c "$ZS/zsign_api.cpp" -o "$C/api_lock.o" && g++ $F -c "$C/zsign_api_nolock.cpp" -o "$C/api_nolock.o" || exit 1
g++ -fsanitize=thread -o "$C/race-lock" "$C/race.o" "$C/api_lock.o" $OBJS "$OSSL/lib/libcrypto.a" -lz -lpthread -ldl || exit 1
g++ -fsanitize=thread -o "$C/race-nolock" "$C/race.o" "$C/api_nolock.o" $OBJS "$OSSL/lib/libcrypto.a" -lz -lpthread -ldl || exit 1
for v in lock nolock; do
  rm -rf "$W/A" "$W/B"; python3 -I "$HARNESS/sanitizers/race_apps.py" "$W" > /dev/null
  TSAN_OPTIONS="halt_on_error=0 report_signal_unsafe=0" timeout 600 "$C/race-$v" "$CERT/cert.p12" "$(cat "$CERT/password.txt")" \
    "$CERT/cert.mobileprovision" "$W/A" "$W/B" 1 > "$W/tsan-$v.txt" 2>&1
  echo "$v: $(grep -c 'WARNING: ThreadSanitizer' "$W/tsan-$v.txt") TSan reports; globals: $(grep -o "Location is global '[^']*'" "$W/tsan-$v.txt" | sort -u | tr '\n' ' ')"
done
