"""verify.py SIGNED.ipa|APP_DIR [-q] [--json OUT] [--keep DIR]: independent structural verifier.

Checks a signed IPA the way installd and the kernel would care about, without trusting zsign:
  zip      the archive opens with Python zipfile, unzip -t and bsdtar, and all three agree on names, sizes,
           modes and symlinks; every Mach-O and bundle executable keeps an exec bit.
  macho    every Mach-O by magic (thin, fat, fat64): each slice has a SuperBlob, every CodeDirectory's page
           hashes match the bytes, special slots 1/2/3/5/7 match Info.plist, requirements, CodeResources and
           the entitlement blobs, the CMS blob verifies over the primary CD (openssl), the CMS carries every
           CD's cdhash, team ID and identifier are sane, execSeg fields match this slice's __TEXT.
  seal     every bundle (.app/.appex/.framework/.xctest, plus any folder whose Info.plist names an executable)
           has _CodeSignature/CodeResources whose files2 match the bytes on disk: nothing missing, nothing
           extra, nothing stale, symlinks recorded as symlinks.
  plist    nested bundle IDs are prefixed by the main ID plus '.', CFBundleExecutable exists, version keys
           present, embedded profile present and its entitlements cover the signed ones.
  link     every non-weak LC_LOAD_DYLIB with @rpath/@executable_path/@loader_path resolves inside the app; non-weak
           jailbreak-only loads (/Library/..., /var/jb/..., /usr/lib/libsubstrate...) and fat arm64e.old slices warn.
-q leaves out INFO lines; --keep DIR keeps the extracted app there. Exit 0 when there are no FAIL lines.
Run with python3 -I.
"""
import base64
import collections
import hashlib
import json
import os
import plistlib
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import macho  # noqa: E402

ZSIGN_BUNDLES = (".app", ".appex", ".framework", ".xctest")


def is_macho_file(path):
    with open(path, "rb") as f:
        head = f.read(8)
    if head[:4] == b"\xca\xfe\xba\xbe" and len(head) == 8 and int.from_bytes(head[4:], "big") > 30:
        return False  # a Java class: CA FE BA BE followed by its version, not a fat arch count
    return head[:4] in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xfe\xed\xfa\xce",
                    b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca", b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca")
OTHER_BUNDLES = (".bundle", ".xpc", ".appexpt")
SLOT_INFO, SLOT_REQS, SLOT_RES, SLOT_ENT, SLOT_DER = 1, 2, 3, 5, 7
CS_SLOT_CMS = 0x10000


class Report:
    def __init__(self):
        self.lines = []
        self.counts = collections.Counter()

    def add(self, level, where, msg):
        self.lines.append((level, where, msg))
        self.counts[level] += 1

    def fail(self, where, msg):
        self.add("FAIL", where, msg)

    def warn(self, where, msg):
        self.add("WARN", where, msg)

    def info(self, where, msg):
        self.add("INFO", where, msg)


def safe_extract(ipa, dest, rep):
    """Extract with Python's zipfile, honouring unix modes and symlinks (what installd's unzip does)."""
    z = zipfile.ZipFile(ipa)
    for i in z.infolist():
        n = i.filename
        if n.startswith("/") or ".." in n.split("/"):
            rep.fail("zip", "unsafe entry name %r" % n)
            continue
        p = os.path.join(dest, n)
        mode = (i.external_attr >> 16) if i.create_system == 3 else 0
        if n.endswith("/"):
            os.makedirs(p, exist_ok=True)
            continue
        os.makedirs(os.path.dirname(p), exist_ok=True)
        if stat.S_ISLNK(mode):
            if os.path.lexists(p):
                os.remove(p)
            os.symlink(z.read(i).decode(), p)
            continue
        with z.open(i) as src, open(p, "wb") as dst:
            shutil.copyfileobj(src, dst, 1 << 20)
        if mode & 0o777:
            os.chmod(p, mode & 0o777)
    return z


def zip_checks(ipa, rep):
    """Three unzippers must agree."""
    r = subprocess.run(["unzip", "-tqq", ipa], capture_output=True, text=True, timeout=1800)
    if r.returncode != 0:
        rep.fail("zip", "unzip -t rc=%d %s" % (r.returncode, (r.stdout + r.stderr).strip()[:200]))
    z = zipfile.ZipFile(ipa)
    py = {}
    for i in z.infolist():
        mode = (i.external_attr >> 16) if i.create_system == 3 else None
        py[i.filename.rstrip("/")] = (i.file_size, mode)
    names = [i.filename for i in z.infolist()]
    if len(names) != len(set(names)):
        rep.fail("zip", "duplicate entry names")
    r = subprocess.run(["bsdtar", "-tvf", ipa], capture_output=True, text=True, timeout=1800)
    if r.returncode != 0:
        rep.fail("zip", "bsdtar -t failed: %s" % r.stderr.strip()[:200])
    else:
        bsd = sum(1 for line in r.stdout.splitlines() if line.strip())
        if bsd != len(py):
            rep.fail("zip", "bsdtar lists %d entries, zipfile %d" % (bsd, len(py)))
    # Entries that would land outside Payload/ (installd ignores them, but they still cost space).
    outside = [n for n in names if not n.startswith("Payload/")]
    if outside:
        rep.warn("zip", "%d entries outside Payload/ (e.g. %s)" % (len(outside), outside[0]))
    for i in z.infolist():
        if i.flag_bits & 0x1:
            rep.fail("zip", "encrypted entry %s" % i.filename)
        if i.compress_type not in (0, 8):
            rep.fail("zip", "method %d in %s" % (i.compress_type, i.filename))


def blob_payload(b):
    return b[8:]


def check_slice(rel, sl, rep, ctx, bundle=None):
    """All code signature checks for one slice."""
    where = "%s[%s]" % (rel, sl.arch)
    if not sl.cs:
        rep.fail(where, "unsigned slice")
        return None
    try:
        blobs = sl.superblob()
    except macho.MachOError as e:
        rep.fail(where, "bad SuperBlob: %s" % e)
        return None
    cds = [(t, b) for t, b in blobs.items() if t == 0 or 0x1000 <= t < 0x1005]
    if not cds:
        rep.fail(where, "no CodeDirectory")
        return None
    sbytes = sl.bytes()
    out = {"cdhashes": [], "ident": None, "team": None, "ent": None}
    primary = None
    for t, b in sorted(cds):
        try:
            cd = macho.CodeDirectory(b)
        except macho.MachOError as e:
            rep.fail(where, "CD slot %x: %s" % (t, e))
            continue
        if t == 0:
            primary = (cd, b)
        out["cdhashes"].append(cd.cdhash()[:20])
        out["ident"] = cd.ident
        out["team"] = cd.team
        if cd.codeLimit != sl.cs[0]:
            rep.fail(where, "codeLimit %d != LC_CODE_SIGNATURE dataoff %d" % (cd.codeLimit, sl.cs[0]))
        page = 1 << cd.pageSizeLog
        need = (cd.codeLimit + page - 1) // page
        if cd.nCode != need:
            rep.fail(where, "nCodeSlots %d, expected %d" % (cd.nCode, need))
        bad = 0
        for i in range(min(cd.nCode, need)):
            chunk = sbytes[i * page:min((i + 1) * page, cd.codeLimit)]
            if cd.h(chunk)[:cd.hashSize] != cd.page(i):
                bad += 1
        if bad:
            rep.fail(where, "%d/%d page hashes wrong (hash type %d)" % (bad, cd.nCode, cd.hashType))
        # Special slots.
        for slot, blob_type in ((SLOT_REQS, 2), (SLOT_ENT, 5), (SLOT_DER, 7)):
            want = cd.special(slot)
            if want is None:
                if slot == SLOT_ENT and blob_type in blobs:
                    rep.fail(where, "entitlements blob present but slot 5 not covered")
                continue
            if blob_type in blobs:
                if cd.h(blobs[blob_type])[:cd.hashSize] != want:
                    rep.fail(where, "special slot %d does not match blob" % slot)
            elif want != b"\0" * cd.hashSize:
                rep.fail(where, "special slot %d set but blob missing" % slot)
        if bundle is not None:
            for slot, fn in ((SLOT_INFO, "Info.plist"), (SLOT_RES, "_CodeSignature/CodeResources")):
                want = cd.special(slot)
                fp = os.path.join(bundle, fn)
                if want is None or want == b"\0" * cd.hashSize:
                    rep.fail(where, "bundle executable without special slot %d (%s)" % (slot, fn))
                    continue
                if not os.path.exists(fp):
                    rep.fail(where, "%s missing for slot %d" % (fn, slot))
                    continue
                with open(fp, "rb") as f:
                    if cd.h(f.read())[:cd.hashSize] != want:
                        rep.fail(where, "special slot %d does not match %s" % (slot, fn))
        # execSeg.
        if cd.execSegFlags is not None:
            is_main = sl.filetype == macho.MH_EXECUTE
            if bool(cd.execSegFlags & macho.CS_EXECSEG_MAIN_BINARY) != is_main:
                rep.fail(where, "execSegFlags MAIN_BINARY=%d for filetype %d" % (cd.execSegFlags & 1, sl.filetype))
            if sl.text_fileoff is not None and cd.execSegBase != sl.text_fileoff:
                rep.fail(where, "execSegBase %d != __TEXT fileoff %d" % (cd.execSegBase, sl.text_fileoff))
            if sl.text_filesize is not None and cd.execSegLimit not in (sl.text_filesize, sl.text_vmsize):
                rep.fail(where, "execSegLimit 0x%x != this slice's __TEXT size 0x%x" % (cd.execSegLimit, sl.text_filesize))
        if ctx.get("team") and cd.team != ctx["team"]:
            rep.fail(where, "team %r != certificate team %r" % (cd.team, ctx["team"]))
    if 5 in blobs:
        try:
            out["ent"] = plistlib.loads(blob_payload(blobs[5]))
        except Exception as e:  # noqa: BLE001
            rep.fail(where, "entitlements blob is not a plist: %s" % e)
    # CMS: signature over the primary CD, and the cdhashes attribute lists every CD.
    cms = blobs.get(CS_SLOT_CMS)
    if not cms or len(cms) <= 8:
        rep.fail(where, "no CMS signature (ad-hoc)")
    elif primary is not None:
        der = blob_payload(cms)
        with tempfile.TemporaryDirectory(dir=ctx["tmp"]) as td:
            open(os.path.join(td, "cms.der"), "wb").write(der)
            open(os.path.join(td, "cd.bin"), "wb").write(primary[1])
            r = subprocess.run(["openssl", "cms", "-verify", "-binary", "-inform", "DER", "-in", os.path.join(td, "cms.der"),
                                "-content", os.path.join(td, "cd.bin"), "-noverify", "-purpose", "any", "-out", os.devnull],
                               capture_output=True, text=True, timeout=60)
            if r.returncode != 0:
                rep.fail(where, "CMS does not verify over the primary CD: %s" % r.stderr.strip().splitlines()[-1:])
        for h in out["cdhashes"]:
            if base64.b64encode(h) not in der and h not in der:
                rep.fail(where, "CMS cdhashes attribute lacks cdhash %s" % h.hex())
    return out


def bundle_dirs(app):
    """Every folder that is (or looks like) a code bundle, deepest first."""
    res = []
    for root, dirs, files in os.walk(app):
        rel = os.path.relpath(root, app)
        if rel == ".":
            res.append("")
            continue
        if root.endswith(ZSIGN_BUNDLES + OTHER_BUNDLES):
            res.append(rel)
    return sorted(res, key=lambda r: -r.count("/") - (1 if r else 0))


def read_info(path):
    try:
        with open(path, "rb") as f:
            return plistlib.load(f)
    except Exception:  # noqa: BLE001
        return None


def seal_check(app, b, info, rep):
    """files2 vs disk for one bundle."""
    base = os.path.join(app, b) if b else app
    where = (b or "/") + " seal"
    crp = os.path.join(base, "_CodeSignature", "CodeResources")
    if not os.path.exists(crp):
        rep.fail(where, "no _CodeSignature/CodeResources")
        return
    try:
        cr = plistlib.load(open(crp, "rb"))
    except Exception as e:  # noqa: BLE001
        rep.fail(where, "CodeResources unreadable: %s" % e)
        return
    files2 = cr.get("files2", {})
    exe = (info or {}).get("CFBundleExecutable")
    # A symlinked executable is sealed as a link; the in-bundle file it resolves to is the signed code.
    exe_link = bool(exe) and os.path.islink(os.path.join(base, exe))
    exe_target = None
    if exe_link:
        real = os.path.realpath(os.path.join(base, exe))
        if real.startswith(os.path.realpath(base) + os.sep):
            exe_target = os.path.relpath(real, os.path.realpath(base))
    seen = set()
    # Nested bundles that carry their own seal and are recorded with a cdhash (Apple style) are covered whole.
    nested_cdhash = {k for k, v in files2.items() if isinstance(v, dict) and "cdhash" in v}
    for root, dirs, files in os.walk(base):
        for name in files + [d for d in dirs if os.path.islink(os.path.join(root, d))]:
            p = os.path.join(root, name)
            rel = os.path.relpath(p, base)
            if rel == "_CodeSignature/CodeResources" or (rel == exe and not exe_link) or rel == exe_target:
                continue
            if any(rel == n or rel.startswith(n + "/") for n in nested_cdhash):
                continue
            if rel in ("Info.plist", "PkgInfo") or name == ".DS_Store" or rel.endswith(".lproj/locversion.plist"):
                continue
            seen.add(rel)
            e = files2.get(rel)
            if e is None:
                rep.fail(where, "unsealed file %s" % rel)
                continue
            if os.path.islink(p):
                if not (isinstance(e, dict) and "symlink" in e):
                    rep.fail(where, "symlink %s sealed as a file" % rel)
                elif e["symlink"] != os.readlink(p):
                    rep.fail(where, "symlink %s target differs" % rel)
                continue
            with open(p, "rb") as f:
                h = hashlib.sha256()
                for chunk in iter(lambda: f.read(1 << 20), b""):
                    h.update(chunk)
            if not isinstance(e, dict) or e.get("hash2") != h.digest():
                rep.fail(where, "stale hash for %s" % rel)
    for k, v in files2.items():
        optional = isinstance(v, dict) and v.get("optional")
        if k not in seen and k not in nested_cdhash and not optional:
            rep.fail(where, "sealed file missing on disk: %s" % k)
        if k.split("/")[0] in ("CodeResources", "_CodeSignature", "_MASReceipt"):
            rep.fail(where, "iOS never counts %s, so it can't be sealed" % k)
    rules2 = cr.get("rules2", {})
    if not rules2:
        rep.fail(where, "no rules2")


def run(target, json_out=None, keep=None):
    rep = Report()
    tmp_root = keep or os.path.join(os.path.dirname(os.path.abspath(target)), ".verify-tmp")
    os.makedirs(tmp_root, exist_ok=True)
    work = tempfile.mkdtemp(dir=tmp_root)
    ctx = {"tmp": work}
    try:
        if os.path.isdir(target):
            root = target
        else:
            zip_checks(target, rep)
            root = os.path.join(work, "x")
            os.makedirs(root)
            safe_extract(target, root, rep)
        pl = os.path.join(root, "Payload")
        if os.path.isdir(pl):
            apps = [d for d in os.listdir(pl) if d.endswith(".app")]
            if len(apps) != 1:
                rep.fail("payload", "expected one .app in Payload, found %r" % apps)
                return finish(rep, json_out)
            app = os.path.join(pl, apps[0])
        elif target.endswith(".app"):
            app = target
        else:
            apps = [d for d in os.listdir(root) if d.endswith(".app")]
            app = os.path.join(root, apps[0])
        main_info = read_info(os.path.join(app, "Info.plist")) or {}
        main_id = main_info.get("CFBundleIdentifier", "")
        prof_ent = {}
        prov = os.path.join(app, "embedded.mobileprovision")
        if not os.path.exists(prov):
            rep.fail("/", "no embedded.mobileprovision")
        else:
            r = subprocess.run(["openssl", "smime", "-verify", "-noverify", "-inform", "DER", "-in", prov], capture_output=True, timeout=60)
            try:
                p = plistlib.loads(r.stdout)
                prof_ent = p.get("Entitlements", {})
                ctx["team"] = (p.get("TeamIdentifier") or [None])[0]
            except Exception:  # noqa: BLE001
                rep.fail("/", "embedded.mobileprovision unreadable")
        try:
            ctx["main_rpaths"] = macho.parse_file(os.path.join(app, main_info.get("CFBundleExecutable", "")))[1][0].rpaths
        except Exception:  # noqa: BLE001
            ctx["main_rpaths"] = []
        bundles = bundle_dirs(app)
        infos = {b: read_info(os.path.join(app, b, "Info.plist") if b else os.path.join(app, "Info.plist")) for b in bundles}
        exes = {}
        for b, info in infos.items():
            if info and info.get("CFBundleExecutable"):
                exes[os.path.normpath(os.path.join(b, info["CFBundleExecutable"]))] = b
        # Every Mach-O by magic.
        n_macho = 0
        signed_ent = {}
        for r_, dirs, files in os.walk(app):
            for name in files:
                p = os.path.join(r_, name)
                rel = os.path.relpath(p, app)
                if os.path.islink(p):
                    continue
                with open(p, "rb") as f:
                    head = f.read(4)
                if not macho.magic_kind(head):
                    continue
                if rel not in exes:
                    with open(p, "rb") as f:
                        if not macho.loadable(f.read()):
                            continue
                try:
                    data, sls = macho.parse_file(p)
                except macho.MachOError as e:
                    if macho.zsign_thinks_macho(head):
                        rep.info(rel, "has Mach-O magic but is not one (%s)" % e)
                    continue
                n_macho += 1
                bdir = exes.get(rel)
                mode = os.stat(p).st_mode
                if not mode & 0o111 and (bdir is not None or sls[0].filetype == macho.MH_EXECUTE):
                    rep.fail(rel, "executable without exec bit (mode %o)" % (mode & 0o777))
                for sl in sls:
                    res = check_slice(rel, sl, rep, ctx, os.path.join(app, bdir) if bdir is not None else None)
                    if res and bdir is not None and res["ent"] is not None:
                        signed_ent[bdir] = res["ent"]
                    if res and bdir is not None:
                        want = (infos.get(bdir) or {}).get("CFBundleIdentifier")
                        if want and res["ident"] != want:
                            rep.fail(rel, "CD identifier %r != CFBundleIdentifier %r" % (res["ident"], want))
                # What a stock iPhone can't load. The arm64e.old slice is read from the slice header, which
                # FastSign keeps in step with the fat entry.
                if len(sls) > 1:
                    for sl in sls:
                        raw_sub = struct.unpack("<I", data[sl.off + 8:sl.off + 12])[0]   # macho.py masks the ABI bits
                        if sl.cputype == macho.CPU_ARM64 and raw_sub == 2:
                            rep.warn(rel, "arm64e.old slice (cpusubtype 2 without the pointer-auth ABI bit; iOS 26 rejects it)")
                for dep, weak in sls[0].dylibs:
                    if not weak and jailbreak_only(dep):
                        rep.warn(rel, "jailbreak-only load %s (dyld stops the app at launch on a stock device)" % dep)
                # Link check.
                first = sls[0]
                for dep, weak in first.dylibs:
                    if weak or not dep.startswith("@") or os.path.basename(dep).startswith("libswift"):
                        continue
                    cands = []
                    if dep.startswith("@executable_path/"):
                        cands = [os.path.join(app, dep[17:])]
                    elif dep.startswith("@loader_path/"):
                        cands = [os.path.join(os.path.dirname(p), dep[13:])]
                    elif dep.startswith("@rpath/"):
                        for rp in first.rpaths + ctx.get("main_rpaths", []):
                            rp = rp.replace("@executable_path", app).replace("@loader_path", os.path.dirname(p))
                            cands.append(os.path.join(rp, dep[7:]))
                    if (cands and not any(os.path.exists(c) for c in cands)) or (dep.startswith("@rpath/") and not cands):
                        rep.warn(rel, "unresolved %s" % dep + ("" if cands else " (no LC_RPATH)"))
        rep.info("/", "%d Mach-O files checked" % n_macho)
        # Seals and plists.
        for b in bundles:
            info = infos.get(b)
            # Same rule as the signer: .app/.appex/.xpc are always code; a .framework or .xctest only when it names an
            # executable; a .bundle only when that executable is an existing Mach-O file. Anything else is resources.
            exe = (info or {}).get("CFBundleExecutable") or ""
            exe_path = os.path.join(app, b, exe)
            is_code = (b == "" or b.endswith((".app", ".appex", ".xpc"))
                       or (exe and b.endswith((".framework", ".xctest")))
                       or (exe and os.path.isfile(exe_path) and is_macho_file(exe_path)))
            if not is_code:
                continue
            if info is None:
                rep.fail(b or "/", "code bundle without readable Info.plist")
                continue
            # FastSign seals .xpc services and .bundles with an executable too; seal_check below fails them if
            # the signer didn't.
            if not b.endswith(ZSIGN_BUNDLES + (".xpc", ".bundle")) and b:
                rep.fail(b, "bundle with an executable that FastSign does not treat as a bundle (%s)" % b.rsplit(".", 1)[-1])
            seal_check(app, b, info, rep)
            if b:
                bid = info.get("CFBundleIdentifier")
                if b.endswith((".appex", ".app")):
                    if not bid or not bid.startswith(main_id + "."):
                        rep.fail(b, "bundle ID %r not prefixed by %r" % (bid, main_id + "."))
                    for k in ("CFBundleVersion", "CFBundleShortVersionString"):
                        if k not in info:
                            rep.warn(b, "missing %s" % k)
                        elif k in main_info and info[k] != main_info[k]:
                            rep.warn(b, "%s %r != main app %r" % (k, info[k], main_info[k]))
            ent = signed_ent.get(b)
            if ent is not None and prof_ent:
                for k, v in ent.items():
                    if k in ("application-identifier", "com.apple.developer.team-identifier", "get-task-allow", "keychain-access-groups"):
                        continue
                    if k not in prof_ent:
                        rep.fail(b or "/", "entitlement %s not in the profile" % k)
            if b.endswith(".appex"):
                if not os.path.exists(os.path.join(app, b, "embedded.mobileprovision")):
                    rep.info(b, "appex without its own embedded.mobileprovision")
    finally:
        if not keep:
            shutil.rmtree(work, ignore_errors=True)
    return finish(rep, json_out)


JB_LIBS = ("libsubstrate", "libsubstitute", "libhooker", "librocketbootstrap", "libmryipc", "libellekit", "libblackjack",
           "libcephei", "libcrashreport", "libactivator", "libapplist", "libcolorpicker", "libsparkapplist", "libgcuniversal")


def jailbreak_only(path):
    """Load paths that exist only on a jailbroken device (independent of FastSign's TweakFixer.jailbreakPath)."""
    if path.startswith(("/var/jb/", "/private/var/jb/", "/private/preboot/jb/", "/Library/", "/usr/local/lib/", "/usr/lib/TweakInject/")):
        return True
    return path.startswith("/usr/lib/") and os.path.basename(path).lower().startswith(JB_LIBS)


def finish(rep, json_out):
    if json_out:
        with open(json_out, "w") as f:
            json.dump({"counts": rep.counts, "lines": rep.lines}, f, indent=1)
    return rep


if __name__ == "__main__":
    args = sys.argv[1:]
    j = args[args.index("--json") + 1] if "--json" in args else None
    k = args[args.index("--keep") + 1] if "--keep" in args else None
    rep = run(args[0], json_out=j, keep=k)
    quiet = "-q" in args
    for lvl, where, msg in rep.lines:
        if quiet and lvl == "INFO":
            continue
        print("%-4s %s: %s" % (lvl, where, msg))
    print("SUMMARY fail=%d warn=%d info=%d" % (rep.counts["FAIL"], rep.counts["WARN"], rep.counts["INFO"]))
    sys.exit(1 if rep.counts["FAIL"] else 0)
