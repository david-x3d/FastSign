"""synth_check.py SYNTH_DIR WORK_DIR [--signer PATH] [--only NAME] [--gate] [--keep]: runs every synthetic case
through the raw signer (fszsign: unzip, sign --strict, verify, STORE zip), then verify.py and a case-specific check.
Prints one line per case: name, signer result, verifier result, finding. Writes WORK_DIR/results.json.
--gate also checks each case against EXPECT (the behaviour FastSign promises), prints PASS or FAIL per case and
exits 1 if any case fails. Cases missing from EXPECT are reported as UNCHECKED. --keep keeps each case's output.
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
import gen_synthetic as synthetic  # noqa: E402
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
    errors = [line for line in msg.splitlines() if "failed" in line or line.startswith("[E]")]
    lines = msg.strip().splitlines()
    return r.returncode, errors[-1] if errors else lines[-1] if lines else ""


def zmodes(path):
    """{name: (unix mode or None, size, ZipInfo)} for every entry."""
    out = {}
    for i in zipfile.ZipFile(path).infolist():
        m = (i.external_attr >> 16) if i.create_system == 3 else None
        out[i.filename] = (m, i.file_size, i)
    return out


def modes_of(out, names):
    m = zmodes(out)
    return "; ".join("%s %s" % (n, oct(m[APP + n][0] & 0o7777) if APP + n in m else "missing") for n in names)


def assess(name, rc, msg, out, work, rep, synth):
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
    if name == "bundle_phantom_exe":
        return "Ghost CodeResources=%s" % os.path.exists(os.path.join(app, "Ghost.bundle/_CodeSignature/CodeResources"))
    if name == "framework_no_plist":
        return "Bar CodeResources=%s; Baz CodeResources=%s" % (
            os.path.exists(os.path.join(app, "Frameworks/Bar.framework/_CodeSignature/CodeResources")),
            os.path.exists(os.path.join(app, "Frameworks/Baz.framework/_CodeSignature/CodeResources")))
    if name == "symlinks":
        m = zmodes(out)
        res = []
        for n in ("Frameworks/C.framework/Libraries/Inj.dylib", "Resources/link.txt", "Resources/assets"):
            e = m.get(APP + n) or m.get(APP + n + "/")
            if e is None:
                res.append("%s missing" % n)
            else:
                kind = "symlink" if e[0] and stat.S_ISLNK(e[0]) else "dir" if e[2].is_dir() else "file(%d bytes)" % e[1]
                res.append("%s -> %s" % (n, kind))
        return "; ".join(res)
    if name == "modes":
        return modes_of(out, ("Syn", "ro.txt", "ro_exec.sh", "Frameworks/ro.dylib", "empty"))
    if name.startswith("tweak_"):
        notes = ["%s %s" % (w, m) for kind, w, m in rep.lines if kind == "WARN" and ("jailbreak" in m or "arm64e" in m or "unresolved" in m)]
        return "; ".join(notes) or "no tweak warnings"
    if name == "mixed_sig_dsym":
        d, sls = macho.parse_file(os.path.join(app, "Frameworks/mixed.dylib"))
        return "mixed.dylib slices signed %d/%d" % (sum(1 for s in sls if s.cs), len(sls))
    if name == "readonly_dirs":
        return modes_of(out, ("Frameworks/RO.framework/RO", "Frameworks/RO.framework/Info.plist"))
    if name == "ent_escape":
        d, sls = macho.parse_file(os.path.join(app, "Syn"))
        blobs = sls[0].superblob()
        xml = blobs[5][8:] if 5 in blobs else b""
        der = blobs[7][8:] if 7 in blobs else b""
        got = plistlib.loads(xml).get("keychain-access-groups") if xml else None
        return "xml round-trip=%s; double-escaped=%s; DER has raw string=%s" % (
            got == [synthetic.ESCAPE_GROUP], b"&amp;amp;amp;" in xml or b"&amp;lt;" in xml, synthetic.ESCAPE_GROUP.encode() in der)
    if name == "fat_text_differs":
        bad = [l for l in rep.lines if "execSegLimit" in l[2]]
        return "%d execSegLimit mismatches: %s" % (len(bad), "; ".join("%s %s" % (w, m_) for _, w, m_ in bad[:4]))
    if name == "lc_free_8":
        p = os.path.join(app, "Frameworks/tight.dylib")
        if not os.path.exists(p):
            return "file missing"
        d, sls = macho.parse_file(p)
        off = sls[0].first_section_off
        orig = synthetic.mk_macho(synthetic.MH_DYLIB, lc_pad=8, dylib_id="@rpath/tight.dylib")
        same = orig[off:off + 64] == d[off:off + 64]
        return "sign rc=%d; __text first 64 bytes %s; LC_CODE_SIGNATURE at %s" % (rc, "intact" if same else "OVERWRITTEN", sls[0].cs)
    if name == "nested_bundles":
        res = []
        for b in ("PlugIns/Share.appex", "PlugIns/Other.appex", "AppClips/Clip.app", "Watch/W.app", "XPCServices/Svc.xpc"):
            cr = os.path.exists(os.path.join(app, b, "_CodeSignature/CodeResources"))
            ip = os.path.join(app, b, "Info.plist")
            bid = plistlib.load(open(ip, "rb")).get("CFBundleIdentifier") if os.path.exists(ip) else None
            res.append("%s seal=%s id=%s" % (b, cr, bid))
        return "; ".join(res)
    if name in ("names", "names_cp437"):
        m = zmodes(out)
        names = [n[len(APP):] for n in m if n.startswith(APP + "Resources/") or n.startswith(APP + "Pk")]
        return "out names: " + ", ".join(repr(n) + ("[NFD]" if unicodedata.normalize("NFC", n) != n else "") for n in sorted(names))
    if name.startswith("zipslip"):
        base = os.path.dirname(os.path.dirname(os.path.abspath(out)))
        hits = [h for h in (os.path.join(base, "fs-zipslip.txt"), os.path.join(os.path.dirname(base), "fs-zipslip.txt"),
                            "/tmp/fs-zipslip-abs.txt") if os.path.exists(h)]
        hits += [os.path.join(d, f) for d, _, fs in os.walk(os.path.dirname(os.path.abspath(out))) for f in fs if f.startswith("fs-zipslip")]
        return "outside: " + (", ".join(hits) or "none")
    if name == "duplicates":
        p = os.path.join(app, "dup.txt")
        m = zmodes(out)
        return "on disk=%r; entries in output=%d" % (open(p, "rb").read() if os.path.exists(p) else None, sum(1 for n in m if n.endswith("dup.txt")))
    if name == "outside_payload":
        m = zmodes(out)
        return "output keeps: " + ", ".join(sorted(n for n in m if not n.startswith("Payload/")))
    if name == "entries_70k":
        m = zmodes(out)
        with open(out, "rb") as f:
            f.seek(-200000, 2)
            tail = f.read()
        return "%d entries in output; zip64 EOCD=%s; unzip -t rc=%d" % (len(m), b"PK\x06\x06" in tail, subprocess.run(["unzip", "-tqq", out], capture_output=True).returncode)
    if name == "plist_fidelity":
        zo = zipfile.ZipFile(out)
        zi = zipfile.ZipFile(os.path.join(synth, "plist_fidelity.ipa"))
        changed = [rel for rel in ("Info.plist", "PlugIns/Share.appex/Info.plist") if zi.read(APP + rel) != zo.read(APP + rel)]
        return "changed: " + ", ".join(changed) if changed else "unchanged (byte for byte)"
    return "sign rc=%d %s" % (rc, msg[:150] if rc else "")


def _ok(row):
    return row["sign_rc"] == 0 and row["verify"].startswith("fail=0")


def _refused(row, *words):
    """Refused cleanly (exit 1, not a crash) with every word in the message."""
    m = row["sign_msg"]
    return row["sign_rc"] == 1 and "Failed! []" not in m and all(w in m for w in words)


# What each case must do. Each entry: (description, predicate over the result row).
EXPECT = {
    # Reviewer's edge cases (2026-12-20). Raw signer only: refusals here are cases the Swift pipeline removes,
    # fixes or refuses earlier (engine_run covers those). rev_enc_* (plist encodings) are a known open issue.
    "rev_bun_empty": ("signs and verifies", _ok),
    "rev_bun_nokey": ("signs and verifies", _ok),
    "rev_bun_zero": ("signs and verifies", _ok),
    "rev_bun_text": ("signs and verifies", _ok),
    "rev_bun_directory": ("signs and verifies", _ok),
    "rev_bun_missing": ("signs and verifies", _ok),
    "rev_bun_symlink": ("signs and verifies", _ok),
    "rev_bun_casename": ("signs and verifies", _ok),
    "rev_bun_subdir": ("signs and verifies", _ok),
    "rev_bun_noidresource": ("signs and verifies", _ok),
    "rev_bun_binary": ("signs and verifies", _ok),
    "rev_bun_malformed": ("signs and verifies", _ok),
    "rev_fw_empty": ("signs and verifies", _ok),
    "rev_fw_nokey": ("signs and verifies", _ok),
    "rev_fw_symlink": ("signs and verifies", _ok),
    "rev_fw_subdir": ("signs and verifies", _ok),
    "rev_nested_empty": ("signs and verifies", _ok),
    "rev_nested_missing": ("signs and verifies", _ok),
    "rev_nested_binary": ("signs and verifies", _ok),
    "rev_ds": ("signs and verifies", _ok),
    "rev_watch": ("signs and verifies", _ok),
    "rev_hidden": ("signs and verifies", _ok),
    "rev_pkg": ("signs and verifies", _ok),
    "rev_dotted": ("signs and verifies", _ok),
    "rev_dottedjb": ("signs and verifies", _ok),
    "rev_java": ("signs and verifies", _ok),
    "rev_bun_noid": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_bun_encrypted": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_fw_missing": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_fw_noidresource": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_fw_noplist": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_fw_casename": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_fw_malformed": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_ext_missing": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_ext_zero": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_ext_empty": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_ext_encrypted": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_xpc_encrypted": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "rev_encrypted_nested": ("refused cleanly, naming the bundle", lambda r: _refused(r, "Kit")),
    "base": ("signs and verifies", _ok),
    "macho_in_resources": ("signs; loose helper gets no entitlements; executable .bundle sealed",
                           lambda r: _ok(r) and "Resources/tool signed id=tool ents=0" in r["finding"] and "Plugin.bundle CodeResources=True" in r["finding"]),
    "bundle_phantom_exe": ("signs; the bundle is sealed by the app, not signed on its own",
                           lambda r: _ok(r) and r["finding"] == "Ghost CodeResources=False"),
    "framework_no_plist": ("refused, naming the framework and the missing Info.plist", lambda r: _refused(r, "Bar.framework", "Info.plist")),
    "versioned_framework": ("refused, naming the framework: no Info.plist at its root", lambda r: _refused(r, "V.framework", "Info.plist")),
    "symlinks": ("symlinks stay symlinks and are sealed", lambda r: _ok(r) and r["finding"].count("-> symlink") == 3),
    "modes": ("read-only files become writable, Mach-Os executable",
              lambda r: _ok(r) and r["finding"] == "Syn 0o755; ro.txt 0o644; ro_exec.sh 0o755; Frameworks/ro.dylib 0o755; empty 0o644"),
    "java_class": ("a CA FE BA BE non-Mach-O is a resource, no crash", _ok),
    "truncated_macho": ("refused, naming the file", lambda r: _refused(r, "t.dylib")),
    "fat_text_differs": ("each slice gets its own execSegLimit", lambda r: _ok(r) and r["finding"].startswith("0 execSegLimit")),
    "lc_free_8": ("refused, naming the file: no room for LC_CODE_SIGNATURE", lambda r: _refused(r, "tight.dylib")),
    "no_text_section": ("signs: free space measured to the first section or segment data", _ok),
    "nested_bundles": ("signs; XPC service sealed; the only verifier finding is the unprefixed appex (the Swift planner's job)",
                       lambda r: r["sign_rc"] == 0 and r["verify"] == "fail=1 PlugIns/Other.appex: bundle ID 'com.other.widget' not prefixed by 'com.fastsign.syn.'"
                       and "XPCServices/Svc.xpc seal=True" in r["finding"]),
    "names": ("names kept byte for byte with the UTF-8 flag", lambda r: _ok(r) and "'Resources/trailing '" in r["finding"]),
    "names_colon": ("signs, with the colon kept", _ok),
    "names_cp437": ("raw UTF-8 names round-trip and match the seal", _ok),
    "duplicates": ("refused, naming the duplicate", lambda r: _refused(r, "dup.txt")),
    "loose_object": ("object files and GPU code are resources", _ok),
    "dup_same": ("signs, the file kept once", _ok),
    "fw_no_code": ("raw zsign refuses a framework without code by name (BundleHygiene removes it first)", lambda r: _refused(r, ".framework")),
    "old_profile": ("raw zsign keeps the extension's old profile (BundleHygiene replaces it)", _ok),
    "plist_link": ("signs, the link sealed as a link", _ok),
    "old_signature": ("raw zsign seals them, which verify.py must see (BundleHygiene removes them first)",
                      lambda r: r["sign_rc"] == 0 and "iOS never counts" in r["verify"]),
    "watch_broken": ("raw zsign refuses it by name (FastSign leaves Watch apps out)", lambda r: _refused(r, "W.app")),
    "outside_payload": ("only Payload/ is extracted and zipped", lambda r: _ok(r) and r["finding"] == "output keeps: "),
    "data_descriptors": ("signs", _ok),
    "method_bzip2": ("refused by method and name", lambda r: _refused(r, "bzip2", "b.txt")),
    "method_deflate64": ("refused by method and name", lambda r: _refused(r, "deflate64", "d.txt")),
    "encrypted_entry": ("refused by name", lambda r: _refused(r, "encrypted", "e.txt")),
    "cd_mismatch": ("refused", lambda r: r["sign_rc"] == 1),
    "entries_70k": ("signs; zip64 end records", lambda r: _ok(r) and "zip64 EOCD=True; unzip -t rc=0" in r["finding"]),
    "plist_fidelity": ("signs without touching plists (rewrites are Swift's job)", lambda r: _ok(r) and r["finding"].startswith("unchanged")),
    "encrypted_appex": ("the signer refuses an encrypted binary by name (policy is Swift's)", lambda r: _refused(r, "Share")),
    "zipslip_dotdot": ("refused, naming the entry; nothing written outside the work folder",
                       lambda r: _refused(r, "fs-zipslip.txt") and "outside: none" in r["finding"]),
    "zipslip_abs": ("never written (outside Payload/, so ignored)", lambda r: "outside: none" in r["finding"]),
    "symlink_abs": ("refused, naming the link", lambda r: _refused(r, "Resources/evil")),
    "symlink_escape": ("refused, naming the link", lambda r: _refused(r, "Resources/evil")),
    "fat_bad": ("a broken fat header is a resource, no crash", _ok),
    "fat64": ("FAT_MAGIC_64 refused by name", lambda r: _refused(r, "f64.dylib", "64-bit fat")),
    # The tweak, empty_exec, nested_no_plist and dSYM cases are fixed in Swift before zsign runs
    # (TweakFixer, BundleHygiene): here the raw signer's output must show the problem to verify.py, and
    # tools/corpus-check/engine_synth.sh checks FastSign's pipeline fixes or refuses it.
    "tweak_jb_path": ("raw zsign keeps the jailbreak path; verify.py warns",
                      lambda r: r["sign_rc"] == 0 and "Tweak.dylib jailbreak-only load /Library/Frameworks/CydiaSubstrate" in r["finding"]),
    "tweak_missing_substrate": ("raw zsign keeps the jailbreak path; verify.py warns",
                                lambda r: r["sign_rc"] == 0 and "jailbreak-only load" in r["finding"]),
    "tweak_missing_jblib": ("raw zsign keeps both jailbreak paths; verify.py warns",
                            lambda r: r["sign_rc"] == 0 and "jailbreak-only load /usr/lib/librocketbootstrap.dylib" in r["finding"]),
    "tweak_old_substrate": ("raw zsign keeps the jailbreak path; verify.py warns",
                            lambda r: r["sign_rc"] == 0 and "jailbreak-only load /Library/Frameworks/CydiaSubstrate" in r["finding"]),
    "tweak_arm64e_old": ("raw zsign keeps the arm64e.old slice; verify.py warns", lambda r: r["sign_rc"] == 0 and "arm64e.old" in r["finding"]),
    "tweak_no_rpath": ("raw zsign leaves @rpath unresolvable; verify.py warns", lambda r: r["sign_rc"] == 0 and "unresolved @rpath/Foo (no LC_RPATH)" in r["finding"]),
    "readonly_dirs": ("0555 folders don't stop signing; files come out writable",
                      lambda r: _ok(r) and r["finding"] == "Frameworks/RO.framework/RO 0o755; Frameworks/RO.framework/Info.plist 0o644"),
    "empty_exec": ("raw zsign refuses an empty framework binary by name (BundleHygiene removes it first)", lambda r: _refused(r, "Zero.framework")),
    "mixed_sig_dsym": ("both slices of a half-signed fat dylib are signed; zsign skips .dSYM (BundleHygiene removes it)",
                       lambda r: r["sign_rc"] == 0 and r["finding"] == "mixed.dylib slices signed 2/2" and r["verify"].startswith("fail=1 Syn.app.dSYM/")),
    "nested_no_plist": ("raw zsign refuses a plist-less appex by name (BundleHygiene removes it first)", lambda r: _refused(r, "Broken.appex")),
    "unicode_app": ("spaces, CJK, Arabic, emoji and & in bundle, executable and framework names sign and verify", _ok),
    "ent_escape": ("& < > \" ' and a literal &amp; survive zsign's plist reader and writer (zsign #419)",
                   lambda r: _ok(r) and r["finding"] == "xml round-trip=True; double-escaped=False; DER has raw string=True"),
}


def main():
    args = sys.argv[1:]
    synth, work_root = args[0], args[1]
    signer = args[args.index("--signer") + 1] if "--signer" in args else os.path.join(ROOT, ".ios-cache/zsign-linux/fszsign")
    only = args[args.index("--only") + 1] if "--only" in args else None
    gate = "--gate" in args
    os.makedirs(work_root, exist_ok=True)
    cases = [l.split("\t") for l in open(os.path.join(synth, "CASES.tsv")).read().splitlines()]
    results = []
    for name, proves in cases:
        if only and name != only:
            continue
        ipa = os.path.join(synth, name + ".ipa")
        out = os.path.join(work_root, name + ".signed.ipa")
        work = os.path.join(work_root, name + ".work")
        extra = ("--ent", "/=" + os.path.join(synth, name + ".entitlements.plist")) if os.path.exists(os.path.join(synth, name + ".entitlements.plist")) else ()
        rc, msg = sign(signer, ipa, out, work, extra)
        vres = "-"
        rep = None
        if rc == 0:
            rep = verify.run(out)
            fails = [l for l in rep.lines if l[0] == "FAIL"]
            vres = "fail=%d %s" % (len(fails), "; ".join("%s: %s" % (w, m) for _, w, m in fails[:3]))
        try:
            finding = assess(name, rc, msg, out, work, rep or verify.Report(), synth)
        except Exception as e:  # noqa: BLE001
            finding = "assess error: %r" % e
        crashed = rc < 0
        row = {"case": name, "proves": proves, "sign_rc": rc, "crash_signal": -rc if crashed else None, "sign_msg": msg if rc else "",
               "verify": vres, "finding": finding}
        if gate:
            exp = EXPECT.get(name)
            row["expect"] = exp[0] if exp else None
            row["gate"] = ("PASS" if exp[1](row) else "FAIL") if exp else "UNCHECKED"
        results.append(row)
        print("%-18s rc=%-4s verify=[%s]\n    %s%s" % (name, rc, vres[:300], finding[:600], ("\n    msg: " + msg[:200]) if rc else ""), flush=True)
        if gate:
            print("    %s: %s" % (row["gate"], row["expect"] or "no expectation"), flush=True)
        if "--keep" not in args:
            shutil.rmtree(work, ignore_errors=True)
            if os.path.exists(out):
                os.remove(out)
    json.dump(results, open(os.path.join(work_root, "results.json"), "w"), indent=1)
    if gate:
        bad = [r["case"] for r in results if r["gate"] != "PASS"]
        print("gate: %d/%d PASS%s" % (len(results) - len(bad), len(results), ("; not passing: " + ", ".join(bad)) if bad else ""))
        sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
