#!/usr/bin/env bash
# The synthetic cases FastSign handles in Swift around zsign (TweakFixer, BundleHygiene, Unicode names, refusals)
# through the app's real pipeline (engine_run.sh), then verify.py on what it produced. Every case runs with
# FastSign's bundled ElleKit (--ellekit), as the app does. Prints PASS or FAIL per case; exits 1 if any fails.
#   python3 -I tools/corpus-check/gen_synthetic.py build/synthetic
#   tools/corpus-check/engine_synth.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
OUT=$ROOT/build/corpus-check/engine-synth; mkdir -p "$OUT"
# case | what the pipeline log must say (grep -E) | verify.py must show none of these (grep -E), or REFUSED
CASES=(
  "tweak_jb_path|^OK .*|^log: Tweak fix: Tweak.dylib loads /Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate; pointed it at the bundled Frameworks/CydiaSubstrate.framework/CydiaSubstrate|jailbreak-only|unresolved"
  "tweak_missing_substrate|^OK .*|^log: Tweak fix: added ElleKit as Frameworks/CydiaSubstrate.framework/CydiaSubstrate for Tweak.dylib|jailbreak-only|unresolved"
  "tweak_missing_jblib|-|^FAILED: This app needs a jailbreak: Tweak needs librocketbootstrap, which only exists on jailbroken devices|REFUSED"
  "tweak_old_substrate|^OK .*|^log: Tweak fix: replaced the original Cydia Substrate at Frameworks/CydiaSubstrate.framework/CydiaSubstrate with ElleKit|jailbreak-only|unresolved"
  "tweak_arm64e_old|^OK .*|^log: Tweak fix: marked the arm64e slice of Tweak.dylib as current ABI|arm64e.old"
  "tweak_no_rpath|^OK .*|^log: Tweak fix: added the rpath @executable_path/Frameworks to Syn|unresolved"
  "empty_exec|^OK .*|^log: Removed Frameworks/Script.framework: .*\$|^FAIL"
  "nested_no_plist|^OK .*|^log: Removed PlugIns/Broken.appex: no Info.plist|^FAIL"
  "mixed_sig_dsym|^OK .*|^log: Removed Syn.app.dSYM: debug symbols|^FAIL"
  "unicode_app|^OK .*|^OK |^FAIL"
  "readonly_dirs|^OK .*|^OK |^FAIL"
  "zipslip_dotdot|-|^FAILED: This IPA isn't safe to open: It contains a file that would be written outside the app|REFUSED"
  "loose_object|^OK .*|^OK |^FAIL"
  "dup_same|^OK .*|^OK |^FAIL"
  "fw_no_code|^OK .*|^log: Removed Frameworks/Gone.framework: its executable Gone is missing|^FAIL"
  "old_profile|^OK .*|^log: PlugIns/Old.appex: replaced the provisioning profile|^FAIL"
  "old_signature|^OK .*|^log: Removed Resources/Code.bundle/CodeResources: left over from an old signature|^FAIL"
  "short_signature|^OK .*|^OK |^FAIL"
  "watch_broken|^OK .*|^OK |^FAIL"
  "plist_link|^OK .*|^OK |^FAIL"
  "encrypted_half|^OK .*|^log: Verified .*|encrypted extension|^FAIL"
  "encrypted_app|^OK .*|^log: Encrypted code in the app itself: Frameworks/Kit.framework/Kit, Syn|^FAIL"
  "encrypted_appex|^OK .*|^log: Removed the share extension: it's still encrypted from the App Store|^FAIL"
  "duplicates|-|^FAILED: Couldn't open the app: The IPA contains the same file twice|REFUSED"
)
bad=0
for row in "${CASES[@]}"; do
  IFS='|' read -r n first want avoid1 avoid2 <<< "$row"
  KEEP_WORK=1 IPA_DIR=build/synthetic ENGINE_ARGS="--tamper --ellekit $R/FastSign/Sources/FastSign/ElleKit/CydiaSubstrate" \
    "$HARNESS/engine_run.sh" "$n" > /dev/null 2>&1
  log=$ROOT/build/corpus-check/engine/$n.log
  ok=1; why=""
  grep -qE "$want" "$log" || { ok=0; why="pipeline log lacks: $want"; }
  if [ "$avoid1" = REFUSED ]; then
    grep -q "^rc=1" "$log" || { ok=0; why="not refused"; }
  else
    grep -qE "$first" "$log" || { ok=0; why="pipeline failed: $(grep -m1 -E '^FAILED' "$log")"; }
    ipa=$ROOT/build/corpus-check/work/$n.engine/out/app.ipa   # the signed output, never an IPA inside the app
    [ -s "$ipa" ] || ipa=""
    if [ -n "$ipa" ]; then
      timeout 600 python3 -I "$HARNESS/verify.py" "$ipa" > "$OUT/$n.verify.txt" 2>&1
      for a in "$avoid1" ${avoid2:+"$avoid2"}; do
        [ "$a" = "^OK " ] && continue
        if grep -E "^(FAIL|WARN)" "$OUT/$n.verify.txt" | grep -qE "$a"; then ok=0; why="verify.py: $(grep -E "^(FAIL|WARN)" "$OUT/$n.verify.txt" | grep -m1 -E "$a")"; fi
      done
      grep -q "SUMMARY fail=0" "$OUT/$n.verify.txt" || { ok=0; why="verify.py: $(grep -m1 '^FAIL' "$OUT/$n.verify.txt")"; }
      if [ "$n" = unicode_app ]; then   # names and multi-line strings come out exactly as they went in
        python3 -I - "$ipa" <<'PY' || { ok=0; why="unicode names or plist strings changed"; }
import plistlib, sys, zipfile
app = "Payload/My App & 中文 العربية 😀.app/"
z = zipfile.ZipFile(sys.argv[1]); names = set(z.namelist())
need = [app + "My App & 中文", app + "Frameworks/Space Kit.framework/Space Kit", app + "Resources/Ünïcödé & spaces 😀.txt"]
p = plistlib.loads(z.read(app + "Info.plist"))
sys.exit(0 if all(x in names for x in need) and p["CFBundleDisplayName"] == "Tom & Jerry <中文> 😀"
         and p["NSCameraUsageDescription"] == "Line one\nLine two & \"three\"\n\tTabbed" else 1)
PY
      fi
    else ok=0; why="no signed IPA"; fi
  fi
  rm -rf "$ROOT/build/corpus-check/work/$n.engine"
  if [ $ok = 1 ]; then echo "PASS $n"; else echo "FAIL $n: $why"; bad=$((bad + 1)); fi
done
echo "engine synth: $(( ${#CASES[@]} - bad ))/${#CASES[@]} PASS"
[ $bad = 0 ]
