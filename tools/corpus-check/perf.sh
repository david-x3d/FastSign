#!/usr/bin/env bash
# Before/after numbers per IPA and signer build: wall time of the whole sign command and of its sign step (best of
# RUNS), peak RSS, and peak disk (work folder plus output IPA, sampled by disk_peak.py). Builds live in
# .ios-cache/zsign-linux.
#   tools/corpus-check/perf.sh "fszsign-base fszsign" NAME...      (RUNS=2 by default; prints TSV)
set -uo pipefail
. "$(dirname "$0")/lib.sh"
RUNS=${RUNS:-2}
bins=($1); shift
W=$ROOT/build/corpus-check/perf; mkdir -p "$W"
faster() { python3 -c "import sys; sys.exit(0 if $1 < $2 else 1)"; }
printf "ipa\tsigner\tsign_s\tsign_step_s\tpeak_rss_mb\tpeak_disk_mb\tout_mb\n"
for n in "$@"; do
  ipa=$(corpus_ipa "$n")
  for b in "${bins[@]}"; do
    best=""; step=""; rss=0; disk=0; out=0
    sign() { # WRAPPER...
      rm -rf "$W/work" "$W/out.ipa"
      zsign_sign "$ZSIGN_DIR/$b" "$ipa" "$W/out.ipa" "$W/work" "$@" > "$W/log" 2>&1
    }
    # Timing runs go without the disk sampler: it walks the tree and would compete for CPU and IO.
    for r in $(seq 1 "$RUNS"); do
      t0=$(date +%s.%N); sign python3 -I "$HARNESS/rss_peak.py" "$W/rss"; rc=$?; t1=$(date +%s.%N)
      [ $rc -eq 0 ] || { best="rc=$rc"; break; }
      s=$(python3 -c "print(round($t1 - $t0, 3))")
      if [ -z "$best" ] || faster "$s" "$best"; then best=$s; fi
      # fszsign prints "unzip Xs  sign Ys  ..."; the sign step on its own is what hashing changes affect.
      st=$(grep -oE "  sign [0-9.]+s" "$W/log" | grep -oE "[0-9.]+" | tail -1)
      if [ -n "$st" ] && { [ -z "$step" ] || faster "$st" "$step"; }; then step=$st; fi
      r_kb=$(cat "$W/rss"); [ "$r_kb" -gt "$rss" ] && rss=$r_kb
      out=$(stat -c %s "$W/out.ipa")
    done
    # One more run for the storage peak, unless the signer refused (best is then rc=N).
    case $best in
      rc=*) ;;
      *) sign python3 -I "$HARNESS/disk_peak.py" "$W/disk" "$W/work" "$W/out.ipa" -- && disk=$(cat "$W/disk")
         best=$(printf "%.2f" "$best");;
    esac
    printf "%s\t%s\t%s\t%s\t%d\t%d\t%d\n" "$n" "$b" "$best" "${step:--}" $((rss / 1024)) $((disk >> 20)) $((out >> 20))
  done
done
rm -rf "$W"
