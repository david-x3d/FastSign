#!/usr/bin/env bash
# Builds the device proof set (SIGNING-SAFETY-AUDIT.md, "Device proof set") into build/device-proof. Each IPA is
# already signed with the test certificate and must be installed UNCHANGED (no re-sign), ideally through FastSign's
# own LocalServer over itms-services, so installd sees the exact bytes and Range pattern of the real path.
# Needs: the corpus (fetch.sh feather sidestore), .ios-cache/zsign-linux/fszsign. Never touches a device.
#   tools/corpus-check/device_proof.sh [--big]      --big adds DP4 (a 4.3 GB zip64 IPA; needs about 9 GB free)
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CC=$ROOT/tools/corpus-check
CERT=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
SIGNER=$ROOT/.ios-cache/zsign-linux/fszsign
OUT=$ROOT/build/device-proof
W=$OUT/work
rm -rf "$OUT"; mkdir -p "$W"
PW=$(cat "$CERT/password.txt")

sign() { # IN OUT FOLDER
  ( ulimit -v 12000000; timeout 1800 "$SIGNER" sign "$1" "$2" "$3" "$CERT/cert.p12" "$PW" "$CERT/cert.mobileprovision" --strict ) > "$2.log" 2>&1 \
    || { echo "sign failed for $1: $(tail -1 "$2.log")"; return 1; }
  python3 -I "$CC/verify.py" "$2" -q | tail -1 | sed "s#^#  verify $(basename "$2"): #"
}

# mutate.py-style edits, inline: add odd names and a symlink, drop nested version keys (DP3b), pad.
mutate() { # MODE IN OUT
  python3 -I - "$@" <<'PY'
import plistlib, stat, sys, zipfile
mode, src, dst = sys.argv[1:4]
zi = zipfile.ZipFile(src)
zo = zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED, allowZip64=True)
app = next(n.split("/")[1] for n in zi.namelist() if n.startswith("Payload/") and n.split("/")[1].endswith(".app"))
P = "Payload/%s/" % app
for i in zi.infolist():
    data = zi.read(i)
    if mode == "noversions" and i.filename.endswith(".appex/Info.plist"):
        d = plistlib.loads(data)
        for k in ("CFBundleVersion", "CFBundleShortVersionString"):
            d.pop(k, None)
        data = plistlib.dumps(d, fmt=plistlib.FMT_BINARY)
    zo.writestr(i, data)
def add(name, data, mode=0o644, link=False):
    zi_ = zipfile.ZipInfo(P + name, (2026, 12, 15, 12, 0, 0))
    zi_.create_system = 3
    zi_.external_attr = ((stat.S_IFLNK | 0o755) if link else (stat.S_IFREG | mode)) << 16
    zo.writestr(zi_, data)
if mode == "names":
    add("ProofNames/Résumé ü.txt", b"nfc\n")
    add("ProofNames/Résumé ü nfd.txt", b"nfd\n")
    add("ProofNames/emoji \U0001F355.txt", b"emoji\n")
    add("ProofNames/中文 عربي.txt", b"cjk arabic\n")
    add("ProofNames/link.txt", "emoji \U0001F355.txt".encode(), link=True)
if mode == "links":
    add("ProofLinks/real/a.txt", b"through a link\n")
    add("ProofLinks/dir", b"real", link=True)
    add("ProofLinks/file.txt", b"real/a.txt", link=True)
if mode == "pad":
    class Zero:
        def __init__(s, n): s.n = n
        def read(s, k=-1):
            k = s.n if k < 0 else min(k, s.n); s.n -= k; return bytes(k)
    zi_ = zipfile.ZipInfo(P + "ProofPad/pad-4300M.bin", (2026, 12, 15, 12, 0, 0))
    zi_.create_system = 3; zi_.external_attr = (stat.S_IFREG | 0o644) << 16; zi_.compress_type = zipfile.ZIP_DEFLATED
    with zo.open(zi_, "w", force_zip64=True) as f:
        src_ = Zero(4300 << 20)
        while True:
            b = src_.read(1 << 22)
            if not b: break
            f.write(b)
zo.close()
PY
}

C=$ROOT/build/corpus/ipa
[ -f "$C/feather.ipa" ] && [ -f "$C/sidestore.ipa" ] || { echo "run tools/corpus-check/fetch.sh feather sidestore first"; exit 1; }

echo "DP1 feather: ZS.zip (control) and the B20 virtual zip of the same signed folder"
sign "$C/feather.ipa" "$OUT/DP1a-feather-zszip.ipa" "$W/dp1" && python3 -I "$CC/vzip.py" write "$W/dp1" "$OUT/DP1b-feather-vzip.ipa" 2>>"$W/vzip.log" \
  && python3 -I "$CC/cmp_trees.py" "$OUT/DP1a-feather-zszip.ipa" "$OUT/DP1b-feather-vzip.ipa" | tail -1 | sed 's/^/  DP1a vs DP1b: /'

echo "DP2 feather + non-ASCII names (NFC, NFD, emoji, CJK, Arabic) + a symlink: as zsign does it today, then vzip"
# The verifier fails DP2a on purpose: without the UTF-8 flag a spec reader decodes the names as CP437 (the finding).
# Since B33 (d02ebf7) fszsign sets the flag, so DP2a is signed with the pre-fix build when it exists (fszsign-base).
mutate names "$C/feather.ipa" "$W/dp2-in.ipa"
if [ -x "$SIGNER-base" ]; then SIGNER=$SIGNER-base sign "$W/dp2-in.ipa" "$OUT/DP2a-names-zszip.ipa" "$W/dp2"
else echo "  DP2a skipped: no $SIGNER-base (a build from before B33)"; sign "$W/dp2-in.ipa" "$W/dp2-unused.ipa" "$W/dp2"; fi
python3 -I "$CC/vzip.py" write "$W/dp2" "$OUT/DP2b-names-vzip.ipa" 2>>"$W/vzip.log" \
  && python3 -I "$CC/verify.py" "$OUT/DP2b-names-vzip.ipa" -q | tail -1 | sed 's/^/  verify DP2b-names-vzip.ipa: /'

echo "DP3 sidestore with its widget appex kept (zsign does not strip it; the app pipeline would)"
sign "$C/sidestore.ipa" "$OUT/DP3a-appex-kept.ipa" "$W/dp3a"
mutate noversions "$C/sidestore.ipa" "$W/dp3b-in.ipa" && sign "$W/dp3b-in.ipa" "$OUT/DP3b-appex-no-versions.ipa" "$W/dp3b"

if [ "${1:-}" = "--big" ]; then
  echo "DP4 feather + 4.3 GB pad: zip64 sizes and offsets through installd (vzip, sparse on disk here)"
  mutate pad "$C/feather.ipa" "$W/dp4-in.ipa" && sign "$W/dp4-in.ipa" "$W/dp4-zs.ipa" "$W/dp4" \
    && python3 -I "$CC/vzip.py" write "$W/dp4" "$OUT/DP4-zip64-vzip.ipa" 2>/dev/null; rm -f "$W/dp4-in.ipa" "$W/dp4-zs.ipa"
fi
# Proofs through the app's own Swift pipeline (tools/engine-linux: the real planner, InfoPlistEditor and ZS.zip). Under
# the test profile (explicit App ID) each keeps its own bundle ID and gets the profile's application-identifier.
engine() { # NAME OUT ARGS...: signs $W/NAME.ipa through enginecheck and keeps out/app.ipa as OUT
  local n=$1 o=$2; shift 2
  IPA_DIR=${W#$ROOT/} KEEP_WORK=1 ENGINE_ARGS="$*" timeout 1800 "$CC/engine_run.sh" "$n" >/dev/null 2>&1
  local app=$ROOT/build/corpus-check/work/$n.engine/out/app.ipa
  if [ -f "$app" ]; then mv "$app" "$OUT/$o"; echo "  $o: $(grep -m1 '^OK' "$ROOT/build/corpus-check/engine/$n.log" | cut -c1-90)"
  else echo "  $o not built: $(grep -m1 -E '^FAIL' "$ROOT/build/corpus-check/engine/$n.log")"; fi
  rm -rf "$ROOT/build/corpus-check/work/$n.engine"
}
if [ -x "$ROOT/.ios-cache/engine-linux/release/enginecheck" ]; then
  echo "DP8 discord with its encrypted extensions removed (B26 .removeEncryptedExtensions), own bundle ID so it can't replace a real Discord"
  if [ -f "$C/discord-enmity.ipa" ]; then cp "$C/discord-enmity.ipa" "$W/dp8.ipa"; engine dp8 DP8-discord-encrypted-removed.ipa --remove-encrypted --id dev.fastsign.dp8.discord
  else echo "  skipped: fetch.sh discord-enmity first"; fi
  echo "DP9 feather + a folder link and a file link, through the engine"
  mutate links "$C/feather.ipa" "$W/dp9.ipa" && engine dp9 DP9-feather-symlinks.ipa --tamper
  echo "DP10 feather with display name 'Fé🍕' (non-BMP: zsign's writer made it CESU-8), Info.plist kept binary"
  cp "$C/feather.ipa" "$W/dp10.ipa" && engine dp10 DP10-feather-renamed.ipa --tamper --name Fé🍕   # one word: engine_run.sh splits ENGINE_ARGS
  echo "DP11 DP2's names through the engine's ZS.zip, UTF-8 flag set"
  cp "$W/dp2-in.ipa" "$W/dp11.ipa" && engine dp11 DP11-names-utf8.ipa --tamper
  mkdir -p "$OUT/src" && cp "$C/feather.ipa" "$OUT/src/feather.ipa"   # DP12: imported into FastSign itself
else
  echo "DP8 to DP11 skipped: build tools/engine-linux first"
fi
unset PW
rm -rf "$W" "$OUT/.verify-tmp"; rm -f "$OUT"/*.log
( cd "$OUT" && sha256sum *.ipa src/*.ipa > SHA256SUMS 2>/dev/null; ls -la . src )
