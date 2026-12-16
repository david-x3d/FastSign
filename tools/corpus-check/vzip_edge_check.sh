#!/usr/bin/env bash
# The reference virtual zip (vzip.py) on a hand-built tree: real symlinks (file, folder, framework Versions), a sparse
# 4.6 GB file so sizes and later local header offsets need zip64, and a non-ASCII NFD name. No signing; checks the
# zip's structure with three readers and extracts the small entries with bsdtar.
#   tools/corpus-check/vzip_edge_check.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
W=$ROOT/build/corpus-check/vzip-edge; rm -rf "$W"; mkdir -p "$W/t/Payload/T.app/Frameworks/V.framework/Versions/A" "$W/t/Payload/T.app/Resources"
A=$W/t/Payload/T.app
printf 'bin' > "$A/Frameworks/V.framework/Versions/A/V"
ln -s A "$A/Frameworks/V.framework/Versions/Current"
ln -s Versions/Current/V "$A/Frameworks/V.framework/V"
printf real > "$A/Resources/real.txt"; ln -s real.txt "$A/Resources/link.txt"
python3 -c "import unicodedata,sys; open(sys.argv[1]+'/'+unicodedata.normalize('NFD','café.txt'),'w').write('nfd')" "$A/Resources"
truncate -s 4600000000 "$A/Resources/big.bin"
printf 'after the big file' > "$A/Resources/zz_after.txt"; printf 'exe' > "$A/T"
timeout 1800 python3 -I "$HARNESS/vzip.py" write "$W/t" "$W/v.ipa" 2>&1 | sed 's/^/vzip: /'
echo "apparent size $(stat -c %s "$W/v.ipa"), on disk $(du -k "$W/v.ipa" | cut -f1) KB"
unzip -tqq "$W/v.ipa" && echo "unzip -t: ok" || echo "unzip -t: FAIL"
zipinfo "$W/v.ipa" | grep -E "^l|big.bin|zz_after" | sed 's/^/zipinfo: /'
python3 -I -c "
import zipfile,sys,stat
z=zipfile.ZipFile(sys.argv[1])
for i in z.infolist():
    if i.filename.endswith(('link.txt','/V','Current','zz_after.txt','big.bin')) or 'caf' in i.filename:
        m=i.external_attr>>16
        print('zipfile:', ascii(i.filename), 'link->'+z.read(i).decode() if stat.S_ISLNK(m) else '%d bytes' % i.file_size, 'utf8' if i.flag_bits & 0x800 else '', 'offset', i.header_offset)
print('zipfile: zz_after content', z.read('Payload/T.app/Resources/zz_after.txt'))
" "$W/v.ipa"
mkdir -p "$W/x" && bsdtar -xf "$W/v.ipa" -C "$W/x" --exclude '*big.bin' && ls -la "$W/x/Payload/T.app/Frameworks/V.framework" "$W/x/Payload/T.app/Resources" | sed 's/^/bsdtar: /'
rm -rf "$W"
