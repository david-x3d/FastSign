#!/usr/bin/env bash
# Signs every corpus IPA with fszsign and checks each output with verify.py (and optionally rcodesign).
#
#   tools/corpus-check/run.sh [--signer fszsign|OTHER] [--only NAME] [--keep] [--rcodesign]
#
# Input:  build/corpus/ipa/*.ipa (fetch.sh). --signer picks another build in .ios-cache/zsign-linux.
# Output: build/corpus-check/<signer>/<name>.{log,rss,verify.txt,verify.json} and summary.tsv
# Each output is deleted before the next IPA, so peak disk is about twice the largest unpacked app.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
SIGNER=fszsign; ONLY=""; KEEP=0; RCS=0
while [ $# -gt 0 ]; do
  case $1 in
    --signer) SIGNER=$2; shift;;
    --only) ONLY=$2; shift;;
    --keep) KEEP=1;;
    --rcodesign) RCS=1;;
    *) echo "unknown arg $1" >&2; exit 2;;
  esac; shift
done
BIN=$ZSIGN_DIR/$SIGNER
[ -x "$BIN" ] || { echo "build $BIN first (make -C tools/zsign-linux)" >&2; exit 2; }
RCODESIGN=$(ls "$ROOT"/.ios-cache/rcodesign/*/rcodesign 2>/dev/null | head -1 || true)
OUT=$ROOT/build/corpus-check/$SIGNER; mkdir -p "$OUT"
WORK=$ROOT/build/corpus-check/work; mkdir -p "$WORK"
SUM=$OUT/summary.tsv
[ -f "$SUM" ] || printf 'ipa\tsign_rc\tsign_s\tverify_fail\tverify_warn\trcodesign\tpeak_rss_kb\tout_bytes\n' > "$SUM"
for ipa in "$ROOT"/build/corpus/ipa/*.ipa; do
  name=$(basename "$ipa" .ipa)
  [ -n "$ONLY" ] && [ "$name" != "$ONLY" ] && continue
  echo "== $name"
  signed=$WORK/$name.signed.ipa
  rm -rf "$WORK/$name.work" "$signed"
  t0=$(date +%s.%N)
  set +e
  zsign_sign "$BIN" "$ipa" "$signed" "$WORK/$name.work" python3 -I "$HARNESS/rss_peak.py" "$OUT/$name.rss" > "$OUT/$name.log" 2>&1
  rc=$?
  set -e
  t1=$(date +%s.%N)
  secs=$(python3 -c "print(round($t1-$t0,1))")
  rss=$(tail -1 "$OUT/$name.rss" 2>/dev/null || echo -)
  vf=-; vw=-; rcs=-; sz=-
  if [ $rc -eq 0 ]; then
    sz=$(stat -c %s "$signed")
    rm -rf "$WORK/$name.work"
    set +e
    timeout 3600 python3 -I "$HARNESS/verify.py" "$signed" --json "$OUT/$name.verify.json" > "$OUT/$name.verify.txt" 2>&1
    set -e
    read -r vf vw < <(python3 -c "import json,sys;c=json.load(open(sys.argv[1]))['counts'];print(c.get('FAIL',0),c.get('WARN',0))" "$OUT/$name.verify.json" 2>/dev/null || echo "ERR ERR")
    if [ $RCS -eq 1 ] && [ -n "$RCODESIGN" ]; then
      rcs=$(timeout 1800 python3 -I "$HARNESS/rcs_verify.py" "$RCODESIGN" "$signed" "$WORK/$name.rcs" 2>>"$OUT/$name.log" || echo ERR)
      rm -rf "$WORK/$name.rcs"
    fi
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$rc" "$secs" "$vf" "$vw" "$rcs" "$rss" "$sz" >> "$SUM"
  [ $KEEP -eq 1 ] || rm -rf "$WORK/$name.work" "$signed"
done
column -t -s$'\t' "$SUM"
