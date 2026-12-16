"""cmp_trees.py A B: compares two signed trees (folders or IPAs).

Same file set, same modes, same bytes. In Mach-Os the CMS blob (signing time, random nonce) is masked, so two runs
of a deterministic signer compare equal; everything else (CodeDirectories, entitlements, requirements, page bytes)
must match exactly. Prints differences and exits 1 if any. Run with python3 -I.
"""
import hashlib
import os
import stat
import struct
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import macho  # noqa: E402

CS_SLOT_CMS = 0x10000


def masked(data):
    """Bytes with every slice's CMS blob zeroed."""
    try:
        slices = [macho.Slice(data, o, s) for o, s in macho.slices(data)]
    except macho.MachOError:
        return data
    out = bytearray(data)
    for sl in slices:
        if not sl.cs:
            continue
        dataoff, datasize = sl.cs
        base = sl.off + dataoff
        blob = data[base:base + datasize]
        if len(blob) < 12:
            continue
        count = struct.unpack(">I", blob[8:12])[0]
        for i in range(count):
            slot, offset = struct.unpack(">II", blob[12 + i * 8:20 + i * 8])
            if slot == CS_SLOT_CMS:
                length = struct.unpack(">I", blob[offset + 4:offset + 8])[0]
                out[base + offset + 8:base + offset + length] = b"\0" * (length - 8)
    return bytes(out)


def load(path):
    """{relpath: (kind, mode, digest or link target)}"""
    res = {}
    if os.path.isdir(path):
        for root, dirs, files in os.walk(path):
            for n in files + [d for d in dirs if os.path.islink(os.path.join(root, d))]:
                p = os.path.join(root, n)
                rel = os.path.relpath(p, path)
                st = os.lstat(p)
                if stat.S_ISLNK(st.st_mode):
                    res[rel] = ("link", 0, os.readlink(p))
                    continue
                with open(p, "rb") as f:
                    data = f.read()
                if macho.magic_kind(data[:4]):
                    data = masked(data)
                res[rel] = ("file", st.st_mode & 0o777, hashlib.sha256(data).hexdigest())
    else:
        z = zipfile.ZipFile(path)
        for i in z.infolist():
            if i.is_dir():
                continue
            data = z.read(i)
            mode = (i.external_attr >> 16) if i.create_system == 3 else 0
            if stat.S_ISLNK(mode):
                res[i.filename] = ("link", 0, data.decode())
                continue
            if macho.magic_kind(data[:4]):
                data = masked(data)
            res[i.filename] = ("file", mode & 0o777, hashlib.sha256(data).hexdigest())
    return res


def main():
    a, b = load(sys.argv[1]), load(sys.argv[2])
    diffs = []
    for k in sorted(set(a) | set(b)):
        if k not in a:
            diffs.append("only in B: " + k)
        elif k not in b:
            diffs.append("only in A: " + k)
        elif a[k] != b[k]:
            what = "mode %o != %o" % (a[k][1], b[k][1]) if a[k][2] == b[k][2] else "content"
            diffs.append("differs (%s): %s" % (what, k))
    for d in diffs[:40]:
        print(d)
    print("SAME %d files" % len(a) if not diffs else "DIFF %d of %d files" % (len(diffs), len(set(a) | set(b))))
    sys.exit(1 if diffs else 0)


if __name__ == "__main__":
    main()
