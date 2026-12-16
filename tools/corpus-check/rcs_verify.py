"""rcs_verify.py RCODESIGN SIGNED.ipa SCRATCH: a second opinion from rcodesign, which verifies Mach-O signatures (not
bundles) on Linux. Extracts every Mach-O (by magic) from the signed IPA and runs `rcodesign verify` on each.
Prints "ok N" or "fail K/N first=<path>". Run with python3 -I."""
import os
import shutil
import subprocess
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import macho  # noqa: E402

rcs, ipa, scratch = sys.argv[1:4]
os.makedirs(scratch, exist_ok=True)
z = zipfile.ZipFile(ipa)
n = bad = 0
first = None
try:
    for i in z.infolist():
        if i.is_dir() or i.file_size < 4096:
            continue
        with z.open(i) as f:
            head = f.read(4)
        if not macho.magic_kind(head):
            continue
        p = os.path.join(scratch, "m")
        with z.open(i) as src, open(p, "wb") as dst:
            shutil.copyfileobj(src, dst, 1 << 20)
        try:
            macho.parse_file(p)
        except macho.MachOError:
            continue
        n += 1
        r = subprocess.run([rcs, "verify", p], capture_output=True, text=True, timeout=600)
        if r.returncode != 0:
            bad += 1
            if first is None:
                first = i.filename
                sys.stderr.write("rcodesign: %s\n%s\n" % (i.filename, (r.stdout + r.stderr)[-800:]))
finally:
    shutil.rmtree(scratch, ignore_errors=True)
print("ok %d" % n if not bad else "fail %d/%d first=%s" % (bad, n, first))
