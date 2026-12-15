"""survey.py IPA [--json OUT]: what is inside an IPA, read straight from the zip (nothing extracted).

Zip level: entry count, methods, flags (data descriptor, encryption, UTF-8), symlinks, modes, zip64, duplicates,
entries outside Payload/, NFD names, names zsign would trim. App level: every nested bundle (by suffix and by
Info.plist), every Mach-O by magic (and where it lives), fat/arm64/arm64e, unsigned and encrypted Mach-Os,
non-Mach-O files that zsign's magic test would pick up (FAT_CIGAM, e.g. Java classes), 0-byte files, missing
Info.plist keys in nested bundles, _CodeSignature/SC_Info/.dSYM present, total uncompressed size.
Run with python3 -I.
"""
import collections
import json
import os
import plistlib
import stat
import struct
import sys
import unicodedata
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import macho  # noqa: E402

BUNDLE_SUFFIXES = (".app", ".appex", ".framework", ".bundle", ".xpc", ".xctest", ".appexpt", ".dext", ".systemextension")
ZSIGN_BUNDLES = (".app", ".appex", ".framework", ".xctest")


def mode_of(zi):
    return (zi.external_attr >> 16) if zi.create_system == 3 else None


def survey(path):
    z = zipfile.ZipFile(path)
    infos = z.infolist()
    r = collections.OrderedDict()
    r["ipa"] = os.path.basename(path)
    r["ipa_bytes"] = os.path.getsize(path)
    r["entries"] = len(infos)
    r["uncompressed_bytes"] = sum(i.file_size for i in infos)
    r["largest_entry_bytes"] = max((i.file_size for i in infos), default=0)
    r["methods"] = dict(collections.Counter(str(i.compress_type) for i in infos))
    r["data_descriptor_entries"] = sum(1 for i in infos if i.flag_bits & 0x8)
    r["encrypted_entries"] = sum(1 for i in infos if i.flag_bits & 0x1)
    r["utf8_flag_entries"] = sum(1 for i in infos if i.flag_bits & 0x800)
    r["non_ascii_names"] = sum(1 for i in infos if any(ord(c) > 127 for c in i.filename))
    r["nfd_not_nfc_names"] = [i.filename for i in infos if unicodedata.normalize("NFC", i.filename) != i.filename][:5]
    r["made_by"] = dict(collections.Counter(i.create_system for i in infos))
    r["directory_entries"] = sum(1 for i in infos if i.filename.endswith("/"))
    names = [i.filename for i in infos]
    dup = [n for n, c in collections.Counter(names).items() if c > 1]
    r["duplicate_names"] = dup[:5]
    r["outside_payload"] = [n for n in names if not n.startswith("Payload/")][:10]
    r["names_zsign_trims"] = [n for n in names if n != n.strip()][:5]
    r["zip64_needed"] = r["ipa_bytes"] >= 0xFFFFFFFF or len(infos) >= 0xFFFF or r["largest_entry_bytes"] >= 0xFFFFFFFF
    symlinks = []
    modes = collections.Counter()
    for i in infos:
        m = mode_of(i)
        if m is not None:
            if stat.S_ISLNK(m):
                symlinks.append((i.filename, z.read(i).decode("utf-8", "replace")))
            elif not i.filename.endswith("/"):
                modes[oct(m & 0o777)] += 1
    r["symlinks"] = symlinks[:20]
    r["symlink_count"] = len(symlinks)
    r["file_modes"] = dict(modes)

    apps = sorted({n.split("/")[1] for n in names if n.startswith("Payload/") and len(n.split("/")) > 2 and n.split("/")[1].endswith(".app")})
    r["apps_in_payload"] = apps
    if not apps:
        return r
    pre = "Payload/" + apps[0] + "/"
    files = {i.filename[len(pre):]: i for i in infos if i.filename.startswith(pre) and not i.filename.endswith("/")}
    dirs = set()
    for f in files:
        parts = f.split("/")
        for k in range(1, len(parts)):
            dirs.add("/".join(parts[:k]))
    bundles = sorted(d for d in dirs if d.endswith(BUNDLE_SUFFIXES))
    r["bundles"] = {}
    bundle_info = {"": None}
    for b in [""] + bundles:
        ip = (b + "/Info.plist") if b else "Info.plist"
        entry = {"zsign_signs_as_bundle": (b == "" or b.endswith(ZSIGN_BUNDLES))}
        if ip in files:
            try:
                info = plistlib.loads(z.read(files[ip]))
                bundle_info[b] = info
                for k in ("CFBundleIdentifier", "CFBundleExecutable", "CFBundleVersion", "CFBundleShortVersionString", "CFBundleName", "CFBundlePackageType", "MinimumOSVersion"):
                    if k not in info:
                        entry.setdefault("missing", []).append(k)
                exe = info.get("CFBundleExecutable")
                entry["id"] = info.get("CFBundleIdentifier")
                entry["exe"] = exe
                if exe and ((b + "/" + exe) if b else exe) not in files:
                    entry["exe_missing"] = True
                ext = info.get("NSExtension") or {}
                pt = ext.get("NSExtensionPointIdentifier") or (info.get("EXAppExtensionAttributes") or {}).get("EXExtensionPointIdentifier")
                if pt:
                    entry["point"] = pt
                with open(os.devnull, "wb"):
                    pass
                entry["plist_format"] = "binary" if z.read(files[ip])[:6] == b"bplist" else "xml"
            except Exception as e:  # noqa: BLE001
                entry["plist_error"] = str(e)[:80]
        else:
            entry["no_info_plist"] = True
        if (b + "/_CodeSignature/CodeResources") in files or (not b and "_CodeSignature/CodeResources" in files):
            entry["had_codesignature"] = True
        r["bundles"][b or "/"] = entry

    bundle_exes = {}
    for b, info in bundle_info.items():
        if info and info.get("CFBundleExecutable"):
            bundle_exes[(b + "/" if b else "") + info["CFBundleExecutable"]] = b or "/"

    machos = []
    fake = []
    zero = []
    oddities = collections.Counter()
    for f, i in sorted(files.items()):
        if i.file_size == 0:
            zero.append(f)
            continue
        try:
            with z.open(i) as fh:
                head = fh.read(4)
        except Exception as e:  # noqa: BLE001
            oddities["unreadable:" + str(e)[:40]] += 1
            continue
        kind = macho.magic_kind(head)
        zs = macho.zsign_thinks_macho(head)
        if not kind and not zs:
            continue
        data = z.read(i)
        rec = {"path": f, "size": i.file_size, "kind": kind, "zsign_detects": zs}
        try:
            sl = [macho.Slice(data, o, s) for o, s in macho.slices(data)]
            rec["archs"] = [s.arch for s in sl]
            rec["filetype"] = sl[0].filetype
            rec["signed"] = all(s.cs for s in sl)
            rec["encrypted"] = any(s.encrypted for s in sl)
            rec["bundle_exe"] = bundle_exes.get(f)
            rec["ext"] = os.path.splitext(f)[1]
            rec["mode"] = oct(mode_of(i) & 0o777) if mode_of(i) is not None else None
            rec["text_vmsizes"] = sorted({s.text_vmsize for s in sl})
            free = []
            for s in sl:
                hdr = 32 if s.is64 else 28
                if s.first_section_off:
                    free.append(s.first_section_off - hdr - s.sizeofcmds)
            rec["lc_free"] = min(free) if free else None
            machos.append(rec)
        except macho.MachOError as e:
            fake.append({"path": f, "size": i.file_size, "head": head.hex(), "zsign_detects": zs, "error": str(e)})
    r["machos"] = len(machos)
    r["machos_by_kind"] = dict(collections.Counter(m["kind"] for m in machos))
    r["machos_archs"] = dict(collections.Counter("+".join(m["archs"]) for m in machos))
    r["machos_unsigned"] = [m["path"] for m in machos if not m["signed"]][:20]
    r["machos_encrypted"] = [m["path"] for m in machos if m["encrypted"]][:20]
    r["machos_not_detected_by_zsign"] = [m["path"] for m in machos if not m["zsign_detects"]]
    r["machos_extensionless_loose"] = [m["path"] for m in machos if not m["bundle_exe"] and m["ext"] == ""][:20]
    r["machos_outside_bundle_exe"] = [m["path"] for m in machos if not m["bundle_exe"]][:40]
    r["machos_in_non_signed_bundles"] = [m["path"] for m in machos if any(seg.endswith((".bundle", ".xpc", ".appexpt")) for seg in m["path"].split("/")[:-1])][:20]
    r["machos_in_resources_like"] = [m["path"] for m in machos if "/" in m["path"] and not any(seg.endswith(BUNDLE_SUFFIXES) for seg in m["path"].split("/")[:-1]) and not m["path"].startswith(("Frameworks/", "PlugIns/", "Extensions/"))][:20]
    r["machos_exec_types"] = dict(collections.Counter(m["filetype"] for m in machos))
    r["macho_execute_not_bundle_exe"] = [m["path"] for m in machos if m["filetype"] == macho.MH_EXECUTE and not m["bundle_exe"]][:20]
    r["macho_modes"] = dict(collections.Counter(str(m["mode"]) for m in machos))
    r["fat_text_vmsize_differs"] = [m["path"] for m in machos if len(m["text_vmsizes"]) > 1][:20]
    r["lc_free_lt_16"] = [m["path"] for m in machos if m["lc_free"] is not None and m["lc_free"] < 16 and not m["signed"]][:10]
    r["non_macho_with_macho_magic"] = fake[:20]
    r["zero_byte_files"] = zero[:20]
    r["zero_byte_count"] = len(zero)
    r["dsym"] = sorted({f.split(".dSYM")[0] + ".dSYM" for f in files if ".dSYM" in f})[:5]
    r["sc_info"] = [f for f in files if "SC_Info" in f][:5]
    r["watch"] = sorted({f.split("/")[0] for f in files if f.startswith(("Watch/", "WatchKit", "com.apple.WatchPlaceholder"))})
    r["appclips"] = sorted({"/".join(f.split("/")[:2]) for f in files if f.startswith("AppClips/")})
    r["top_level_dirs"] = sorted({f.split("/")[0] for f in files if "/" in f})
    r["tweak_hints"] = sorted({f for f in files if any(k in f.lower() for k in ("substrate", "ellekit", "orion", "cephei", "libhooker", "substitute"))})[:10]
    r["dylib_files"] = sum(1 for f in files if f.endswith(".dylib"))
    r["oddities"] = dict(oddities)
    return r


if __name__ == "__main__":
    res = survey(sys.argv[1])
    out = json.dumps(res, indent=1, ensure_ascii=False)
    if "--json" in sys.argv:
        open(sys.argv[sys.argv.index("--json") + 1], "w").write(out)
    else:
        print(out)
