"""Extract one regular file from a Debian package without unpacking anything else.

    python3 -I scripts/deb_extract.py PACKAGE.deb ./path/in/data.tar OUTPUT

The package is untrusted: it is read as bytes, only the named member is written, and only to OUTPUT.
"""
import io
import sys
import tarfile


def members(blob):
    if blob[:8] != b"!<arch>\n":
        sys.exit("not an ar archive")
    p = 8
    while p + 60 <= len(blob):
        name = blob[p:p + 16].decode("ascii", "replace").strip().rstrip("/")
        size = int(blob[p + 48:p + 58].decode("ascii").strip())
        p += 60
        if size < 0 or p + size > len(blob):
            sys.exit("truncated ar member")
        yield name, blob[p:p + size]
        p += size + (size & 1)


def main():
    deb, member, out = sys.argv[1:4]
    with open(deb, "rb") as f:
        blob = f.read()
    for name, body in members(blob):
        if not name.startswith("data.tar"):
            continue
        with tarfile.open(fileobj=io.BytesIO(body)) as t:
            m = t.getmember(member)
            if not m.isfile():
                sys.exit(f"{member} is not a regular file")
            data = t.extractfile(m).read()
        with open(out, "wb") as f:
            f.write(data)
        return
    sys.exit("no data.tar in the package")


if __name__ == "__main__":
    main()
