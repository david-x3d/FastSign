"""synth_check.py SYNTH_DIR WORK_DIR [--signer PATH] [--only NAME]: runs every synthetic case through the signer
(unzip -> sign --strict -> verify -> zip STORE), then the structural verifier and a case-specific assertion.
Prints one line per case: name, signer result, verifier result, finding. Writes WORK_DIR/results.json.
The test certificate is read from FASTSIGN_TEST_CERT (default ~/.local/share/fastsign-signer/test-cert); the
password is passed to the signer and never printed. Run with python3 -I.
"""
import json
import os
import plistlib
import resource
import shutil
import stat
import subprocess
import sys
import unicodedata
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import macho  # noqa: E402
import verify  # noqa: E402

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
CERT = os.environ.get("FASTSIGN_TEST_CERT", os.path.expanduser("~/.local/share/fastsign-signer/test-cert"))
APP = "Payload/Syn.app/"


def limit():
    resource.setrlimit(resource.RLIMIT_AS, (8 << 30, 8 << 30))


def sign(signer, ipa, out, work, extra=()):
    pw = open(os.path.join(CERT, "password.txt")).read()
    shutil.rmtree(work, ignore_errors=True)
    if os.path.exists(out):
        os.remove(out)
    r = subprocess.run([signer, "sign", ipa, out, work, os.path.join(CERT, "cert.p12"), pw, os.path.join(CERT, "cert.mobileprovision"), "--strict", *extra],
                       capture_output=True, text=True, timeout=1800, preexec_fn=limit)
    msg = (r.stderr + r.stdout).replace(pw, "***") if pw else (r.stderr + r.stdout)
    tail = [l for l in msg.splitlines() if "failed" in l or l.startswith("[E]")]
    return r.returncode, (tail[-1] if tail else msg.strip().splitlines()[-1:] and msg.strip().splitlines()[-1])


def zmodes(path):
    z = zipfile.ZipFile(path)
    out = {}
    for i in z.infolist():
        m = (i.external_attr >> 16) if i.create_system == 3 else None
        out[i.filename] = (m, i.file_size, i)
    return z, out


def text_bytes(path):
    data, sls = macho.parse_file(path)
    s = sls[0]
    return s


def assess(name, rc, msg, out, work, rep, signer):
    """Case-specific finding. Returns a short string."""
    app = os.path.join(work, APP)
    if name == "base":
        return "ok" if rc == 0 and not rep.counts["FAIL"] else "UNEXPECTED"
    if name == "macho_in_resources":
        notes = []
        for rel in ("Resources/helper.dylib", "Resources/tool", "Plugin.bundle/Plugin", "Res.bundle/inner.dylib"):
            p = os.path.join(app, rel)
            try:
                d, sls = macho.parse_file(p)
                blobs = sls[0].superblob()
                ent = plistlib.loads(blobs[5][8:]) if 5 in blobs and len(blobs[5]) > 8 else {}
                cd = macho.CodeDirectory(blobs[0])
                notes.append("%s signed id=%s ents=%d" % (rel, cd.ident, len(ent)))
            except Exception as e:  # noqa: BLE001
                notes.append("%s %s" % (rel, e))
        notes.append("Plugin.bundle CodeResources=%s" % os.path.exists(os.path.join(app, "Plugin.bundle/_CodeSignature/CodeResources")))
        return "; ".join(notes)
    if name == "framework_no_plist":
        return "Bar CodeResources=%s; Baz CodeResources=%s" % (
            os.path.exists(os.path.join(app, "Frameworks/Bar.framework/_CodeSignature/CodeResources")),
            os.path.exists(os.path.join(app, "Frameworks/Baz.framework/_CodeSignature/CodeResources")))
    if name == "symlinks":
        z, m = zmodes(out)
        res = []
        for n in ("Frameworks/V.framework/Versions/Current", "Frameworks/V.framework/V", "Resources/link.txt"):
            e = m.get(APP + n) or m.get(APP + n + "/")
            if e is None:
                res.append("%s missing" % n)
            else:
                kind = "symlink" if e[0] and stat.S_ISLNK(e[0]) else "dir" if e[2].is_dir() else "file(%d bytes)" % e[1]
                res.append("%s -> %s" % (n, kind))
        return "; ".join(res)
    if name == "modes":
        z, m = zmodes(out)
        return "; ".join("%s %s" % (n, oct(m[APP + n][0] & 0o7777) if APP + n in m else "missing") for n in ("Syn", "ro.txt", "ro_exec.sh", "Frameworks/ro.dylib", "empty"))
    if name == "fat_text_differs":
        bad = [l for l in rep.lines if "execSegLimit" in l[2]]
        return "%d execSegLimit mismatches: %s" % (len(bad), "; ".join("%s %s" % (w, m_) for _, w, m_ in bad[:4]))
    if name == "lc_free_8":
        p = os.path.join(app, "Frameworks/tight.dylib")
        if not os.path.exists(p):
            return "file missing"
        d, sls = macho.parse_file(p)
        s = sls[0]
        off = s.first_section_off
        import gen_synthetic as g
        want = (g.PATTERN * 64)[:16]
        # The pattern starts at the beginning of __text (aligned to the file, not the section).
        orig = g.mk_macho(g.MH_DYLIB, lc_pad=8, dylib_id="@rpath/tight.dylib")
        same = orig[off:off + 64] == d[off:off + 64]
        return "sign rc=%d; __text first 64 bytes %s; LC_CODE_SIGNATURE at %s" % (rc, "intact" if same else "OVERWRITTEN", s.cs)
    if name == "nested_bundles":
        res = []
        for b in ("PlugIns/Share.appex", "PlugIns/Other.appex", "AppClips/Clip.app", "Watch/W.app", "XPCServices/Svc.xpc"):
            cr = os.path.exists(os.path.join(app, b, "_CodeSignature/CodeResources"))
            ip = os.path.join(app, b, "Info.plist")
            bid = plistlib.load(open(ip, "rb")).get("CFBundleIdentifier") if os.path.exists(ip) else None
            res.append("%s seal=%s id=%s" % (b, cr, bid))
        return "; ".join(res)
    if name in ("names", "names_cp437"):
        z, m = zmodes(out)
        names = [n[len(APP):] for n in m if n.startswith(APP + "Resources/") or n.startswith(APP + "Pk")]
        return "out names: " + ", ".join(repr(n) + ("[NFD]" if unicodedata.normalize("NFC", n) != n else "") for n in sorted(names))
    if name == "duplicates":
        p = os.path.join(app, "dup.txt")
        z, m = zmodes(out)
        return "on disk=%r; entries in output=%d" % (open(p, "rb").read() if os.path.exists(p) else None, sum(1 for n in m if n.endswith("dup.txt")))
    if name == "outside_payload":
        z, m = zmodes(out)
        return "output keeps: " + ", ".join(sorted(n for n in m if not n.startswith("Payload/")))
    if name == "entries_70k":
        z, m = zmodes(out)
        with open(out, "rb") as f:
            f.seek(-200000, 2)
            tail = f.read()
        return "%d entries in output; zip64 EOCD=%s; unzip -t rc=%d" % (len(m), b"PK\x06\x06" in tail, subprocess.run(["unzip", "-tqq", out], capture_output=True).returncode)
    if name == "plist_fidelity":
        return plist_diff(signer, out, work)
    return "sign rc=%d %s" % (rc, msg[:150] if rc else "")


def plist_diff(signer, out, work):
    """Sign again with a new bundle ID and name; compare Info.plists semantically with the input."""
    src = os.path.join(ROOT, "build/synthetic/plist_fidelity.ipa")
    out2 = out + ".id.ipa"
    rc, msg = sign(signer, src, out2, work + ".id", ("--id", "com.fastsign.renamed", "--name", "Renamed"))
    if rc:
        return "rename sign failed: %s" % msg
    zi = zipfile.ZipFile(src)
    zo = zipfile.ZipFile(out2)
    res = []
    for rel in ("Info.plist", "PlugIns/Share.appex/Info.plist"):
        a = plistlib.loads(zi.read(APP + rel))
        braw = zo.read(APP + rel)
        b = plistlib.loads(braw)
        diffs = []
        for k in sorted(set(a) | set(b)):
            if a.get(k) != b.get(k) or type(a.get(k)) is not type(b.get(k)):
                diffs.append("%s: %r -> %r" % (k, a.get(k), b.get(k)))
        res.append("%s (%s): %s" % (rel, "binary" if braw[:6] == b"bplist" else "xml", "; ".join(diffs) or "no change"))
    os.remove(out2)
    shutil.rmtree(work + ".id", ignore_errors=True)
    return " | ".join(res)


def main():
    args = sys.argv[1:]
    synth, work_root = args[0], args[1]
    signer = args[args.index("--signer") + 1] if "--signer" in args else os.path.join(ROOT, ".ios-cache/zsign-linux/fszsign")
    only = args[args.index("--only") + 1] if "--only" in args else None
    os.makedirs(work_root, exist_ok=True)
    cases = [l.split("\t") for l in open(os.path.join(synth, "CASES.tsv")).read().splitlines()]
    results = []
    for name, proves in cases:
        if only and name != only:
            continue
        ipa = os.path.join(synth, name + ".ipa")
        out = os.path.join(work_root, name + ".signed.ipa")
        work = os.path.join(work_root, name + ".work")
        rc, msg = sign(signer, ipa, out, work)
        vres = "-"
        rep = None
        if rc == 0:
            rep = verify.run(out)
            fails = [l for l in rep.lines if l[0] == "FAIL"]
            vres = "fail=%d %s" % (len(fails), "; ".join("%s: %s" % (w, m) for _, w, m in fails[:3]))
        try:
            finding = assess(name, rc, msg, out, work, rep or verify.Report(), signer)
        except Exception as e:  # noqa: BLE001
            finding = "assess error: %r" % e
        crashed = rc < 0
        row = {"case": name, "proves": proves, "sign_rc": rc, "crash_signal": -rc if crashed else None, "sign_msg": msg if rc else "",
               "verify": vres, "finding": finding}
        results.append(row)
        print("%-18s rc=%-4s verify=[%s]\n    %s%s" % (name, rc, vres[:300], finding[:600], ("\n    msg: " + msg[:200]) if rc else ""), flush=True)
        if "--keep" not in args:
            shutil.rmtree(work, ignore_errors=True)
            if os.path.exists(out):
                os.remove(out)
    json.dump(results, open(os.path.join(work_root, "results.json"), "w"), indent=1)


if __name__ == "__main__":
    main()
