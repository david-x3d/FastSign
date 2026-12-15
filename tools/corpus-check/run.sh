#!/usr/bin/env bash
# Corpus regression harness: signs every IPA in the corpus with the chosen signer and runs every oracle on it.
#
#   tools/corpus-check/run.sh [--signer fszsign|fszsign-b23] [--only NAME] [--keep] [--rcodesign]
#
# Inputs:   build/corpus/ipa/*.ipa       (rebuild with tools/corpus-check/fetch.sh from manifest.tsv)
#           FASTSIGN_TEST_CERT dir        (cert.p12, password.txt, cert.mobileprovision; default
#                                         ~/.local/share/fastsign-signer/test-cert). Never printed.
# Outputs:  build/corpus-check/<signer>/<name>.{log,verify.json,survey.json} and summary.tsv
# Each IPA is signed, verified, and its output deleted before the next one, so peak disk is about
# 2x the largest unpacked app. Runtime and memory are capped per step.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CERT=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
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
BIN=$ROOT/.ios-cache/zsign-linux/$SIGNER
[ -x "$BIN" ] || { echo "build $BIN first (make -C tools/zsign-linux)" >&2; exit 2; }
RCODESIGN=$(ls "$ROOT"/.ios-cache/rcodesign/*/rcodesign 2>/dev/null | head -1 || true)
OUT=$ROOT/build/corpus-check/$SIGNER; mkdir -p "$OUT"
WORK=$ROOT/build/corpus-check/work; mkdir -p "$WORK"
SUM=$OUT/summary.tsv
[ -f "$SUM" ] || printf 'ipa\tsign_rc\tsign_s\tverify_fail\tverify_warn\trcodesign\tpeak_rss_kb\tout_bytes\n' > "$SUM"
PW=$(cat "$CERT/password.txt")
for ipa in "$ROOT"/build/corpus/ipa/*.ipa; do
  name=$(basename "$ipa" .ipa)
  [ -n "$ONLY" ] && [ "$name" != "$ONLY" ] && continue
  echo "== $name"
  rm -rf "$WORK/$name.work" "$WORK/$name.signed.ipa"
  t0=$(date +%s.%N)
  set +e
  ( ulimit -v 12000000; exec python3 -I "$ROOT/tools/corpus-check/peak.py" "$OUT/$name.rss" timeout 1800 "$BIN" sign "$ipa" "$WORK/$name.signed.ipa" "$WORK/$name.work" \
      "$CERT/cert.p12" "$PW" "$CERT/cert.mobileprovision" --strict ) > "$OUT/$name.log" 2>&1
  rc=$?
  set -e
  t1=$(date +%s.%N)
  secs=$(python3 -c "print(round($t1-$t0,1))")
  rss=$(tail -1 "$OUT/$name.rss" 2>/dev/null || echo -)
  vf=-; vw=-; rcs=-; sz=-
  if [ $rc -eq 0 ]; then
    sz=$(stat -c %s "$WORK/$name.signed.ipa")
    rm -rf "$WORK/$name.work"
    set +e
    timeout 3600 python3 -I "$ROOT/tools/corpus-check/verify.py" "$WORK/$name.signed.ipa" --json "$OUT/$name.verify.json" > "$OUT/$name.verify.txt" 2>&1
    set -e
    read -r vf vw < <(python3 -c "import json,sys;c=json.load(open(sys.argv[1]))['counts'];print(c.get('FAIL',0),c.get('WARN',0))" "$OUT/$name.verify.json" 2>/dev/null || echo "ERR ERR")
    if [ $RCS -eq 1 ] && [ -n "$RCODESIGN" ]; then
      # rcodesign verifies Mach-O signatures (not bundles) on Linux: run it on every Mach-O in the output.
      rcs=$(timeout 1800 python3 -I "$ROOT/tools/corpus-check/rcs_verify.py" "$RCODESIGN" "$WORK/$name.signed.ipa" "$WORK/$name.rcs" 2>>"$OUT/$name.log" || echo ERR)
      rm -rf "$WORK/$name.rcs"
    fi
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$rc" "$secs" "$vf" "$vw" "$rcs" "$rss" "$sz" >> "$SUM"
  [ $KEEP -eq 1 ] || rm -rf "$WORK/$name.work" "$WORK/$name.signed.ipa"
done
unset PW
column -t -s$'\t' "$SUM"
