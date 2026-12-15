#!/usr/bin/env bash
# Rebuilds the real-IPA corpus from manifest.tsv into build/corpus/ipa (gitignored), resumable, and checks every
# SHA-256. Total about 3.7 GB; keep it at or under 8 GB, on disk (never /tmp). A mirror that now serves different
# bytes shows "SHA MISMATCH": the findings in SIGNING-SAFETY-AUDIT.md were made with the listed hashes.
#   tools/corpus-check/fetch.sh [NAME...]
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
OUT=$ROOT/build/corpus/ipa
mkdir -p "$OUT"
grep -v '^#' "$ROOT/tools/corpus-check/manifest.tsv" | while IFS="$(printf '\t')" read -r name url bytes sha; do
  if [ $# -gt 0 ] && ! printf '%s\n' "$@" | grep -qx "$name"; then continue; fi
  f=$OUT/$name.ipa
  if [ ! -s "$f.done" ]; then
    timeout 1800 curl -sSL -A "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)" --retry 3 -C - -o "$f" "$url" && echo ok > "$f.done"
  fi
  got=$(sha256sum "$f" 2>/dev/null | cut -d' ' -f1)
  [ "$got" = "$sha" ] && echo "$name ok ($bytes bytes)" || echo "$name SHA MISMATCH (got ${got:-nothing})"
done
