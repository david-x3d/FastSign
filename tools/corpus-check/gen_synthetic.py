"""gen_synthetic.py OUTDIR [--big]: builds small synthetic IPAs, one per edge case, from hand-made Mach-Os.

The Mach-Os are tiny, but have everything a real one needs (header, __PAGEZERO/__TEXT/__LINKEDIT, a __text section filled with a
known pattern, LC_ID_DYLIB/LC_LOAD_DYLIB/LC_RPATH), unsigned, so the signer has to add LC_CODE_SIGNATURE itself.
They are for testing the signer and the archive code, not for running on a device.
Every case is described in CASES (name -> what it proves). --big adds a 4.4 GB entry (zip64 by size).
Run with python3 -I.
"""
import datetime
import io
import os
import plistlib
import struct
import sys
import unicodedata
import warnings
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from macho import (CPU_ARM64, LC_CODE_SIGNATURE, LC_ENCRYPTION_INFO_64, LC_ID_DYLIB, LC_LOAD_DYLIB,  # noqa: E402
                   LC_LOAD_WEAK_DYLIB, LC_RPATH, LC_SEGMENT_64, MH_BUNDLE, MH_DYLIB, MH_EXECUTE)

PAGE = 0x4000
SUB_ALL, SUB_E = 0, 2
MH_DSYM = 0xA
PATTERN = bytes(range(256))


def seg64(name, vmaddr, vmsize, fileoff, filesize, sects=(), prot=5):
    cmd = struct.pack("<II16sQQQQiiII", LC_SEGMENT_64, 72 + 80 * len(sects), name.encode(), vmaddr, vmsize, fileoff, filesize, prot, prot, len(sects), 0)
    for sname, segname, addr, size, off in sects:
        cmd += struct.pack("<16s16sQQIIIIIIII", sname.encode(), segname.encode(), addr, size, off, 2, 0, 0, 0x80000400, 0, 0, 0)
    return cmd


def rpath_cmd(path):
    body = path.encode() + b"\0"
    total = (12 + len(body) + 7) & ~7
    return struct.pack("<III", LC_RPATH, total, 12) + body + b"\0" * (total - 12 - len(body))


def dylib_cmd(cmd, name):
    body = struct.pack("<III", 2, 0x10000, 0x10000) + name.encode() + b"\0"
    total = (12 + len(body) + 7) & ~7
    return struct.pack("<III", cmd, total, 24) + body + b"\0" * (total - 12 - len(body))


def mk_macho(filetype=MH_EXECUTE, text_size=PAGE, text_vmsize=None, lc_pad=0x200, sub=SUB_ALL, dylib_id=None,
             loads=(), rpaths=(), text_section=True, linkedit=0x100, encrypted=False, weak=(), signed=False, claimed=None):
    """One thin arm64 slice. `claimed` is the size its load command gives for the signature, when that isn't the real one."""
    cmds = []
    base = 0x100000000 if filetype == MH_EXECUTE else 0
    if filetype == MH_EXECUTE:
        cmds.append(seg64("__PAGEZERO", 0, 0x100000000, 0, 0, prot=0))
    text_vmsize = text_vmsize or text_size
    cmds.append(None)   # __TEXT, filled in once sizeofcmds (and so the section offset) is known
    cmds.append(seg64("__LINKEDIT", base + text_vmsize, -(-linkedit // PAGE) * PAGE, text_size, linkedit, prot=1))
    if dylib_id:
        cmds.append(dylib_cmd(LC_ID_DYLIB, dylib_id))
    for name in loads:
        cmds.append(dylib_cmd(LC_LOAD_DYLIB, name))
    for name in weak:
        cmds.append(dylib_cmd(LC_LOAD_WEAK_DYLIB, name))
    if signed:
        # LC_CODE_SIGNATURE over the whole of __LINKEDIT, which then holds an empty SuperBlob (an old signature).
        cmds.append(struct.pack("<IIII", LC_CODE_SIGNATURE, 16, text_size, claimed or linkedit))
    for path in rpaths:
        cmds.append(rpath_cmd(path))
    if encrypted:
        cmds.append(struct.pack("<IIIIII", LC_ENCRYPTION_INFO_64, 24, PAGE, PAGE, 1, 0))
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
    body += (struct.pack(">III", 0xFADE0CC0, 12, 0) + b"\0" * (linkedit - 12)) if signed else b"\x11" * linkedit
    return body


def mk_macho32(encrypted=False, filetype=MH_EXECUTE):
    """One thin armv7 slice, as old apps carry beside their arm64 one."""
    def seg(name, vmaddr, vmsize, fileoff, filesize, prot, sects=()):
        body = b"".join(struct.pack("<16s16sIIIIIIIII", s.encode(), name.encode(), a, z, o, 2, 0, 0, 0, 0, 0) for s, a, z, o in sects)
        return struct.pack("<II16sIIIIIIII", 0x1, 56 + len(body), name.encode(), vmaddr, vmsize, fileoff, filesize,
                           prot, prot, len(sects), 0) + body
    base = 0x4000 if filetype == MH_EXECUTE else 0
    cmds = [seg("__PAGEZERO", 0, 0x4000, 0, 0, 0)] if filetype == MH_EXECUTE else []
    cmds += [seg("__TEXT", base, PAGE, 0, PAGE, 5, [("__text", base + 0x1000, PAGE - 0x1000, 0x1000)]),
             seg("__LINKEDIT", base + PAGE, PAGE, PAGE, 0x100, 1),
             struct.pack("<IIIII", 0x21, 20, 0x1000, PAGE - 0x1000, 1 if encrypted else 0)]
    head = struct.pack("<IiIIIII", 0xFEEDFACE, 12, 9, filetype, len(cmds), sum(map(len, cmds)), 0x85) + b"".join(cmds)
    return head + b"\0" * (PAGE - len(head)) + b"\0" * 0x100


def mk_fat(slices):
    """A FAT_MAGIC file of thin slices, each page aligned."""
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
    """An Info.plist dict; an extra key set to None removes that key."""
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


def write(path, files, modes=None, method=zipfile.ZIP_DEFLATED, symlinks=None, made_by=3, stream=False, extra_entries=(), dir_modes=None):
    """Writes an IPA with a folder entry for every parent folder, like a real one. stream=True writes through an
    unseekable file, so every entry gets a data descriptor."""
    modes = modes or {}
    dir_modes = dir_modes or {}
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
            zi.external_attr = ((0o40000 | dir_modes.get(d, 0o755)) << 16) | 0x10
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


@case("bundle_phantom_exe", "a tweak resource .bundle whose Info.plist names an executable that isn't there (YTLite.bundle) is sealed as resources")
def c_phantom(p):
    f = base_files()
    f[APP + "Ghost.bundle/Info.plist"] = plistlib.dumps(info(BID + ".ghost", "Ghost", CFBundlePackageType="BNDL"))
    f[APP + "Ghost.bundle/strings.txt"] = b"hello"
    write(p, f)


TEXT_PLIST = b'{\n\t"CFBundleIdentifier" = "com.fastsign.syn.old";\n\tCFBundlePackageType = BNDL;\n\t"UIDeviceFamily" = (\n\t\t1,\n\t);\n}'


@case("bundle_text_plist", "a resource .bundle whose Info.plist is in the old text format (Pokemon GO's AdventureSyncResources) is sealed as resources")
def c_text_plist(p):
    f = base_files()
    f[APP + "Frameworks/K.framework/Info.plist"] = plistlib.dumps(info(BID + ".K", "K", CFBundlePackageType="FMWK"))
    f[APP + "Frameworks/K.framework/K"] = mk_macho(MH_DYLIB)
    for d in (APP, APP + "Frameworks/K.framework/"):
        f[d + "Old.bundle/Info.plist"] = TEXT_PLIST
        f[d + "Old.bundle/en.lproj/strings.txt"] = b"hello"
    write(p, f)


@case("bundle_text_plist_code", "the same with code inside, or an executable named: the fast signer leaves these to the classic one")
def c_text_plist_code(p):
    f = base_files()
    f[APP + "Old.bundle/Info.plist"] = TEXT_PLIST.replace(b"CFBundlePackageType = BNDL", b"CFBundleExecutable = Old")
    f[APP + "Old.bundle/Old"] = mk_macho(MH_DYLIB)
    write(p, f)


@case("bundle_text_plist_loose", "the same with code nobody names")
def c_text_plist_loose(p):
    f = base_files()
    f[APP + "Old.bundle/Info.plist"] = TEXT_PLIST
    f[APP + "Old.bundle/tool"] = mk_macho(MH_DYLIB)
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


@case("short_signature", "a tweak with room for a signature that its load command doesn't mention, in one slice and in all of a file")
def c_short(p):
    f = base_files()
    short = dict(dylib_id="@rpath/short.dylib", linkedit=0x5000, signed=True, claimed=0x570)
    f[APP + "Short.dylib"] = mk_fat([mk_macho(MH_DYLIB, **short), mk_macho(MH_DYLIB, sub=SUB_E, **{**short, "claimed": None})])
    f[APP + "Thin.dylib"] = mk_macho(MH_DYLIB, **{**short, "linkedit": 0x20000})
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


@case("names_colon", "a colon in the name of a tweak, a resource bundle and a picture (MyFitnessPal, Gizmo) is an ordinary character")
def c_colon(p):
    f = base_files()
    f[APP + "Tg:Tweak.dylib"] = mk_macho(MH_DYLIB, dylib_id="@executable_path/Tg:Tweak.dylib")
    f[APP + "Frameworks/K.framework/Info.plist"] = plistlib.dumps(info(BID + ".K", "K", CFBundlePackageType="FMWK"))
    f[APP + "Frameworks/K.framework/K"] = mk_macho(MH_DYLIB)
    f[APP + "Frameworks/K.framework/com.x:shared.bundle/Contents/Resources/en.lproj/Localizable.strings"] = b'"a" = "b";'
    f[APP + "C:/art: one.jpg"] = b"picture"
    write(p, f)


@case("names_cp437", "a non-ASCII name stored without the UTF-8 flag (CP437 per the spec)")
def c_cp437(p):
    write(p, base_files())
    # Rename PkgInfo in place to a same-length raw UTF-8 name, leaving flag 0x800 clear.
    with open(p, "rb") as f:
        data = f.read()
    old = (APP + "PkgInfo").encode()
    new = (APP + "Pkénfo").encode("utf-8")
    assert len(new) == len(old)
    with open(p, "wb") as f:
        f.write(data.replace(old, new))


def raw_entry(name, data):
    zi = zipfile.ZipInfo(name, (2024, 1, 1, 0, 0, 0))
    zi.create_system = 3
    zi.external_attr = 0o100644 << 16
    return zi, data


@case("duplicates", "the same entry name twice with different content (readers disagree on which one wins)")
def c_dup(p):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")   # zipfile warns about the duplicate name
        write(p, base_files(), extra_entries=[raw_entry(APP + "dup.txt", b"first"), raw_entry(APP + "dup.txt", b"second")])


def object_file(cpu=CPU_ARM64):
    """A Mach-O header no process on an iPhone loads: MH_OBJECT, no __LINKEDIT."""
    seg = seg64("", 0, 0x40, 104, 0x40)
    return struct.pack("<IiIIIIII", 0xFEEDFACF, cpu, 0, 1, 1, len(seg), 0, 0) + seg + PATTERN[:0x40]


@case("loose_object", "a leftover .o file, a fat one, and a Mach-O for a GPU are resources, not code to sign")
def c_object(p):
    f = base_files()
    f[APP + "left.o"] = object_file()
    f[APP + "Resources/both.o"] = mk_fat([object_file(), object_file()])
    gpu = bytearray(mk_macho(MH_EXECUTE))
    gpu[4:8] = struct.pack("<I", 0x01000013)
    f[APP + "Resources/shader"] = bytes(gpu)
    write(p, f)


@case("dup_same", "the same file twice, byte for byte: harmless, kept once")
def c_dup_same(p):
    f = base_files()
    f[APP + "dup.txt"] = b"same " * 50
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        write(p, f, extra_entries=[raw_entry(APP + "dup.txt", b"same " * 50)])


@case("fw_no_code", "frameworks that can't load: a fat static library, a thin one, one whose executable is missing")
def c_fw_no_code(p):
    f = base_files()
    ar = b"!<arch>\n" + b"x" * 4000
    for name, exe in (("FatLib", struct.pack(">II5I5I", 0xCAFEBABE, 2, CPU_ARM64, 0, 0x4000, len(ar), 14, 7 | 0x1000000, 3, 0x8000, len(ar), 14)),
                      ("ThinLib", ar), ("Gone", None)):
        d = APP + "Frameworks/%s.framework/" % name
        f[d + "Info.plist"] = plistlib.dumps(info("com.x." + name, name, CFBundlePackageType="FMWK"))
        f[d + "note.txt"] = b"resource"
        if exe:
            f[d + name] = exe if exe is ar else exe.ljust(0x4000, b"\0") + ar.ljust(0x4000, b"\0") + ar
    write(p, f)


@case("old_profile", "an extension that brought the provisioning profile of whoever signed it last")
def c_old_profile(p):
    f = base_files()
    for name in ("Old", "None"):
        d = APP + "PlugIns/%s.appex/" % name
        f[d + "Info.plist"] = plistlib.dumps(info(BID + "." + name, name, CFBundlePackageType="XPC!"))
        f[d + name] = mk_macho(MH_EXECUTE)
    f[APP + "PlugIns/Old.appex/embedded.mobileprovision"] = b"someone else's profile"
    write(p, f)


@case("plist_link", "an extension whose Info.plist is a link to a file with another name")
def c_plist_link(p):
    f = base_files()
    d = APP + "PlugIns/E.appex/"
    f[d + "E-Info.plist"] = plistlib.dumps(info(BID + ".E", "E", CFBundlePackageType="XPC!"))
    f[d + "E"] = mk_macho(MH_EXECUTE)
    write(p, f, symlinks={d + "Info.plist": "E-Info.plist"})


@case("old_signature", "files of an old signature that iOS never counts as part of an app, at every place that has a seal")
def c_old_signature(p):
    f = base_files()
    code = {"": None, "Frameworks/K.framework/": "K", "PlugIns/E.appex/": "E", "Resources/Code.bundle/": "Code"}
    links = {}
    for at, name in code.items():
        d = APP + at
        if name:
            kind = {"K": "FMWK", "E": "XPC!", "Code": "BNDL"}[name]
            f[d + "Info.plist"] = plistlib.dumps(info(BID + "." + name, name, CFBundlePackageType=kind))
            f[d + name] = mk_macho(MH_EXECUTE if name == "E" else MH_DYLIB)
        f[d + "_CodeSignature/CodeResources"] = b"old seal"
        f[d + "_CodeSignature/ResourceRules"] = b"old rules"
        f[d + "_CodeSignature/deep/CodeDirectory"] = b"old"
        f[d + "_MASReceipt/receipt"] = b"receipt"
    f[APP + "_CodeSignature/CodeSignature"] = PATTERN * (3 * 1024 * 1024 // len(PATTERN))
    f[APP + "_CodeSignature/tool"] = mk_macho(MH_EXECUTE)
    links[APP + "CodeResources"] = "_CodeSignature/CodeResources"
    links[APP + "Frameworks/K.framework/CodeResources"] = "nowhere"
    f[APP + "PlugIns/E.appex/CodeResources"] = b"old"
    f[APP + "Resources/Code.bundle/CodeResources"] = b"old"
    # Resources all the same: only the top of a bundle with a seal counts.
    f[APP + "Data/CodeResources"] = b"data"
    f[APP + "Resources/Plain.bundle/CodeResources"] = b"data"
    f[APP + "Resources/Plain.bundle/_CodeSignature/CodeResources"] = b"data"
    write(p, f, symlinks=links)


@case("watch_broken", "a Watch app that can't be read, which is left out anyway")
def c_watch_broken(p):
    f = base_files()
    f[APP + "Watch/W.app/Info.plist"] = b"not a plist"
    f[APP + "Watch/W.app/W"] = mk_macho(MH_EXECUTE)
    write(p, f)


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
    i = data.find(b"PK\x01\x02")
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


@case("encrypted_half", "the armv7 slices still encrypted and the arm64 ones not, as many decrypting tools leave old apps")
def c_enchalf(p):
    f = base_files()
    f[APP + "Syn"] = mk_fat([mk_macho32(encrypted=True), mk_macho(MH_EXECUTE)])
    ap = APP + "PlugIns/Share.appex/"
    f[ap + "Info.plist"] = plistlib.dumps(info(BID + ".share", "Share", CFBundlePackageType="XPC!", NSExtension={"NSExtensionPointIdentifier": "com.apple.share-services"}))
    f[ap + "Share"] = mk_fat([mk_macho32(encrypted=True), mk_macho(MH_EXECUTE)])
    write(p, f)


@case("encrypted_app", "the app's own executable and a framework still encrypted")
def c_encapp(p):
    f = base_files()
    f[APP + "Syn"] = mk_macho(MH_EXECUTE, encrypted=True)
    f[APP + "Frameworks/Kit.framework/Info.plist"] = plistlib.dumps(info(BID + ".kit", "Kit", CFBundlePackageType="FMWK"))
    f[APP + "Frameworks/Kit.framework/Kit"] = mk_macho(MH_DYLIB, dylib_id="@rpath/Kit.framework/Kit", encrypted=True)
    write(p, f)


@case("symlink_abs", "a symlink with an absolute target (/etc/passwd) must be refused, naming the entry")
def c_symabs(p):
    write(p, base_files(), symlinks={APP + "Resources/evil": "/etc/passwd"})


@case("symlink_escape", "a symlink whose relative target climbs out of the .app must be refused, naming the entry")
def c_symesc(p):
    write(p, base_files(), symlinks={APP + "Resources/evil": "../../../outside.txt"})


@case("zipslip_dotdot", "an entry named Payload/Syn.app/../../../fs-zipslip.txt (zip slip) must be refused, naming it; nothing lands outside")
def c_slip(p):
    write(p, base_files(), extra_entries=[raw_entry("Payload/Syn.app/../../../fs-zipslip.txt", b"slip")])


@case("zipslip_abs", "an entry with an absolute name (/tmp/fs-zipslip-abs.txt) is never written anywhere")
def c_slipabs(p):
    write(p, base_files(), extra_entries=[raw_entry("/tmp/fs-zipslip-abs.txt", b"slip")])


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


def fw_plist(name, bid):
    return plistlib.dumps(info(bid, name, CFBundlePackageType="FMWK"))


SUBSTRATE_JB = "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"


def tweak_files(tweak_loads=(), substrate=True, exe_rpaths=("@executable_path/Frameworks",)):
    f = base_files()
    f[APP + "Syn"] = mk_macho(MH_EXECUTE, loads=["@rpath/Foo", "@executable_path/Tweak.dylib", "/usr/lib/libSystem.B.dylib"], rpaths=list(exe_rpaths))
    f[APP + "Tweak.dylib"] = mk_macho(MH_DYLIB, dylib_id="/Library/MobileSubstrate/DynamicLibraries/Tweak.dylib", loads=list(tweak_loads))
    if substrate:
        fw = APP + "Frameworks/CydiaSubstrate.framework/"
        f[fw + "Info.plist"] = fw_plist("CydiaSubstrate", "com.fastsign.syn.substrate")
        f[fw + "CydiaSubstrate"] = mk_macho(MH_DYLIB, dylib_id="@rpath/CydiaSubstrate.framework/CydiaSubstrate")
    return f


@case("tweak_jb_path", "a tweak dylib loads CydiaSubstrate by its jailbreak path (/Library/Frameworks/...) while the IPA bundles it")
def c_tweak_jb(p):
    write(p, tweak_files([SUBSTRATE_JB, "/usr/lib/libobjc.A.dylib"]))


@case("tweak_missing_substrate", "a tweak dylib needs CydiaSubstrate at its jailbreak path and the IPA doesn't carry it (instagram-pp's RocketLoader)")
def c_tweak_missing(p):
    write(p, tweak_files([SUBSTRATE_JB], substrate=False))


@case("tweak_missing_jblib", "a tweak dylib needs CydiaSubstrate and librocketbootstrap, the IPA carries neither (ElleKit covers only Substrate)")
def c_tweak_missing_jb(p):
    write(p, tweak_files([SUBSTRATE_JB, "/usr/lib/librocketbootstrap.dylib"], substrate=False))


@case("tweak_old_substrate", "the IPA bundles the original Cydia Substrate (absolute install name), which closes apps on iOS 26")
def c_tweak_old(p):
    f = tweak_files([SUBSTRATE_JB])
    f[APP + "Frameworks/CydiaSubstrate.framework/CydiaSubstrate"] = mk_macho(MH_DYLIB, dylib_id=SUBSTRATE_JB)
    write(p, f)


@case("tweak_arm64e_old", "a fat tweak dylib with an arm64e.old slice (cpusubtype 2, no pointer-auth ABI bit)")
def c_tweak_e(p):
    f = tweak_files()
    f[APP + "Tweak.dylib"] = mk_fat([mk_macho(MH_DYLIB, dylib_id="@rpath/Tweak.dylib"), mk_macho(MH_DYLIB, sub=SUB_E, dylib_id="@rpath/Tweak.dylib")])
    write(p, f)


@case("tweak_no_rpath", "the main executable loads @rpath/Foo from Frameworks but has no LC_RPATH")
def c_tweak_rpath(p):
    write(p, tweak_files(exe_rpaths=()))


@case("readonly_dirs", "a 0555 framework folder holding a 0555 binary and a 0444 Info.plist: signing must write into it")
def c_rodirs(p):
    f = base_files()
    fw = APP + "Frameworks/RO.framework/"
    f[fw + "Info.plist"] = fw_plist("RO", BID + ".ro")
    f[fw + "RO"] = mk_macho(MH_DYLIB, dylib_id="@rpath/RO.framework/RO")
    write(p, f, modes={fw + "RO": 0o555, fw + "Info.plist": 0o444}, dir_modes={fw: 0o555, APP + "Frameworks/": 0o555})


@case("empty_exec", "a framework whose binary is 0 bytes and one whose 'binary' is a shell script (zsign refuses; Swift removes them first)")
def c_emptyexec(p):
    f = base_files()
    z = APP + "Frameworks/Zero.framework/"
    f[z + "Info.plist"] = fw_plist("Zero", BID + ".zero")
    f[z + "Zero"] = b""
    s = APP + "Frameworks/Script.framework/"
    f[s + "Info.plist"] = fw_plist("Script", BID + ".script")
    f[s + "Script"] = b"#!/bin/sh\necho not a binary\n"
    write(p, f)


@case("mixed_sig_dsym", "a fat dylib with one old-signed and one unsigned slice, and a .dSYM bundle with an MH_DSYM file")
def c_mixed(p):
    f = base_files()
    f[APP + "Frameworks/mixed.dylib"] = mk_fat([mk_macho(MH_DYLIB, dylib_id="@rpath/mixed.dylib", signed=True),
                                               mk_macho(MH_DYLIB, sub=SUB_E, dylib_id="@rpath/mixed.dylib")])
    d = APP + "Syn.app.dSYM/Contents/"
    f[d + "Info.plist"] = plistlib.dumps({"CFBundleIdentifier": "com.apple.xcode.dsym.com.fastsign.syn", "CFBundlePackageType": "dSYM"})
    f[d + "Resources/DWARF/Syn"] = mk_macho(MH_DSYM)
    write(p, f)


@case("nested_no_plist", "an appex and a Watch app without Info.plist")
def c_noplist(p):
    f = base_files()
    f[APP + "PlugIns/Broken.appex/Broken"] = mk_macho(MH_EXECUTE)
    f[APP + "Watch/W.app/W"] = mk_macho(MH_EXECUTE)
    write(p, f)


UNI_APP = "Payload/My App & 中文 العربية 😀.app/"


@case("unicode_app", "app folder and executable with spaces, CJK, Arabic, emoji and '&', a framework with a space, multi-line plist strings")
def c_uni(p):
    exe = "My App & 中文"
    f = {
        UNI_APP + "Info.plist": plistlib.dumps(info(BID, exe, CFBundleDisplayName="Tom & Jerry <中文> 😀",
                                                    NSCameraUsageDescription="Line one\nLine two & \"three\"\n\tTabbed")),
        UNI_APP + exe: mk_macho(MH_EXECUTE, loads=["@rpath/Space Kit.framework/Space Kit"], rpaths=["@executable_path/Frameworks"]),
        UNI_APP + "Frameworks/Space Kit.framework/Info.plist": fw_plist("Space Kit", BID + ".space"),
        UNI_APP + "Frameworks/Space Kit.framework/Space Kit": mk_macho(MH_DYLIB, dylib_id="@rpath/Space Kit.framework/Space Kit"),
        UNI_APP + "Resources/Ünïcödé & spaces 😀.txt": "hello".encode(),
        UNI_APP + "PkgInfo": b"APPL????",
    }
    write(p, f)


ESCAPE_GROUP = "FSTEST.a&b <c> \"d\" 'e' &amp;"


@case("ent_escape", "zsign #419: entitlement strings with & < > \" ' and a literal '&amp;' survive zsign's plist reader and writer, XML and DER")
def c_ent_escape(p):
    write(p, base_files())
    with open(p[:-4] + ".entitlements.plist", "wb") as f:
        plistlib.dump({"keychain-access-groups": [ESCAPE_GROUP], "get-task-allow": False}, f)


def review(p, kind, path='Resources/Kit.bundle/'):
    f = base_files()
    links = {}
    d = APP + path
    if path.startswith("Frameworks/Host.framework/"):
        f[APP+"Frameworks/Host.framework/Info.plist"] = fw_plist("Host",BID+".Host")
        f[APP+"Frameworks/Host.framework/Host"] = mk_macho(MH_DYLIB,dylib_id="@rpath/Host.framework/Host")
    meta = info(BID+".Kit","Kit",CFBundlePackageType="BNDL" if path.endswith(".bundle/") else "FMWK" if path.endswith(".framework/") else "XPC!")
    f[d+"sentinel.txt"] = b"keep me"
    code = mk_macho(MH_BUNDLE if path.endswith(".bundle/") else MH_DYLIB if path.endswith(".framework/") else MH_EXECUTE,encrypted=kind=="encrypted")
    if kind=="empty": meta["CFBundleExecutable"]=""
    elif kind=="nokey": meta.pop("CFBundleExecutable")
    elif kind=="zero": f[d+"Kit"]=b""
    elif kind=="text": f[d+"Kit"]=b"token data"
    elif kind=="directory": f[d+"Kit/image.png"]=b"image"
    elif kind=="symlink":
        f[d+"Real"]=code
        links[d+"Kit"]="Real"
    elif kind=="casename": f[d+"kit"]=code
    elif kind=="subdir":
        meta["CFBundleExecutable"]="Binaries/Kit"
        f[d+"Binaries/Kit"]=code
    elif kind=="noid":
        meta.pop("CFBundleIdentifier")
        f[d+"Kit"]=code
    elif kind=="noidresource":
        meta.pop("CFBundleIdentifier")
        meta.pop("CFBundleExecutable")
    elif kind=="malformed": pass
    elif kind=="missing": pass
    elif kind=="noplist": pass
    else: f[d+"Kit"]=code
    if kind!="noplist":
        f[d+"Info.plist"] = b"not a plist" if kind=="malformed" else plistlib.dumps(meta,fmt=plistlib.FMT_BINARY if kind=="binary" else plistlib.FMT_XML)
    write(p,f,symlinks=links)
for stem,folder,options in [
 ("bun","Resources/Kit.bundle/","empty nokey zero text directory missing symlink casename subdir noid noidresource binary malformed encrypted"),
 ("fw","Frameworks/Kit.framework/","empty nokey missing noidresource noplist symlink casename subdir malformed"),
 ("ext","PlugIns/Kit.appex/","missing zero empty encrypted"),
 ("nested","Frameworks/Host.framework/Kit.bundle/","empty missing binary"),
 ("xpc","XPCServices/Kit.xpc/","encrypted")]:
    for kind in options.split():
        case("rev_"+stem+"_"+kind,folder+kind)(lambda p,k=kind,d=folder:review(p,k,d))
@case("rev_ds","resource ending in .DS_Store")
def review_ds(p):
    write(p,{**base_files(),APP+"Resources/Copy.DS_Store":b"hi"})
@case("rev_watch","loose binary under _WatchKitStub")
def review_watch(p):
    write(p,{**base_files(),APP+"_WatchKitStub/WK":mk_macho()})
@case("rev_hidden","loose binary with dSYM in name")
def review_hidden(p):
    write(p,{**base_files(),APP+"Frameworks/A.dSYMhelper.dylib":mk_macho(MH_DYLIB)})
@case("rev_pkg","symlink PkgInfo")
def review_pkg(p):
    f=base_files()
    f[APP+"RealPkg"]=f.pop(APP+"PkgInfo")
    write(p,f,symlinks={APP+"PkgInfo":"RealPkg"})

@case("rev_dotted","dotted main executable lacks rpath")
def review_dotted(p):
    f=tweak_files(exe_rpaths=())
    f[APP+"Syn.Pro"]=f.pop(APP+"Syn")
    f[APP+"Info.plist"]=plistlib.dumps(info(BID,"Syn.Pro"))
    write(p,f)
@case("rev_dottedjb","dotted main executable depends on missing jailbreak library")
def review_dottedjb(p):
    f=tweak_files([SUBSTRATE_JB, "/usr/lib/librocketbootstrap.dylib"], substrate=False)
    f[APP+"Syn.Pro"]=f.pop(APP+"Syn")
    f[APP+"Info.plist"]=plistlib.dumps(info(BID,"Syn.Pro"))
    write(p,f)
@case("rev_encrypted_nested","encrypted code inside an otherwise working extension")
def review_encrypted_nested(p):
    f=base_files()
    d=APP+"PlugIns/Share.appex/"
    f[d+"Info.plist"]=plistlib.dumps(info(BID+".Share","Share",CFBundlePackageType="XPC!"))
    f[d+"Share"]=mk_macho()
    f[d+"Kit.bundle/Info.plist"]=plistlib.dumps(info(BID+".Kit","Kit",CFBundlePackageType="BNDL"))
    f[d+"Kit.bundle/Kit"]=mk_macho(MH_BUNDLE,encrypted=True)
    write(p,f)
@case("rev_java","Java resource with class magic and matching executable key")
def review_java(p):
    f=base_files()
    d=APP+"Kit.bundle/"
    f[d+"Info.plist"]=plistlib.dumps(info(BID+".Kit","Kit.class",CFBundlePackageType="BNDL"))
    f[d+"Kit.class"]=b"\xca\xfe\xba\xbe\x00\x00\x00\x34"+bytes(100)
    write(p,f)

def review_encoding(p,mode):
    f=base_files()
    d=APP+"Kit.bundle/"
    exe="Kit😀" if "emoji" in mode else "Kit"
    f[d+exe]=mk_macho(MH_BUNDLE)
    value=plistlib.dumps(info(BID+".Kit",exe,CFBundlePackageType="BNDL"),fmt=plistlib.FMT_BINARY if mode.startswith("bin") else plistlib.FMT_XML)
    if mode=="utf16": value=value.decode("utf8").replace("UTF-8","UTF-16").encode("utf16")
    if mode=="bom": value=b"\xef\xbb\xbf"+value
    if mode=="comment": value=value.replace(b"<dict>",b"<dict>\n<!-- contents -->")
    f[d+"Info.plist"]=value
    write(p,f)
for encoding in ["binemoji","xmlemoji","utf16","bom","comment"]:
    case("rev_enc_"+encoding,encoding)(lambda p,k=encoding: review_encoding(p,k))

def c_big(p):
    """4.4 GB of zeros, deflated (the IPA is small, the unpacked file needs zip64 by size)."""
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
    if len(sys.argv) < 2:
        sys.exit(__doc__)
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
