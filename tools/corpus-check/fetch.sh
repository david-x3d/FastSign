#!/usr/bin/env bash
# Downloads the IPAs listed in manifest.tsv into build/corpus/ipa (gitignored), resumably, and checks every SHA-256. A
# mirror that now serves different bytes shows "SHA MISMATCH": results are only comparable with the listed hashes.
#   tools/corpus-check/fetch.sh [NAME...]        MANIFEST=FILE for another list
set -uo pipefail
. "$(dirname "$0")/lib.sh"
own=$ROOT/private/corpus/manifest.tsv
[ -f "$own" ] || own=$HARNESS/manifest.tsv
OUT=$ROOT/build/corpus/ipa
mkdir -p "$OUT"
grep -v '^#' "${MANIFEST:-$own}" | while IFS="$(printf '\t')" read -r name url bytes sha; do
  if [ $# -gt 0 ] && ! printf '%s\n' "$@" | grep -qx "$name"; then continue; fi
  f=$OUT/$name.ipa
  if [ ! -s "$f.done" ]; then
    timeout 1800 curl -sSL -A "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)" --retry 3 -C - -o "$f" "$url" && echo ok > "$f.done"
  fi
  got=$(sha256sum "$f" 2>/dev/null | cut -d' ' -f1)
  [ "$got" = "$sha" ] && echo "$name ok ($bytes bytes)" || echo "$name SHA MISMATCH (got ${got:-nothing})"
done
