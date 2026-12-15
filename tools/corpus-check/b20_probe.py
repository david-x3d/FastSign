"""b20_probe.py PROBE.tsv SIGNED_FOLDER: which files would carry a stale CRC32 if B20 took CRCs from zsign's
CodeResources hashing passes? PROBE.tsv comes from the B23 build with ZS_PROBE set (pass folder, key, sha256).
For every file in the final signed folder: was it hashed by any pass, and does the LAST pass's hash match the
final bytes? Run with python3 -I."""
import base64
import hashlib
import os
import sys

probe, folder = sys.argv[1], sys.argv[2]
last = {}
for line in open(probe, encoding="utf-8", errors="surrogateescape"):
    pass_dir, key, h = line.rstrip("\n").split("\t")
    last[os.path.normpath(os.path.join(pass_dir, key))] = h
never, stale, ok = [], [], 0
for root, dirs, files in os.walk(folder):
    for n in files:
        p = os.path.normpath(os.path.join(root, n))
        h = base64.b64encode(hashlib.sha256(open(p, "rb").read()).digest()).decode()
        if p not in last:
            never.append(os.path.relpath(p, folder))
        elif last[p] != h:
            stale.append(os.path.relpath(p, folder))
        else:
            ok += 1
print("hashed and still current: %d" % ok)
print("changed after their last hashing pass: %d %s" % (len(stale), stale[:8]))
print("never hashed by any pass: %d %s" % (len(never), never[:8]))
