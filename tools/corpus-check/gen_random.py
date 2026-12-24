"""gen_random.py OUTDIR FIRSTSEED COUNT: small random IPAs, for comparing two signers on shapes nobody thought of.

Each is a plausible app with a few oddities: bundles inside bundles, executables that are links, folders, text or
missing, odd plist encodings, loose code, languages, links between them, plain folders, hidden and Unicode names. The
same seed gives the same file. Run with python3 -I, then tools/corpus-check/burrow_compare.sh over the result.
"""
import os
import plistlib
import random
import struct
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_synthetic as g  # noqa: E402
from macho import MH_BUNDLE, MH_DYLIB, MH_EXECUTE  # noqa: E402

GROUPS = ["group.com.fastsign.syn", "group.com.fastsign.other", "group.shared.thing"]


def entitled(rng, **kw):
    """A Mach-O whose old signature carries entitlements, like one from the App Store or a decrypted dump."""
    ents = {"application-identifier": "OLDTEAM123.com.fastsign.syn", "get-task-allow": rng.random() < .5}
    if rng.random() < .6:
        ents["com.apple.security.application-groups"] = rng.sample(GROUPS, rng.randint(1, 3))
    if rng.random() < .4:
        ents["keychain-access-groups"] = ["OLDTEAM123.com.fastsign.syn", "OLDTEAM123.*"]
    if rng.random() < .3:
        ents["aps-environment"] = "production"
    if rng.random() < .3:
        ents["com.apple.developer.associated-domains"] = ["applinks:example.com & <co>"]
    xml = plistlib.dumps(ents)
    blob = struct.pack(">II", 0xFADE7171, 8 + len(xml)) + xml
    total = 20 + len(blob)
    size = total + rng.choice([0, 16, 512])
    body = bytearray(g.mk_macho(signed=True, linkedit=(size + 15) & ~15, **kw))
    at = body.rfind(struct.pack(">III", 0xFADE0CC0, 12, 0))
    body[at:at + total] = struct.pack(">IIIII", 0xFADE0CC0, total, 1, 5, 20) + blob
    return bytes(body)


def code(rng, kind=MH_DYLIB, name=None, loads=(), rpaths=()):
    kw = dict(filetype=kind, loads=list(loads), rpaths=list(rpaths))
    if kind == MH_DYLIB:
        kw["dylib_id"] = name or "@rpath/x"
    kw["text_size"] = g.PAGE * rng.choice([1, 1, 1, 2, 3, 40])
    if rng.random() < .1:
        kw["lc_pad"] = rng.choice([8, 16, 16, 24, 24, 64, 64, 4000])
    if rng.random() < .004:
        kw["encrypted"] = True
    roll = rng.random()
    if roll < .35:
        return entitled(rng, **kw)
    if roll < .45:
        return g.mk_macho(signed=True, **kw)
    if roll < .55:
        return g.mk_fat([g.mk_macho(**kw), g.mk_macho(sub=g.SUB_E, **kw)][:rng.randint(1, 2)])
    return g.mk_macho(linkedit=rng.choice([0x100, 0x104, 0x10, 0x1008]), **kw)


def plist(rng, d):
    roll = rng.random()
    if roll < .35:
        return plistlib.dumps(d, fmt=plistlib.FMT_BINARY)
    data = plistlib.dumps(d)
    if roll > .97:
        return b"\xef\xbb\xbf" + data
    if roll > .955:
        return data.decode().replace('encoding="UTF-8"', 'encoding="UTF-16"').encode("utf-16")
    if roll > .94:
        return b"garbage " + data[:rng.randint(0, 200)]
    return data


class App:
    def __init__(self, seed):
        self.r = random.Random(seed)
        self.files, self.links, self.folders, self.modes = {}, {}, set(), {}
        self.names = 0
        self.odd = self.r.choice([0, .02, .05, .1, .3])     # how strange this app is

    def name(self):
        self.names += 1
        return self.r.choice(["Kit", "Core", "Share", "My Thing", "Ünï", "x", "A.B", "日本", "wid-get", "_z", "Big&Co", "a:b"]) + str(self.names)

    def strange(self):
        return self.r.random() < self.odd

    def bundle(self, parent, ext, depth=0):
        r = self.r
        name = self.name()
        path = parent + name + "." + (ext.upper() if self.strange() and r.random() < .2 else ext) + "/"
        ident = r.choice(["com.fastsign.syn." + str(self.names), "com.fastsign.syn.copy" + str(self.names), "org.else.where", "com.fastsign.synth"])
        kind = {"framework": "FMWK", "bundle": "BNDL"}.get(ext, "XPC!")
        info = g.info(ident, name, CFBundlePackageType=kind)
        if ext in ("appex", "app", "xpc"):
            for key in ("CFBundleVersion", "CFBundleShortVersionString", "CFBundleName"):
                if r.random() < .15:
                    info.pop(key)
            if r.random() < .7:
                info["NSExtension"] = {"NSExtensionPointIdentifier": r.choice([
                    "com.apple.widgetkit-extension", "com.apple.share-services", "com.apple.usernotifications.service",
                    "com.apple.keyboard-service", "com.apple.networkextension.packet-tunnel", "com.apple.fileprovider-nonui"])}
            if r.random() < .2:
                info["WKCompanionAppBundleIdentifier"] = g.BID
            if r.random() < .2:
                info["NSExtension"] = {"NSExtensionAttributes": {"WKAppBundleIdentifier": g.BID + ".watch", "group": GROUPS[0]}}
        if r.random() < .1:
            info["UISupportedDevices"] = ["iPhone9,1"]
        binary = code(r, MH_EXECUTE if ext in ("app", "appex", "xpc") else r.choice([MH_DYLIB, MH_BUNDLE]), "@rpath/%s.%s/%s" % (name, ext, name))
        resource_only = ext == "bundle" and r.random() < .7
        if resource_only:
            info.pop("CFBundleExecutable")
        elif self.strange():
            self.executable(path, name, info, binary)
        else:
            self.files[path + name] = binary
        if self.strange() and r.random() < .1:
            info.pop("CFBundleIdentifier")
        if not (self.strange() and r.random() < .1):
            self.files[path + "Info.plist"] = plist(r, info) if self.odd else plistlib.dumps(info)
        self.stuff(path, r.randint(0, 5))
        if depth < 2 and r.random() < .25:
            self.bundle(path + r.choice(["", "Frameworks/", "PlugIns/", "deep/er/"]), r.choice(["framework", "bundle", "appex", "xpc"]), depth + 1)
        return path

    def executable(self, path, name, info, binary):
        """The ways an executable can be something else."""
        r = self.r
        way = r.choice(["text", "empty", "missing", "folder", "link", "linktext", "dangling", "through", "sub", "dot", "up", "nokey", "nokeycode",
                        "blank", "case", "number", "java", "cut", "linkup", "slash"])
        files, links = self.files, self.links
        if way == "text":
            files[path + name] = b"just text" * r.choice([1, 200000])
        elif way == "empty":
            files[path + name] = b""
        elif way == "folder":
            files[path + name + "/inside/" + r.choice(["a", "b.txt"])] = b"file"
        elif way == "link":
            files[path + "Versions/A/" + name] = binary
            links[path + name] = "Versions/A/" + name
        elif way == "linktext":
            files[path + "real"] = b"not code"
            links[path + name] = "real"
        elif way == "dangling":
            links[path + name] = "nowhere"
        elif way == "through":
            files[path + "Versions/A/" + name] = r.choice([binary, b"text"])
            links[path + "Versions/Current"] = "A"
            info["CFBundleExecutable"] = "Versions/Current/" + name
        elif way == "sub":
            files[path + "bin/" + name] = r.choice([binary, b"text"])
            info["CFBundleExecutable"] = "bin/" + name
        elif way == "dot":
            files[path + name] = r.choice([binary, b"text"])
            info["CFBundleExecutable"] = "./" + name
        elif way == "up":
            files[path + name] = binary
            info["CFBundleExecutable"] = "../" + path.split("/")[-2] + "/" + name
        elif way == "nokey":
            info.pop("CFBundleExecutable")
        elif way == "nokeycode":
            info.pop("CFBundleExecutable")
            files[path + name] = binary
        elif way == "blank":
            info["CFBundleExecutable"] = ""
            files[path + name] = binary
        elif way == "case":
            info["CFBundleExecutable"] = name.swapcase()
            files[path + name] = binary
        elif way == "number":
            info["CFBundleExecutable"] = 7
            files[path + name] = binary
        elif way == "java":
            files[path + name] = b"\xca\xfe\xba\xbe\x00\x00\x00\x34" + b"java" * 50
        elif way == "cut":
            files[path + name] = binary[:r.choice([3, 4, 27, 40, 200, 5000])]
        elif way == "linkup":
            files[g.APP + "shared-" + name] = binary
            links[path + name] = "../" * (path.count("/") - 2) + "shared-" + name
        elif way == "slash":
            info["CFBundleExecutable"] = name + "/"
            files[path + name] = binary

    def stuff(self, path, count):
        """Resources, and what turns up among them."""
        r = self.r
        for _ in range(count):
            way = r.choice(["file", "file", "file", "plain", "plain", "lproj", "image"] + (["code", "dylib", "dsym", "link", "folderlink", "ds", "hidden", "seal",
                            "sc", "profile", "loctable", "empty", "loose", "plistdir", "appexpt", "java", "long", "pkginfo", "locversion", "mimic"] if self.odd else []))
            name, files = self.name(), self.files
            data = bytes(r.getrandbits(8) for _ in range(r.choice([0, 1, 100, 5000]))) * r.choice([1, 1, 30])
            if way == "file":
                files[path + name + r.choice([".txt", ".json", "", ".nib", ".car"])] = data
            elif way == "plain":
                files[path + name + "/" + r.choice(["", "more/", "a/b/c/", "v1.2/"]) + "data"] = data
            elif way == "image":
                files[path + r.choice(["AppIcon60x60@2x.png", "Icon.png", name + ".png"])] = b"\x89PNG" + data
            elif way == "lproj":
                strings = {"CFBundleDisplayName": "Näme " + name} if r.random() < .7 else {"NSCameraUsageDescription": "x"}
                lang = r.choice(["en", "de", "ja", "Base", "zh-Hans", "pt-BR"])
                roll = r.random()
                text = "".join('"%s" = "%s";\n' % kv for kv in strings.items())
                files[path + lang + ".lproj/InfoPlist.strings"] = (plistlib.dumps(strings, fmt=plistlib.FMT_BINARY) if roll < .3 else plistlib.dumps(strings) if roll < .5
                                                                    else text.encode("utf-16") if roll < .75 else text.encode() if roll < .97 else b"\x00\x01broken")
                files[path + lang + ".lproj/Localizable.strings"] = data
            elif way == "code":
                files[path + name] = code(r, r.choice([MH_EXECUTE, MH_DYLIB, MH_BUNDLE]))
            elif way == "dylib":
                files[path + name + ".dylib"] = code(r, MH_DYLIB, "@rpath/" + name + ".dylib")
            elif way == "loose":
                files[path + name + "/deep/" + "helper"] = code(r, MH_EXECUTE)
            elif way == "dsym":
                files[path + name + ".dSYM/Contents/Resources/DWARF/x"] = g.mk_macho(g.MH_DSYM)
                files[path + name + ".dSYM/Contents/Info.plist"] = plistlib.dumps({"CFBundleIdentifier": "com.apple.xcode.dsym.x"})
            elif way == "link":
                self.links[path + name] = r.choice(["Info.plist", "nowhere", "../Info.plist", "./PkgInfo", "a/../Info.plist"])
            elif way == "folderlink":
                files[path + name + "/f"] = data
                self.links[path + name + "-link" + r.choice(["", ".bundle", ".appex", ".framework"])] = name
            elif way == "ds":
                files[path + r.choice(["", name + "/"]) + ".DS_Store"] = data
            elif way == "hidden":
                files[path + "." + name] = data
            elif way == "seal":
                files[path + "_CodeSignature/CodeResources"] = b"<old/>"
                files[path + r.choice(["_CodeSignature/extra", "CodeResources"])] = data
            elif way == "sc":
                files[path + "SC_Info/" + name + ".sinf"] = data
                files[path + "SC_Info/Manifest.plist"] = plistlib.dumps({"SinfPaths": []})
            elif way == "profile":
                files[path + "embedded.mobileprovision"] = b"old profile"
            elif way == "loctable":
                files[path + "InfoPlist.loctable"] = plistlib.dumps({"en": {"CFBundleDisplayName": "T"}, "fr": {"X": "y"}, "LocProvenance": 3}, fmt=plistlib.FMT_BINARY)
            elif way == "empty":
                self.folders.add(path + name + r.choice(["/", "/in/", "/in/", ".bundle/", ".appex/"]))
            elif way == "plistdir":
                files[path + name + "/Info.plist"] = r.choice([b"text", plistlib.dumps({"CFBundleExecutable": "data"}), plistlib.dumps(["a"])])
                files[path + name + "/data"] = data
            elif way == "appexpt":
                files[path + "Extensions/" + name + ".appexpt/Info.plist"] = plistlib.dumps({"EXAppExtensionAttributes": {"EXExtensionPointIdentifier": g.BID + ".point"},
                                                                                              "group": GROUPS[1]})
            elif way == "java":
                files[path + name + ".class"] = b"\xca\xfe\xba\xbe\x00\x00\x00\x34" + data
            elif way == "long":
                files[path + ("n" * 200) + "/" + ("m" * 200) + str(self.names)] = data
            elif way == "pkginfo":
                files[path + "PkgInfo"] = b"APPL????"
            elif way == "locversion":
                files[path + "en.lproj/locversion.plist"] = plistlib.dumps({"LprojVersion": "1"})
            elif way == "mimic":
                # Names that collide with what signing and Customise write.
                files[path + r.choice(["AppIcon", "FSIcon60x60@2x.png", "embedded.mobileprovisions", "_CodeSignature/x"] + ["Frameworks/CydiaSubstrate.framework/CydiaSubstrate/x",
                                       "Frameworks/CydiaSubstrate.framework/readme", "embedded.mobileprovision/x", "_CodeSignature/CodeResources/x"][:4 * (r.random() < .1)])] = data

    def make(self):
        r = self.r
        root = g.APP
        loads, rpaths = ["/usr/lib/libSystem.B.dylib"], []
        if r.random() < .7:
            rpaths = ["@executable_path/Frameworks"]
        frameworks = [self.bundle(root + "Frameworks/", "framework") for _ in range(r.randint(0, 4))]
        for path in frameworks:
            loads.append("@rpath/" + path.split("/")[-2] + "/" + path.split("/")[-2].rsplit(".", 1)[0])
        if r.random() < .3:
            tweak = root + r.choice(["Tweak.dylib", "Frameworks/Tweak.dylib"])
            deps = r.sample([g.SUBSTRATE_JB, "/usr/lib/libsubstrate.dylib", "/usr/lib/libobjc.A.dylib", "@rpath/CydiaSubstrate.framework/CydiaSubstrate", "@loader_path/none.dylib"], r.randint(0, 2))
            self.files[tweak] = code(r, MH_DYLIB, "/Library/MobileSubstrate/DynamicLibraries/Tweak.dylib", deps)
            loads.append("@executable_path/" + tweak[len(root):])
        if r.random() < .1:
            self.files[root + "Frameworks/CydiaSubstrate.framework/Info.plist"] = g.fw_plist("CydiaSubstrate", "com.saurik.substrate")
            self.files[root + "Frameworks/CydiaSubstrate.framework/CydiaSubstrate"] = g.mk_macho(MH_DYLIB, dylib_id=r.choice([g.SUBSTRATE_JB, "@rpath/CydiaSubstrate.framework/CydiaSubstrate"]))
        for folder, ext, odds in (("PlugIns/", "appex", .6), ("Extensions/", "appex", .15), ("Watch/", "app", .1), ("AppClips/", "app", .08), ("XPCServices/", "xpc", .08),
                                  ("", "bundle", .5), ("Resources/", "bundle", .3), ("Data/Raw/", "bundle", .2), ("deep/and/plain/", "framework", .08),
                                  ("com.apple.WatchPlaceholder/", "app", .03), ("_WatchKitStub/", "app", .02)):
            while r.random() < odds:
                self.bundle(root + folder, ext)
                odds *= .5
        exe = r.choice(["Syn", "Syn", "Syn App", "syn.app.main", "Sÿn"])
        info = g.info(g.BID, exe)
        if r.random() < .3:
            info["CFBundleURLTypes"] = [{"CFBundleURLSchemes": ["syn"], "CFBundleURLName": g.BID}]
        if r.random() < .3:
            info["CFBundleDisplayName"] = r.choice(["Syn", "", "Émoji 🚀 & <x>", "  "])
        if r.random() < .3:
            info["CFBundleIcons"] = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["AppIcon60x60"], "CFBundleIconName": "AppIcon"}}
        if r.random() < .3:
            info["AppIdentifierPrefix"] = "OLDTEAM123."
        if r.random() < .2:
            info["BGTaskSchedulerPermittedIdentifiers"] = [g.BID + ".refresh", GROUPS[0]]
            info["NSUserActivityTypes"] = [g.BID + ".open", "x"]
        binary = code(r, MH_EXECUTE, loads=loads, rpaths=rpaths)
        if self.odd >= .15 and self.strange():
            self.executable(root, exe, info, binary)
        else:
            self.files[root + exe] = binary
        self.files[root + "Info.plist"] = plistlib.dumps(info, fmt=r.choice([plistlib.FMT_XML, plistlib.FMT_BINARY]))
        if r.random() < .5:
            self.files[root + "PkgInfo"] = b"APPL????"
        self.stuff(root, r.randint(2, 12))
        if self.odd and r.random() < .12:
            self.rare(root)
        if self.odd:
            for extra in ("iTunesMetadata.plist", "__MACOSX/Payload/._x", "Payload/.DS_Store", "SwiftSupport/x.dylib", "META-INF/a"):
                if r.random() < .15:
                    self.files[extra] = b"outside"

    def rare(self, root):
        """Names and links that readers disagree about."""
        way, data = self.r.choice(["break", "control", "latin1", "nodsym", "twofolders", "kelvin", "spaces", "entity"]), b"rare"
        if way == "break":
            self.files[root + self.r.choice(["Icon\r", "sub/Icon\r", "a\nb.txt", "a\tb", "Resources\n/x"])] = data
        elif way == "control":
            self.files[root + self.r.choice(["a\x01b", "sub/\x1f", "a\x7fb"])] = data
            self.links[root + "ctl-link"] = "a\x01b"
        elif way == "latin1":
            self.links[root + "caf-link"] = b"caf\xe9.txt"
        elif way == "nodsym":
            self.files[root + self.r.choice([".dSYM/", ".dsym/", "x.DSYM/"]) + "lib.dylib"] = code(self.r, MH_DYLIB)
        elif way == "twofolders":
            self.files[root + "res/\u00e9/a.txt"] = self.files[root + "res/e\u0301/b.txt"] = data
        elif way == "kelvin":
            self.files[root + "\u212aelvin/caf\u00e9.txt"] = self.files[root + "Kelvin/b.txt"] = data
        elif way == "spaces":
            self.files[root + "x "] = self.files[root + " y"] = data
            self.links[root + "space-link"] = "x "
        elif way == "entity":
            self.files[root + "a&lt;b.txt"] = self.files[root + "c&#65;.txt"] = data

    def write(self, path):
        r = self.r
        self.make()
        # A path can't be both a file and a folder, and a link can't have anything in it.
        parents = {n[:k] for n in list(self.files) + list(self.links) + list(self.folders) for k in range(len(n)) if n[k] == "/"}
        files = {n: d for n, d in self.files.items() if n not in parents and n not in self.links}
        links = {n: t for n, t in self.links.items() if n not in parents}
        entries = [(n, d, "file") for n, d in files.items()] + [(n, t if isinstance(t, bytes) else t.encode(), "link") for n, t in links.items()]
        listed = r.random() < .6
        entries += [(d + "/", b"", "folder") for d in parents if listed] + [(d, b"", "folder") for d in self.folders if not listed or d[:-1] not in parents]
        entries.sort()
        if r.random() < .4:
            r.shuffle(entries)
        with zipfile.ZipFile(path, "w") as z:
            for name, data, kind in entries:
                zi = zipfile.ZipInfo(name, (2024, r.randint(1, 12), 1, r.randint(0, 23), 0, 2 * r.randint(0, 29)))
                zi.create_system = 3
                mode = {"file": 0o100000 | (0o755 if data[:4] in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe") and r.random() < .9 else r.choice([0o644, 0o644, 0o644, 0o600, 0o755, 0])),
                        "link": 0o120755, "folder": 0o40755}[kind]
                zi.external_attr = mode << 16 | (0x10 if kind == "folder" else 0)
                zi.compress_type = zipfile.ZIP_DEFLATED if kind == "file" and r.random() < .8 else zipfile.ZIP_STORED
                z.writestr(zi, data, compresslevel=r.choice([1, 6, 9]))


def main():
    out, first, count = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    os.makedirs(out, exist_ok=True)
    for seed in range(first, first + count):
        App(seed).write(os.path.join(out, "r%06d.ipa" % seed))


if __name__ == "__main__":
    main()
