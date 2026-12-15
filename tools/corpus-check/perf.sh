#!/usr/bin/env bash
# Before/after numbers per IPA and signer binary: wall time of the whole sign command and of its sign step (best of
# RUNS), peak RSS, and peak disk (work folder + output IPA, sampled by diskpeak.py). Binaries live in .ios-cache/zsign-linux.
#   tools/corpus-check/perf.sh "fszsign-base fszsign" NAME...      (RUNS=2 by default; prints TSV)
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CERT=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
RUNS=${RUNS:-2}
bins=($1); shift
W=$ROOT/build/corpus-check/perf; mkdir -p "$W"
PW=$(cat "$CERT/password.txt")
printf "ipa\tsigner\tsign_s\tsign_step_s\tpeak_rss_mb\tpeak_disk_mb\tout_mb\n"
for n in "$@"; do
  ipa=$ROOT/build/corpus/ipa/$n.ipa; [ -f "$ipa" ] || ipa=$ROOT/build/synthetic/$n.ipa
  for b in "${bins[@]}"; do
    best=""; step=""; rss=0; disk=0; out=0
    sign() { # extra wrapper args before the signer
      rm -rf "$W/work" "$W/out.ipa"
      ( ulimit -v 12000000; timeout 1800 "$@" "$ROOT/.ios-cache/zsign-linux/$b" sign "$ipa" "$W/out.ipa" "$W/work" \
          "$CERT/cert.p12" "$PW" "$CERT/cert.mobileprovision" --strict ) > "$W/log" 2>&1
    }
    # Timing runs without the disk sampler (it walks the tree and would compete for CPU and IO).
    for r in $(seq 1 "$RUNS"); do
      t0=$(date +%s.%N); sign python3 -I "$ROOT/tools/corpus-check/peak.py" "$W/rss"; rc=$?; t1=$(date +%s.%N)
      [ $rc -eq 0 ] || { best="rc=$rc"; break; }
      s=$(python3 -c "print(round($t1 - $t0, 3))")
      if [ -z "$best" ] || python3 -c "import sys; sys.exit(0 if $s < $best else 1)"; then best=$s; fi
      # fszsign prints "unzip Xs  sign Ys  ..."; keep the best sign step on its own (what B23 changes).
      st=$(grep -oE "  sign [0-9.]+s" "$W/log" | grep -oE "[0-9.]+" | tail -1)
      if [ -n "$st" ] && { [ -z "$step" ] || python3 -c "import sys; sys.exit(0 if $st < $step else 1)"; }; then step=$st; fi
      r_kb=$(cat "$W/rss"); [ "$r_kb" -gt "$rss" ] && rss=$r_kb
      out=$(stat -c %s "$W/out.ipa")
    done
    # One run for the storage peak.
    case $best in rc=*) ;; *) sign python3 -I "$ROOT/tools/corpus-check/diskpeak.py" "$W/disk" "$W/work" "$W/out.ipa" -- && disk=$(cat "$W/disk");; esac
    case $best in rc=*) ;; *) best=$(printf "%.2f" "$best");; esac  # a refusal prints rc=N
    printf "%s\t%s\t%s\t%s\t%d\t%d\t%d\n" "$n" "$b" "$best" "${step:--}" $((rss / 1024)) $((disk >> 20)) $((out >> 20))
  done
done
rm -rf "$W"
