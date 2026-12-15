"""gen_synthetic.py OUTDIR [--big]: builds small synthetic IPAs, one per edge case, from hand-made Mach-Os.

The Mach-Os are minimal but structurally real (header, __PAGEZERO/__TEXT/__LINKEDIT, a __text section filled with a
known pattern, LC_ID_DYLIB/LC_LOAD_DYLIB/LC_RPATH), unsigned, so the signer has to add LC_CODE_SIGNATURE itself.
They are for testing the signer and the archive code, not for running on a device.
Every case is described in CASES (name -> what it proves). --big adds a 4.1 GB entry (zip64 by size).
Run with python3 -I.
"""
import io
import os
import plistlib
import struct
import sys
import unicodedata
import zipfile
import zlib

PAGE = 0x4000
CPU_ARM64, SUB_ALL, SUB_E = 0x0100000C, 0, 2
MH_EXECUTE, MH_DYLIB, MH_BUNDLE = 2, 6, 8
PATTERN = bytes(range(256))


def seg64(name, vmaddr, vmsize, fileoff, filesize, sects=(), prot=5):
    cmd = struct.pack("<II16sQQQQiiII", 0x19, 72 + 80 * len(sects), name.encode(), vmaddr, vmsize, fileoff, filesize, prot, prot, len(sects), 0)
    for sname, segname, addr, size, off in sects:
        cmd += struct.pack("<16s16sQQIIIIIIII", sname.encode(), segname.encode(), addr, size, off, 2, 0, 0, 0x80000400, 0, 0, 0)
    return cmd


def strcmd(cmd, s, extra=b""):
    body = extra + s.encode() + b"\0"
    hdr = 8 + 4 if cmd != 0x8000001C else 12
    total = (hdr + len(body) + 7) & ~7
    return struct.pack("<III", cmd, total, hdr) + body + b"\0" * (total - hdr - len(body))


def dylib_cmd(cmd, name):
    body = struct.pack("<III", 2, 0x10000, 0x10000) + name.encode() + b"\0"
    total = (24 + len(name) + 1 + 7) & ~7
    return struct.pack("<III", cmd, total, 24) + body[:12] + body[12:] + b"\0" * (total - 24 - len(name) - 1)


def mk_macho(filetype=MH_EXECUTE, text_size=PAGE, text_vmsize=None, lc_pad=0x200, sub=SUB_ALL, dylib_id=None,
             loads=(), rpaths=(), text_section=True, linkedit=0x100, encrypted=False):
    """One thin arm64 slice."""
    cmds = []
    base = 0x100000000 if filetype == MH_EXECUTE else 0
    if filetype == MH_EXECUTE:
        cmds.append(seg64("__PAGEZERO", 0, 0x100000000, 0, 0, prot=0))
    text_vmsize = text_vmsize or text_size
    # Section offset is filled in after we know sizeofcmds.
    cmds.append(None)
    cmds.append(seg64("__LINKEDIT", base + text_vmsize, PAGE, text_size, linkedit, prot=1))
    if dylib_id:
        cmds.append(dylib_cmd(0xD, dylib_id))
    for l in loads:
        cmds.append(dylib_cmd(0xC, l))
    for r in rpaths:
        cmds.append(strcmd(0x8000001C, r))
    if encrypted:
        cmds.append(struct.pack("<IIIIII", 0x2C, 24, PAGE, PAGE, 1, 0))
    text_cmd_size = 72 + (80 if text_section else 0)
    sizeofcmds = sum(len(c) for c in cmds if c) + text_cmd_size
    sect_off = 32 + sizeofcmds + lc_pad
    sects = [("__text", "__TEXT", base + sect_off, text_size - sect_off, sect_off)] if text_section else []
    cmds[cmds.index(None)] = seg64("__TEXT", base, text_vmsize, 0, text_size, sects)
    lc = b"".join(cmds)
    assert len(lc) == sizeofcmds
    hdr = struct.pack("<IiIIIIII", 0xFEEDFACF, CPU_ARM64, sub, filetype, len(cmds), sizeofcmds, 0x00200085, 0)
    body = hdr + lc + b"\0" * lc_pad
    body += (PATTERN * ((text_size - len(body)) // 256 + 1))[:text_size - len(body)]
    body += b"\x11" * linkedit
    return body


def mk_fat(slices):
    out = struct.pack(">II", 0xCAFEBABE, len(slices))
    off = PAGE
    table = b""
    blobs = b""
    for s in slices:
        cpu, sub = struct.unpack("<iI", s[4:12])
        table += struct.pack(">IIIII", cpu, sub, off, len(s), 14)
        pad = (-(off + len(s))) % PAGE
        blobs += s + b"\0" * pad
        off += len(s) + pad
    out += table
    out += b"\0" * (PAGE - len(out))
    return out + blobs


def info(bid, exe=None, **extra):
    d = {"CFBundleIdentifier": bid, "CFBundleName": bid.split(".")[-1], "CFBundlePackageType": "APPL",
         "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0", "MinimumOSVersion": "15.0",
         "CFBundleSupportedPlatforms": ["iPhoneOS"]}
    if exe:
        d["CFBundleExecutable"] = exe
    for k, v in extra.items():
        if v is None:
            d.pop(k, None)
        else:
            d[k] = v
    return d


APP = "Payload/Syn.app/"
BID = "com.fastsign.syn"


def base_files():
    return {
        APP + "Info.plist": plistlib.dumps(info(BID, "Syn")),
        APP + "Syn": mk_macho(MH_EXECUTE, loads=["@rpath/Foo", "/usr/lib/libSystem.B.dylib"], rpaths=["@executable_path/Frameworks"]),
        APP + "Frameworks/Foo": mk_macho(MH_DYLIB, dylib_id="@rpath/Foo"),
        APP + "PkgInfo": b"APPL????",
    }


def write(path, files, modes=None, method=zipfile.ZIP_DEFLATED, symlinks=None, made_by=3, stream=False, extra_entries=()):
    modes = modes or {}
    symlinks = symlinks or {}
    raw = io.BytesIO()

    class Unseekable(io.RawIOBase):
        def write(self, b):
            return raw.write(b)

        def writable(self):
            return True

    target = Unseekable() if stream else raw
    with zipfile.ZipFile(target, "w", method) as z:
        dirs = set()
        for n in list(files) + list(symlinks):
            parts = n.split("/")[:-1]
            for k in range(1, len(parts) + 1):
                dirs.add("/".join(parts[:k]) + "/")
        for d in sorted(dirs):
            zi = zipfile.ZipInfo(d)
            zi.create_system = made_by
            zi.external_attr = (0o40755 << 16) | 0x10
            z.writestr(zi, b"")
        for n, data in files.items():
            zi = zipfile.ZipInfo(n, (2024, 1, 1, 0, 0, 0))
            zi.create_system = made_by
            m = modes.get(n, 0o755 if data[:4] in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe") else 0o644)
            zi.external_attr = (0o100000 | m) << 16
            zi.compress_type = method
            z.writestr(zi, data)
        for n, tgt in symlinks.items():
            zi = zipfile.ZipInfo(n, (2024, 1, 1, 0, 0, 0))
            zi.create_system = 3
            zi.external_attr = (0o120755 << 16)
            z.writestr(zi, tgt.encode())
        for zi, data in extra_entries:
            z.writestr(zi, data)
    with open(path, "wb") as f:
        f.write(raw.getvalue())


def patch_flag(path, name, set_bits=0, method=None):
    """Patch general purpose flags / method of one entry in both local and central headers."""
    data = bytearray(open(path, "rb").read())
    nb = name.encode()
    for sig, flag_off, meth_off, name_len_off, name_off in ((b"PK\x03\x04", 6, 8, 26, 30), (b"PK\x01\x02", 8, 10, 28, 46)):
        i = 0
        while True:
            i = data.find(sig, i)
            if i < 0:
                break
            ln = struct.unpack("<H", data[i + name_len_off:i + name_len_off + 2])[0]
            if bytes(data[i + name_off:i + name_off + ln]) == nb:
                f = struct.unpack("<H", data[i + flag_off:i + flag_off + 2])[0] | set_bits
                data[i + flag_off:i + flag_off + 2] = struct.pack("<H", f)
                if method is not None:
                    data[i + meth_off:i + meth_off + 2] = struct.pack("<H", method)
            i += 4
    open(path, "wb").write(bytes(data))


CASES = {}


def case(name, proves):
    def deco(fn):
        CASES[name] = (proves, fn)
        return fn
    return deco


@case("base", "sanity: a minimal app with an extensionless @rpath dylib in Frameworks signs and verifies")
def c_base(p):
    write(p, base_files())


@case("macho_in_resources", "Mach-Os outside Frameworks (Resources/, a .bundle with and without CFBundleExecutable, a loose MH_EXECUTE) are all signed and sealed")
def c_res(p):
    f = base_files()
    f[APP + "Resources/helper.dylib"] = mk_macho(MH_DYLIB, dylib_id="@rpath/helper.dylib")
    f[APP + "Resources/tool"] = mk_macho(MH_EXECUTE)
    f[APP + "Plugin.bundle/Info.plist"] = plistlib.dumps(info(BID + ".plugin", "Plugin", CFBundlePackageType="BNDL"))
    f[APP + "Plugin.bundle/Plugin"] = mk_macho(MH_BUNDLE)
    f[APP + "Res.bundle/Info.plist"] = plistlib.dumps(info(BID + ".res", None, CFBundlePackageType="BNDL"))
    f[APP + "Res.bundle/inner.dylib"] = mk_macho(MH_DYLIB, dylib_id="@rpath/inner.dylib")
    write(p, f)


@case("framework_no_plist", "a .framework without Info.plist, and one whose Info.plist lacks CFBundleIdentifier (zsign drops both from the bundle list)")
def c_fw(p):
    f = base_files()
    f[APP + "Frameworks/Bar.framework/Bar"] = mk_macho(MH_DYLIB, dylib_id="@rpath/Bar.framework/Bar")
    f[APP + "Frameworks/Baz.framework/Baz"] = mk_macho(MH_DYLIB, dylib_id="@rpath/Baz.framework/Baz")
    f[APP + "Frameworks/Baz.framework/Info.plist"] = plistlib.dumps(info("x", "Baz", CFBundleIdentifier=None, CFBundlePackageType="FMWK"))
    f[APP + "Frameworks/Baz.framework/res.txt"] = b"hello"
    write(p, f)


@case("symlinks", "symlink entries (a dylib link inside a flat framework as in Spotify's CydiaSubstrate, a file link, a folder link) survive unzip, signing and zip")
def c_sym(p):
    f = base_files()
    fw = APP + "Frameworks/C.framework/"
    f[fw + "C"] = mk_macho(MH_DYLIB, dylib_id="@rpath/C.framework/C")
    f[fw + "Info.plist"] = plistlib.dumps(info(BID + ".c", "C", CFBundlePackageType="FMWK"))
    f[fw + "Libraries/Boot.dylib"] = mk_macho(MH_DYLIB, dylib_id="@rpath/C.framework/Libraries/Boot.dylib")
    f[APP + "Resources/real.txt"] = b"real"
    f[APP + "Resources/real_assets/a.txt"] = b"asset"
    write(p, f, symlinks={fw + "Libraries/Inj.dylib": "Boot.dylib", APP + "Resources/link.txt": "real.txt",
                          APP + "Resources/assets": "real_assets"})


@case("versioned_framework", "a macOS-style versioned framework (Info.plist under Versions/A/Resources, links at the top): iOS needs a flat framework")
def c_vfw(p):
    f = base_files()
    fw = APP + "Frameworks/V.framework/"
    f[fw + "Versions/A/V"] = mk_macho(MH_DYLIB, dylib_id="@rpath/V.framework/V")
    f[fw + "Versions/A/Resources/Info.plist"] = plistlib.dumps(info(BID + ".v", "V", CFBundlePackageType="FMWK"))
    write(p, f, symlinks={fw + "Versions/Current": "A", fw + "V": "Versions/Current/V", fw + "Resources": "Versions/Current/Resources"})


@case("modes", "0-byte files, read-only (0444, 0555) files and a Mach-O stored without exec bit keep or gain the right modes")
def c_modes(p):
    f = base_files()
    f[APP + "empty"] = b""
    f[APP + "ro.txt"] = b"read only"
    f[APP + "ro_exec.sh"] = b"#!/bin/sh\necho hi\n"
    f[APP + "Frameworks/ro.dylib"] = mk_macho(MH_DYLIB, dylib_id="@rpath/ro.dylib")
    write(p, f, modes={APP + "ro.txt": 0o444, APP + "ro_exec.sh": 0o555, APP + "Frameworks/ro.dylib": 0o444, APP + "Syn": 0o644})


@case("java_class", "a non-Mach-O file starting 0xCAFEBABE (a Java class) is picked up by zsign's magic test")
def c_java(p):
    f = base_files()
    f[APP + "Resources/Hello.class"] = bytes.fromhex("cafebabe00000034") + b"\x00\x1d" + os.urandom(600)
    write(p, f)


@case("truncated_macho", "a truncated Mach-O (load commands run past the end of the file)")
def c_trunc(p):
    f = base_files()
    m = mk_macho(MH_DYLIB, dylib_id="@rpath/t.dylib")
    f[APP + "Frameworks/t.dylib"] = m[:200]
    write(p, f)


@case("fat_text_differs", "a fat arm64+arm64e dylib whose slices have different __TEXT sizes (execSegLimit per slice)")
def c_fat(p):
    f = base_files()
    a = mk_macho(MH_DYLIB, text_size=PAGE, dylib_id="@rpath/fat.dylib")
    b = mk_macho(MH_DYLIB, text_size=3 * PAGE, sub=SUB_E, dylib_id="@rpath/fat.dylib")
    f[APP + "Frameworks/fat.dylib"] = mk_fat([a, b])
    f[APP + "Frameworks/fatexe"] = mk_fat([mk_macho(MH_EXECUTE, text_size=2 * PAGE), mk_macho(MH_EXECUTE, text_size=PAGE, sub=SUB_E)])
    write(p, f)


@case("lc_free_8", "an unsigned dylib with only 8 bytes between the load commands and __text (needs 16 for LC_CODE_SIGNATURE)")
def c_lc8(p):
    f = base_files()
    f[APP + "Frameworks/tight.dylib"] = mk_macho(MH_DYLIB, lc_pad=8, dylib_id="@rpath/tight.dylib")
    write(p, f)


@case("no_text_section", "an unsigned dylib without a __text section (zsign measures free space from __text only)")
def c_notext(p):
    f = base_files()
    f[APP + "Frameworks/data.dylib"] = mk_macho(MH_DYLIB, text_section=False, dylib_id="@rpath/data.dylib")
    write(p, f)


@case("nested_bundles", "appex missing CFBundleVersion, appex with an unprefixed ID, nested .app (App Clip), Watch app, XPC service")
def c_nested(p):
    f = base_files()
    ap = APP + "PlugIns/Share.appex/"
    f[ap + "Info.plist"] = plistlib.dumps(info(BID + ".share", "Share", CFBundlePackageType="XPC!", CFBundleVersion=None, CFBundleShortVersionString=None,
                                               NSExtension={"NSExtensionPointIdentifier": "com.apple.share-services"}))
    f[ap + "Share"] = mk_macho(MH_EXECUTE)
    ap2 = APP + "PlugIns/Other.appex/"
    f[ap2 + "Info.plist"] = plistlib.dumps(info("com.other.widget", "Other", CFBundlePackageType="XPC!",
                                                NSExtension={"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}))
    f[ap2 + "Other"] = mk_macho(MH_EXECUTE)
    cl = APP + "AppClips/Clip.app/"
    f[cl + "Info.plist"] = plistlib.dumps(info(BID + ".Clip", "Clip"))
    f[cl + "Clip"] = mk_macho(MH_EXECUTE)
    w = APP + "Watch/W.app/"
    f[w + "Info.plist"] = plistlib.dumps(info(BID + ".watchkitapp", "W"))
    f[w + "W"] = mk_macho(MH_EXECUTE)
    x = APP + "XPCServices/Svc.xpc/"
    f[x + "Info.plist"] = plistlib.dumps(info(BID + ".svc", "Svc", CFBundlePackageType="XPC!"))
    f[x + "Svc"] = mk_macho(MH_EXECUTE)
    write(p, f)


@case("names", "entry names with leading/trailing spaces, NFD and NFC accents, with and without the UTF-8 flag")
def c_names(p):
    f = base_files()
    f[APP + "Resources/trailing "] = b"t"
    f[APP + "Resources/ leading"] = b"l"
    f[APP + unicodedata.normalize("NFD", "Resources/café.png")] = b"nfd"
    f[APP + unicodedata.normalize("NFC", "Resources/naïve.png")] = b"nfc"
    write(p, f)


@case("names_cp437", "a non-ASCII name stored without the UTF-8 flag (CP437 per the spec)")
def c_cp437(p):
    f = base_files()
    raw = io.BytesIO()
    write(p, f)
    # Rewrite one entry name as raw UTF-8 bytes without flag 0x800.
    data = open(p, "rb").read()
    old = (APP + "PkgInfo").encode()
    new = (APP + "PkgInfö").encode("utf-8")
    assert len(new) == len(old) + 1
    # Same length is easier: replace 'PkgInfo' (7) with 'PkgInf\xf6' (UTF-8 8 bytes) is not same length; use 'Pkg\xe9nf' instead.
    new = (APP + "Pkénfo").encode("utf-8")
    assert len(new) == len(old)
    open(p, "wb").write(data.replace(old, new))


@case("duplicates", "the same entry name twice with different content (last one wins in zsign, first in others?)")
def c_dup(p):
    f = base_files()
    zi = zipfile.ZipInfo(APP + "dup.txt", (2024, 1, 1, 0, 0, 0))
    zi.create_system = 3
    zi.external_attr = 0o100644 << 16
    zi2 = zipfile.ZipInfo(APP + "dup.txt", (2024, 1, 1, 0, 0, 0))
    zi2.create_system = 3
    zi2.external_attr = 0o100644 << 16
    import warnings
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        write(p, f, extra_entries=[(zi, b"first"), (zi2, b"second")])


@case("outside_payload", "entries outside Payload/ (__MACOSX, a top-level file, SC_Info) are ignored, not signed into the app")
def c_out(p):
    f = base_files()
    f["__MACOSX/Payload/._Syn.app"] = b"\x00\x05\x16\x07junk"
    f["iTunesMetadata.plist"] = plistlib.dumps({"a": 1})
    f["SC_Info/Syn.sinf"] = b"sinf"
    write(p, f)


@case("data_descriptors", "every entry written with a data descriptor (streamed zip, sizes after the data)")
def c_dd(p):
    write(p, base_files(), stream=True)


@case("method_bzip2", "an entry compressed with bzip2 (method 12)")
def c_bz(p):
    f = base_files()
    f[APP + "Resources/b.txt"] = b"bzip2 " * 100
    write(p, f)
    # Rewrite just that entry with bzip2.
    z = zipfile.ZipFile(p)
    items = [(i, z.read(i)) for i in z.infolist()]
    with zipfile.ZipFile(p, "w") as out:
        for i, d in items:
            if i.filename.endswith("b.txt"):
                i.compress_type = zipfile.ZIP_BZIP2
            out.writestr(i, d)


@case("method_deflate64", "an entry that claims deflate64 (method 9)")
def c_d64(p):
    f = base_files()
    f[APP + "Resources/d.txt"] = b"deflate64 " * 100
    write(p, f)
    patch_flag(p, APP + "Resources/d.txt", method=9)


@case("encrypted_entry", "an entry with the traditional-encryption flag set")
def c_enc(p):
    f = base_files()
    f[APP + "Resources/e.txt"] = b"secret"
    write(p, f, method=zipfile.ZIP_STORED)
    patch_flag(p, APP + "Resources/e.txt", set_bits=1)


@case("cd_mismatch", "central directory size disagrees with the local header (truncated/corrupt archive)")
def c_cd(p):
    f = base_files()
    f[APP + "Resources/c.txt"] = b"c" * 1000
    write(p, f, method=zipfile.ZIP_STORED)
    data = bytearray(open(p, "rb").read())
    nb = (APP + "Resources/c.txt").encode()
    i = data.find(b"PK\x01\x02" + b"")
    while i >= 0:
        ln = struct.unpack("<H", data[i + 28:i + 30])[0]
        if bytes(data[i + 46:i + 46 + ln]) == nb:
            data[i + 20:i + 24] = struct.pack("<I", 900)   # compressed size
            data[i + 24:i + 28] = struct.pack("<I", 900)   # uncompressed size
        i = data.find(b"PK\x01\x02", i + 4)
    open(p, "wb").write(bytes(data))


@case("entries_70k", "70,000 entries (zip64 end of central directory by count)")
def c_70k(p):
    f = base_files()
    for i in range(70000):
        f[APP + "many/%02d/%05d.txt" % (i // 1000, i)] = b"%d" % i
    write(p, f, method=zipfile.ZIP_STORED)


@case("plist_fidelity", "Info.plist with dates, data, reals, big ints, unicode, escapes, empty containers, binary format, then a bundle ID change")
def c_plist(p):
    import datetime
    f = base_files()
    d = info(BID, "Syn", Date=datetime.datetime(2020, 1, 2, 3, 4, 5), Data=b"\x00\x01\xff", Real=1.5, RealWhole=2.0, Big=2 ** 40, Neg=-7,
             Uni="café \U0001F600", Esc="a & b < c > d \" '", Empty={}, EmptyArr=[], Bool=False, Nested={"a": [1, {"b": "c"}]},
             CFBundleURLTypes=[{"CFBundleURLSchemes": ["syn"]}])
    f[APP + "Info.plist"] = plistlib.dumps(d, fmt=plistlib.FMT_BINARY)
    ap = APP + "PlugIns/Share.appex/"
    f[ap + "Info.plist"] = plistlib.dumps(info(BID + ".share", "Share", CFBundlePackageType="XPC!", NSExtension={"NSExtensionPointIdentifier": "com.apple.share-services"},
                                               Ref="com.fastsign.syn.share and com.fastsign.synthetic"), fmt=plistlib.FMT_BINARY)
    f[ap + "Share"] = mk_macho(MH_EXECUTE)
    write(p, f)


@case("encrypted_appex", "decrypted main app with a still-encrypted extension (common in tweaked IPAs)")
def c_encappex(p):
    f = base_files()
    ap = APP + "PlugIns/Share.appex/"
    f[ap + "Info.plist"] = plistlib.dumps(info(BID + ".share", "Share", CFBundlePackageType="XPC!", NSExtension={"NSExtensionPointIdentifier": "com.apple.share-services"}))
    f[ap + "Share"] = mk_macho(MH_EXECUTE, encrypted=True)
    write(p, f)


@case("symlink_abs", "a symlink with an absolute target (/etc/passwd) must be refused, naming the entry")
def c_symabs(p):
    write(p, base_files(), symlinks={APP + "Resources/evil": "/etc/passwd"})


@case("symlink_escape", "a symlink whose relative target climbs out of the .app must be refused, naming the entry")
def c_symesc(p):
    write(p, base_files(), symlinks={APP + "Resources/evil": "../../../outside.txt"})


@case("fat_bad", "a CA FE BA BE file whose fat header points past the end of the file is a resource, not a crash")
def c_fatbad(p):
    f = base_files()
    hdr = struct.pack(">II", 0xCAFEBABE, 2)
    hdr += struct.pack(">iiIII", CPU_ARM64, SUB_ALL, 0x4000, 0x100000, 14)
    hdr += struct.pack(">iiIII", CPU_ARM64, SUB_E, 0x200000, 0x100000, 14)
    f[APP + "Resources/notfat.bin"] = hdr + b"\x00" * 300
    write(p, f)


@case("fat64", "a FAT_MAGIC_64 (CA FE BA BF) Mach-O is detected and refused by name, not shipped with its old signature")
def c_fat64(p):
    f = base_files()
    a = mk_macho(MH_DYLIB, dylib_id="@rpath/f64.dylib")
    b = mk_macho(MH_DYLIB, sub=SUB_E, dylib_id="@rpath/f64.dylib")
    hdr = struct.pack(">II", 0xCAFEBABF, 2)
    off1 = PAGE
    off2 = off1 + ((len(a) + PAGE - 1) // PAGE) * PAGE
    hdr += struct.pack(">iiQQII", CPU_ARM64, SUB_ALL, off1, len(a), 14, 0)
    hdr += struct.pack(">iiQQII", CPU_ARM64, SUB_E, off2, len(b), 14, 0)
    data = hdr.ljust(off1, b"\x00") + a
    data = data.ljust(off2, b"\x00") + b
    f[APP + "Frameworks/f64.dylib"] = data
    write(p, f)


def c_big(p):
    """4.1 GB of zeros, deflated (the IPA is small, the unpacked file needs zip64 by size)."""
    f = base_files()
    with zipfile.ZipFile(p, "w", zipfile.ZIP_DEFLATED) as z:
        for n, d in f.items():
            zi = zipfile.ZipInfo(n, (2024, 1, 1, 0, 0, 0))
            zi.create_system = 3
            zi.external_attr = (0o100755 if n.endswith(("Syn", "Foo")) else 0o100644) << 16
            zi.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(zi, d)
        zi = zipfile.ZipInfo(APP + "Resources/big.bin", (2024, 1, 1, 0, 0, 0))
        zi.create_system = 3
        zi.external_attr = 0o100644 << 16
        zi.compress_type = zipfile.ZIP_DEFLATED
        with z.open(zi, "w", force_zip64=True) as w:
            chunk = b"\0" * (1 << 24)
            for _ in range((0x107000000) // len(chunk)):
                w.write(chunk)


if __name__ == "__main__":
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "CASES.tsv"), "w") as idx:
        for name, (proves, fn) in CASES.items():
            fn(os.path.join(out, name + ".ipa"))
            idx.write("%s\t%s\n" % (name, proves))
        if "--big" in sys.argv:
            c_big(os.path.join(out, "zip64_4gb.ipa"))
            idx.write("zip64_4gb\ta 4.4 GB entry (zip64 by size) survives unzip, signing and zip\n")
    print("\n".join(sorted(os.listdir(out))))
