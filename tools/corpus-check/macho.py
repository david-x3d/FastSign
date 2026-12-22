"""Minimal Mach-O and code signature parser for the corpus checks, independent of zsign.

Only what the checks need: slices, header, load commands, LC_CODE_SIGNATURE, the SuperBlob and its
CodeDirectories, entitlements and the CMS blob. Everything is bounds-checked and raises MachOError.
"""
import hashlib
import struct

MH_MAGIC, MH_MAGIC_64 = 0xFEEDFACE, 0xFEEDFACF
FAT_MAGIC, FAT_MAGIC_64 = 0xCAFEBABE, 0xCAFEBABF
CPU_ARM64, CPU_ARM, CPU_ARM64_32 = 0x0100000C, 12, 0x0200000C
MH_EXECUTE, MH_DYLIB, MH_BUNDLE = 2, 6, 8
LC_SEGMENT, LC_SEGMENT_64, LC_CODE_SIGNATURE = 0x1, 0x19, 0x1D
LC_ENCRYPTION_INFO, LC_ENCRYPTION_INFO_64 = 0x21, 0x2C
LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LAZY_LOAD_DYLIB, LC_LOAD_UPWARD_DYLIB = 0xC, 0x80000018, 0x8000001F, 0x20, 0x80000023
LC_RPATH, LC_ID_DYLIB = 0x8000001C, 0xD
CSMAGIC_EMBEDDED_SIGNATURE, CSMAGIC_CODEDIRECTORY = 0xFADE0CC0, 0xFADE0C02
CS_EXECSEG_MAIN_BINARY = 0x1

HASH = {1: (20, hashlib.sha1), 2: (32, hashlib.sha256), 3: (20, lambda d=b"": _trunc256(d)), 4: (48, hashlib.sha384)}


class _trunc256:
    """SHA-256 truncated to 20 bytes (code signature hash type 3)."""

    def __init__(self, d=b""):
        self.h = hashlib.sha256(d)

    def update(self, d):
        self.h.update(d)

    def digest(self):
        return self.h.digest()[:20]


class MachOError(Exception):
    pass


def magic_kind(head: bytes):
    """'thin', 'fat', 'fat64' or None, from the first 4 bytes (any endianness the loader accepts)."""
    if len(head) < 4:
        return None
    le = struct.unpack("<I", head[:4])[0]
    be = struct.unpack(">I", head[:4])[0]
    if le in (MH_MAGIC, MH_MAGIC_64) or be in (MH_MAGIC, MH_MAGIC_64):
        return "thin"
    if be == FAT_MAGIC:
        return "fat"
    if be == FAT_MAGIC_64:
        return "fat64"
    return None


def zsign_thinks_macho(head: bytes):
    """zsign's GetObjectsToSign test: MH_MAGIC/CIGAM(_64) or FAT_MAGIC/CIGAM, read little endian. FAT_MAGIC_64 is
    not included."""
    if len(head) < 4:
        return False
    m = struct.unpack("<I", head[:4])[0]
    return m in (0xFEEDFACE, 0xCEFAEDFE, 0xFEEDFACF, 0xCFFAEDFE, 0xCAFEBABE, 0xBEBAFECA)


def loadable(data: bytes):
    """False for object files and code for another processor (a GPU's): Mach-Os that no process on an iPhone loads."""
    if data[:4] == b"\xca\xfe\xba\xbe":
        try:
            parts = slices(data)
        except MachOError:
            return True
    else:
        parts = [(0, len(data))]
    for at, _ in parts:
        h = data[at:at + 16]
        if len(h) < 16 or h[:4] not in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe"):
            return True
        cpu, _, kind = struct.unpack("<III", h[4:])
        if kind != 1 and cpu & 0xFFFFFF in (7, 12):
            return True
    return False


def slices(data: bytes):
    """[(offset, length)] of thin Mach-O slices. Raises MachOError on a damaged header."""
    kind = magic_kind(data[:4])
    if kind == "thin":
        return [(0, len(data))]
    if kind in ("fat", "fat64"):
        if len(data) < 8:
            raise MachOError("fat header truncated")
        n = struct.unpack(">I", data[4:8])[0]
        if n == 0 or n > 64:
            raise MachOError(f"fat header claims {n} slices (not a Mach-O?)")
        out = []
        esz = 32 if kind == "fat64" else 20
        for i in range(n):
            p = 8 + i * esz
            if p + esz > len(data):
                raise MachOError("fat arch table truncated")
            if kind == "fat64":
                cpu, sub, off, size = struct.unpack(">IIQQ", data[p:p + 24])
            else:
                cpu, sub, off, size = struct.unpack(">IIII", data[p:p + 16])
            if off + size > len(data) or size < 28:
                raise MachOError(f"fat slice {i} outside the file")
            out.append((off, size))
        return out
    raise MachOError("not a Mach-O")


class Slice:
    def __init__(self, data: bytes, off: int, size: int):
        self.data, self.off, self.size = data, off, size
        b = data[off:off + size]
        if len(b) < 28:
            raise MachOError("header truncated")
        m = struct.unpack("<I", b[:4])[0]
        if m not in (MH_MAGIC, MH_MAGIC_64):
            raise MachOError("big endian or unknown slice magic 0x%08x" % m)
        self.is64 = m == MH_MAGIC_64
        self.cputype, self.cpusubtype, self.filetype, self.ncmds, self.sizeofcmds = struct.unpack("<iIIII", b[4:24])
        self.cpusubtype &= 0x00FFFFFF
        hdr = 32 if self.is64 else 28
        if hdr + self.sizeofcmds > size:
            raise MachOError("load commands outside the slice")
        self.cs = None
        self.encrypted = False
        self.dylibs = []
        self.rpaths = []
        self.id_dylib = None
        self.text_vmsize = None
        self.text_fileoff = None
        self.text_filesize = None
        self.first_section_off = None
        p = hdr
        end = hdr + self.sizeofcmds
        for _ in range(self.ncmds):
            if p + 8 > end:
                raise MachOError("load command table truncated")
            cmd, cmdsize = struct.unpack("<II", b[p:p + 8])
            if cmdsize < 8 or p + cmdsize > end:
                raise MachOError("bad load command size")
            lc = b[p:p + cmdsize]
            if cmd == LC_CODE_SIGNATURE:
                self.cs = struct.unpack("<II", lc[8:16])
            elif cmd in (LC_ENCRYPTION_INFO, LC_ENCRYPTION_INFO_64):
                if struct.unpack("<I", lc[16:20])[0] != 0:
                    self.encrypted = True
            elif cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LAZY_LOAD_DYLIB, LC_LOAD_UPWARD_DYLIB, LC_ID_DYLIB):
                o = struct.unpack("<I", lc[8:12])[0]
                name = lc[o:].split(b"\0", 1)[0].decode("utf-8", "replace")
                if cmd == LC_ID_DYLIB:
                    self.id_dylib = name
                else:
                    self.dylibs.append((name, cmd == LC_LOAD_WEAK_DYLIB))
            elif cmd == LC_RPATH:
                o = struct.unpack("<I", lc[8:12])[0]
                self.rpaths.append(lc[o:].split(b"\0", 1)[0].decode("utf-8", "replace"))
            elif cmd in (LC_SEGMENT, LC_SEGMENT_64):
                segname = lc[8:24].split(b"\0", 1)[0]
                if cmd == LC_SEGMENT_64:
                    vmaddr, vmsize, fileoff, filesize = struct.unpack("<QQQQ", lc[24:56])
                    nsects = struct.unpack("<I", lc[64:68])[0]
                    sect0, ssz = 72, 80
                    off_at = 48
                else:
                    vmaddr, vmsize, fileoff, filesize = struct.unpack("<IIII", lc[24:40])
                    nsects = struct.unpack("<I", lc[48:52])[0]
                    sect0, ssz = 56, 68
                    off_at = 40
                if segname == b"__TEXT":
                    self.text_vmsize, self.text_fileoff, self.text_filesize = vmsize, fileoff, filesize
                for j in range(nsects):
                    sp = sect0 + j * ssz
                    if sp + ssz > len(lc):
                        break
                    soff = struct.unpack("<I", lc[sp + off_at:sp + off_at + 4])[0]
                    if soff and (self.first_section_off is None or soff < self.first_section_off):
                        self.first_section_off = soff
            p += cmdsize

    @property
    def arch(self):
        if self.cputype == CPU_ARM64:
            return "arm64e" if self.cpusubtype == 2 else "arm64"
        if self.cputype == CPU_ARM:
            return "armv7"
        if self.cputype == CPU_ARM64_32:
            return "arm64_32"
        return "cpu%x" % self.cputype

    def bytes(self):
        return self.data[self.off:self.off + self.size]

    def superblob(self):
        """{slot type: blob bytes (with header)} or raise."""
        if not self.cs:
            raise MachOError("no LC_CODE_SIGNATURE")
        dataoff, datasize = self.cs
        if dataoff + datasize > self.size or datasize < 12:
            raise MachOError("code signature outside the slice")
        sb = self.data[self.off + dataoff:self.off + dataoff + datasize]
        magic, length, count = struct.unpack(">III", sb[:12])
        if magic != CSMAGIC_EMBEDDED_SIGNATURE:
            raise MachOError("bad SuperBlob magic")
        if length > datasize or 12 + count * 8 > length:
            raise MachOError("SuperBlob length is wrong")
        blobs = {}
        for i in range(count):
            t, o = struct.unpack(">II", sb[12 + i * 8:20 + i * 8])
            if o + 8 > length:
                raise MachOError("blob index outside the SuperBlob")
            bl = struct.unpack(">I", sb[o + 4:o + 8])[0]
            if bl < 8 or o + bl > length:
                raise MachOError("blob outside the SuperBlob")
            if t in blobs:
                raise MachOError("duplicate blob slot %x" % t)
            blobs[t] = sb[o:o + bl]
        return blobs


class CodeDirectory:
    def __init__(self, blob: bytes):
        if len(blob) < 44 or struct.unpack(">I", blob[:4])[0] != CSMAGIC_CODEDIRECTORY:
            raise MachOError("bad CodeDirectory")
        (self.magic, self.length, self.version, self.flags, self.hashOffset, self.identOffset, self.nSpecial,
         self.nCode, self.codeLimit) = struct.unpack(">IIIIIIIII", blob[:36])
        self.hashSize, self.hashType, self.platform, self.pageSizeLog = blob[36], blob[37], blob[38], blob[39]
        self.teamOffset = struct.unpack(">I", blob[48:52])[0] if self.version >= 0x20200 and len(blob) >= 52 else 0
        self.codeLimit64 = struct.unpack(">Q", blob[56:64])[0] if self.version >= 0x20300 and len(blob) >= 64 else 0
        if self.version >= 0x20400 and len(blob) >= 88:
            self.execSegBase, self.execSegLimit, self.execSegFlags = struct.unpack(">QQQ", blob[64:88])
        else:
            self.execSegBase = self.execSegLimit = self.execSegFlags = None
        self.blob = blob
        self.ident = blob[self.identOffset:].split(b"\0", 1)[0].decode("utf-8", "replace")
        self.team = blob[self.teamOffset:].split(b"\0", 1)[0].decode() if self.teamOffset else None
        if self.hashType not in HASH or HASH[self.hashType][0] != self.hashSize:
            raise MachOError("unsupported hash type %d/%d" % (self.hashType, self.hashSize))
        if self.hashOffset + self.nCode * self.hashSize > len(blob) or self.nSpecial * self.hashSize > self.hashOffset:
            raise MachOError("CodeDirectory hash table outside the blob")

    def hasher(self):
        return HASH[self.hashType][1]

    def h(self, data: bytes):
        x = self.hasher()()
        x.update(data)
        return x.digest()

    def special(self, slot):
        if slot > self.nSpecial:
            return None
        o = self.hashOffset - slot * self.hashSize
        return self.blob[o:o + self.hashSize]

    def page(self, i):
        o = self.hashOffset + i * self.hashSize
        return self.blob[o:o + self.hashSize]

    def cdhash(self):
        """Full digest of the CD with its own hash type (callers truncate to 20 bytes)."""
        return self.h(self.blob)


def parse_file(path):
    with open(path, "rb") as f:
        data = f.read()
    return data, [Slice(data, o, s) for o, s in slices(data)]
