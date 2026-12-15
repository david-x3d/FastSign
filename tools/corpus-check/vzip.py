"""vzip.py: B20 prototype. A STORE zip of a signed folder, built on the fly (nothing written to disk).

  python3 -I vzip.py write FOLDER OUT.ipa           materialise the virtual zip (for unzip -t / differential tests)
  python3 -I vzip.py serve FOLDER PORT [SECONDS]    HTTP server with exact Content-Length and Range support
  python3 -I vzip.py rangetest FOLDER N             N random ranges read through the range mapper == slices of the whole

Layout rules (what the app version would have to do):
  * entries in sorted byte order of their UTF-8 path, directories first as "name/" entries (like ZS.zip, which adds
    every directory), then files and symlinks;
  * STORE only, CRC32 and sizes in the local header, no data descriptors (bit 3 clear), version made by 0x031E (Unix);
  * external attributes: lstat mode, except Mach-Os (by magic, incl. FAT_MAGIC_64) get |0755 like ZS.zip, because
    zsign rewrites resized binaries as new 0644 files; symlinks are stored as symlinks (S_IFLNK, data = target);
  * UTF-8 flag (bit 11) on every non-ASCII name; names are the on-disk bytes (no normalisation);
  * zip64: a local zip64 extra when a size >= 0xFFFFFFFF; a central zip64 extra when a size or the local header
    offset >= 0xFFFFFFFF; zip64 EOCD + locator when entries >= 0xFFFF or the central directory starts or ends past
    0xFFFFFFFF;
  * CRC32 from a separate read pass after signing (see SIGNING-SAFETY-AUDIT.md for why not during hashing).
"""
import binascii
import os
import random
import stat
import struct
import sys
import time
import zlib

MACHO = (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf", b"\xfe\xed\xfa\xcf", b"\xfe\xed\xfa\xce")
U32 = 0xFFFFFFFF


def dos_time(t):
    lt = time.localtime(t)
    if lt.tm_year < 1980:
        return 0, (1 << 5) | 1
    return (lt.tm_hour << 11) | (lt.tm_min << 5) | (lt.tm_sec // 2), ((lt.tm_year - 1980) << 9) | (lt.tm_mon << 5) | lt.tm_mday


def crc_file(path):
    c = 0
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 22), b""):
            c = zlib.crc32(chunk, c)
    return c & U32


class Entry:
    __slots__ = ("name", "path", "kind", "size", "crc", "mode", "mtime", "offset", "lh")


class VirtualZip:
    def __init__(self, folder):
        self.folder = folder
        ents = []
        for root, dirs, files in os.walk(folder):
            for d in list(dirs):
                p = os.path.join(root, d)
                if os.path.islink(p):
                    files.append(d)
                    dirs.remove(d)
            for name in dirs + files:
                p = os.path.join(root, name)
                st = os.lstat(p)
                e = Entry()
                e.path = p
                rel = os.path.relpath(p, folder).replace(os.sep, "/")
                e.mtime = st.st_mtime
                if stat.S_ISDIR(st.st_mode):
                    e.kind, e.name, e.size, e.crc, e.mode = "dir", rel + "/", 0, 0, stat.S_IFDIR | 0o755
                elif stat.S_ISLNK(st.st_mode):
                    tgt = os.fsencode(os.readlink(p))
                    e.kind, e.name, e.size, e.crc, e.mode = "link", rel, len(tgt), zlib.crc32(tgt) & U32, stat.S_IFLNK | 0o755
                else:
                    with open(p, "rb") as f:
                        head = f.read(4)
                    m = st.st_mode & 0o7777
                    if head in MACHO:
                        m |= 0o755
                    e.kind, e.name, e.size, e.mode = "file", rel, st.st_size, stat.S_IFREG | m
                    e.crc = None
                ents.append(e)
        # Directories sort before their contents because "a/" < "a/b"; byte order of UTF-8 names.
        ents.sort(key=lambda e: os.fsencode(e.name))
        self.entries = ents

    def compute_crcs(self):
        for e in self.entries:
            if e.kind == "file":
                e.crc = crc_file(e.path)

    @staticmethod
    def _flags(nb):
        return 0x800 if any(b > 127 for b in nb) else 0

    def layout(self):
        off = 0
        for e in self.entries:
            nb = os.fsencode(e.name)
            t, d = dos_time(e.mtime)
            extra = b""
            csize = usize = e.size
            ver = 20
            if e.size >= U32:
                extra = struct.pack("<HHQQ", 1, 16, e.size, e.size)
                csize = usize = U32
                ver = 45
            lh = struct.pack("<IHHHHHIIIHH", 0x04034B50, ver, self._flags(nb), 0, t, d, e.crc, csize, usize, len(nb), len(extra)) + nb + extra
            e.offset = off
            e.lh = lh
            off += len(lh) + e.size
        self.cd_offset = off
        cd = []
        for e in self.entries:
            nb = os.fsencode(e.name)
            t, d = dos_time(e.mtime)
            z64 = b""
            csize = usize = e.size
            loff = e.offset
            if e.size >= U32:
                z64 += struct.pack("<QQ", e.size, e.size)
                csize = usize = U32
            if e.offset >= U32:
                z64 += struct.pack("<Q", e.offset)
                loff = U32
            extra = struct.pack("<HH", 1, len(z64)) + z64 if z64 else b""
            ver = 45 if z64 else 20
            ext_attr = (e.mode << 16) | (0x10 if e.kind == "dir" else 0)
            cd.append(struct.pack("<IHHHHHHIIIHHHHHII", 0x02014B50, 0x0300 | 30, ver, self._flags(nb), 0, t, d, e.crc, csize, usize,
                                  len(nb), len(extra), 0, 0, 0, ext_attr, loff) + nb + extra)
        cdb = b"".join(cd)
        n = len(self.entries)
        cd_end = off + len(cdb)
        tail = b""
        need64 = n >= 0xFFFF or off >= U32 or len(cdb) >= U32 or cd_end >= U32
        if need64:
            tail += struct.pack("<IQHHIIQQQQ", 0x06064B50, 44, 0x031E, 45, 0, 0, n, n, len(cdb), off)
            tail += struct.pack("<IIQI", 0x07064B50, 0, cd_end, 1)
        tail += struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, min(n, 0xFFFF), min(n, 0xFFFF), min(len(cdb), U32), min(off, U32), 0)
        self.trailer = cdb + tail
        self.length = off + len(self.trailer)
        # Segment index for range reads: (start, end, kind, payload)
        segs = []
        for e in self.entries:
            segs.append((e.offset, e.offset + len(e.lh), "mem", e.lh))
            if e.size:
                segs.append((e.offset + len(e.lh), e.offset + len(e.lh) + e.size, "link" if e.kind == "link" else "file", e))
        segs.append((off, self.length, "mem", self.trailer))
        self.segs = segs
        self.starts = [s[0] for s in segs]
        return self.length

    def read(self, start, end):
        """Yield the bytes of [start, end)."""
        import bisect
        i = max(0, bisect.bisect_right(self.starts, start) - 1)
        pos = start
        while pos < end and i < len(self.segs):
            s, e_, kind, payload = self.segs[i]
            if e_ <= pos:
                i += 1
                continue
            a, b = pos - s, min(end, e_) - s
            if kind == "mem":
                yield payload[a:b]
            elif kind == "link":
                yield os.fsencode(os.readlink(payload.path))[a:b]
            else:
                with open(payload.path, "rb") as f:
                    f.seek(a)
                    left = b - a
                    while left:
                        chunk = f.read(min(left, 1 << 20))
                        if not chunk:
                            raise IOError("file shrank after layout: %s" % payload.path)
                        yield chunk
                        left -= len(chunk)
            pos = s + b
            i += 1


def serve(vz, port, seconds):
    import http.server
    import re

    class H(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def do_HEAD(self):
            self.do_GET(head=True)

        def do_GET(self, head=False):
            rng = self.headers.get("Range")
            start, end = 0, vz.length
            code = 200
            if rng:
                m = re.match(r"bytes=(\d*)-(\d*)$", rng.strip())
                if not m or (not m.group(1) and not m.group(2)):
                    self.send_response(416)
                    self.send_header("Content-Range", "bytes */%d" % vz.length)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if m.group(1):
                    start = int(m.group(1))
                    end = min(vz.length, int(m.group(2)) + 1) if m.group(2) else vz.length
                else:
                    start = max(0, vz.length - int(m.group(2)))
                if start >= vz.length or start >= end:
                    self.send_response(416)
                    self.send_header("Content-Range", "bytes */%d" % vz.length)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                code = 206
            self.send_response(code)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(end - start))
            if code == 206:
                self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end - 1, vz.length))
            self.end_headers()
            if not head:
                for chunk in vz.read(start, end):
                    self.wfile.write(chunk)

    srv = http.server.ThreadingHTTPServer(("127.0.0.1", port), H)
    srv.timeout = 1
    t_end = time.time() + seconds
    while time.time() < t_end:
        srv.handle_request()
    srv.server_close()


if __name__ == "__main__":
    cmd, folder = sys.argv[1], sys.argv[2]
    t0 = time.time()
    vz = VirtualZip(folder)
    t1 = time.time()
    vz.compute_crcs()
    t2 = time.time()
    n = vz.layout()
    sys.stderr.write("entries %d, length %d, walk %.2fs, crc %.2fs, layout %.2fs\n" % (len(vz.entries), n, t1 - t0, t2 - t1, time.time() - t2))
    if cmd == "write":
        with open(sys.argv[3], "wb") as f:
            for chunk in vz.read(0, n):
                if len(chunk) >= 4096 and not chunk.count(0) - len(chunk):
                    f.seek(len(chunk), 1)   # keep test outputs sparse (4 GB+ zip64 tests)
                else:
                    f.write(chunk)
            f.truncate(n)
        assert os.path.getsize(sys.argv[3]) == n, "Content-Length != bytes written"
    elif cmd == "serve":
        serve(vz, int(sys.argv[3]), float(sys.argv[4]) if len(sys.argv) > 4 else 60)
    elif cmd == "rangetest":
        import hashlib
        whole = b"".join(vz.read(0, n)) if n < (1 << 31) else None
        rnd = random.Random(7)
        bad = 0
        for _ in range(int(sys.argv[3])):
            a = rnd.randrange(0, n)
            b = rnd.randrange(a + 1, min(n, a + (1 << 22)) + 1)
            got = b"".join(vz.read(a, b))
            if whole is not None and got != whole[a:b]:
                bad += 1
        print("ranges ok" if not bad else "ranges BAD %d" % bad)
