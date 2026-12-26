import Foundation

// Tweak fixes (TweakFixer) and bundle hygiene. Called from runTests with one line.

/// Synthetic thin arm64 Mach-O, mirroring tools/corpus-check/gen_synthetic.py mk_macho.
func synthMachO(filetype: UInt32 = MachOEdit.MH_EXECUTE, lcPad: Int = 0x200, sub: UInt32 = 0, id: String? = nil,
                loads: [String] = [], weak: [String] = [], rpaths: [String] = [], textSize: Int = 0x4000) -> [UInt8] {
    func pad(_ s: String, _ n: Int) -> [UInt8] { Array(s.utf8) + [UInt8](repeating: 0, count: n - s.utf8.count) }
    func u64(_ v: UInt64) -> [UInt8] { MachOEdit.le(UInt32(v & 0xFFFF_FFFF)) + MachOEdit.le(UInt32(v >> 32)) }
    func seg(_ name: String, _ vm: UInt64, _ vms: UInt64, _ off: UInt64, _ size: UInt64, sect: (UInt64, UInt64, UInt32)? = nil) -> [UInt8] {
        var b = MachOEdit.le(MachOEdit.LC_SEGMENT_64) + MachOEdit.le(UInt32(72 + (sect == nil ? 0 : 80))) + pad(name, 16)
        b += u64(vm) + u64(vms) + u64(off) + u64(size) + MachOEdit.le(5) + MachOEdit.le(5) + MachOEdit.le(sect == nil ? 0 : 1) + MachOEdit.le(0)
        if let (addr, size, off) = sect {
            b += pad("__text", 16) + pad(name, 16) + u64(addr) + u64(size) + MachOEdit.le(off) + MachOEdit.le(2)
            b += MachOEdit.le(0) + MachOEdit.le(0) + MachOEdit.le(0x8000_0400) + MachOEdit.le(0) + MachOEdit.le(0) + MachOEdit.le(0)
        }
        return b
    }
    let base: UInt64 = filetype == MachOEdit.MH_EXECUTE ? 0x1_0000_0000 : 0
    var cmds: [[UInt8]] = []
    if filetype == MachOEdit.MH_EXECUTE { cmds.append(seg("__PAGEZERO", 0, 0x1_0000_0000, 0, 0)) }
    let textIndex = cmds.count
    cmds.append([])
    cmds.append(seg("__LINKEDIT", base + UInt64(textSize), 0x4000, UInt64(textSize), 0x100))
    if let id { cmds.append(MachOEdit.command(MachOEdit.LC_ID_DYLIB, string: id, like: nil, is64: true).bytes) }
    for l in loads { cmds.append(MachOEdit.command(MachOEdit.LC_LOAD_DYLIB, string: l, like: nil, is64: true).bytes) }
    for l in weak { cmds.append(MachOEdit.command(MachOEdit.LC_LOAD_WEAK_DYLIB, string: l, like: nil, is64: true).bytes) }
    for r in rpaths { cmds.append(MachOEdit.command(MachOEdit.LC_RPATH, string: r, like: nil, is64: true).bytes) }
    let sizeofcmds = cmds.reduce(0) { $0 + $1.count } + 152
    let sectOff = 32 + sizeofcmds + lcPad
    cmds[textIndex] = seg("__TEXT", base, UInt64(textSize), 0, UInt64(textSize),
                          sect: (base + UInt64(sectOff), UInt64(textSize - sectOff), UInt32(sectOff)))
    var out = MachOEdit.le(0xFEED_FACF) + MachOEdit.le(MachOEdit.CPU_TYPE_ARM64) + MachOEdit.le(sub) + MachOEdit.le(filetype)
    out += MachOEdit.le(UInt32(cmds.count)) + MachOEdit.le(UInt32(sizeofcmds)) + MachOEdit.le(0x0020_0085) + MachOEdit.le(0)
    for c in cmds { out += c }
    out += [UInt8](repeating: 0, count: lcPad)
    while out.count < textSize { out.append(UInt8(truncatingIfNeeded: out.count &* 31 | 1)) }
    out += [UInt8](repeating: 0x11, count: 0x100)
    return out
}

func synthFat(_ slices: [[UInt8]]) -> [UInt8] {
    var table = MachOEdit.be(0xCAFE_BABE) + MachOEdit.be(UInt32(slices.count))
    var blobs: [UInt8] = []
    var off = 0x4000
    for s in slices {
        table += MachOEdit.be(MachOEdit.u32(s, 4)) + MachOEdit.be(MachOEdit.u32(s, 8)) + MachOEdit.be(UInt32(off)) + MachOEdit.be(UInt32(s.count)) + MachOEdit.be(14)
        let padded = s + [UInt8](repeating: 0, count: (0x4000 - s.count % 0x4000) % 0x4000)
        blobs += padded
        off += padded.count
    }
    return table + [UInt8](repeating: 0, count: 0x4000 - table.count) + blobs
}

func runHardenTests(_ t: TestRun, work: URL) throws {
    let fm = FileManager.default
    let root = work.appendingPathComponent("harden")
    try? fm.removeItem(at: root)

    /// A minimal app: Info.plist plus the given files (relative path: bytes).
    func app(_ name: String, _ files: [String: [UInt8]], exe: String = "Syn") throws -> URL {
        let a = root.appendingPathComponent(name).appendingPathComponent("Syn.app")
        try fm.createDirectory(at: a, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.fastsign.syn", "CFBundleExecutable": exe]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: a.appendingPathComponent("Info.plist"))
        for (rel, bytes) in files {
            let u = a.appendingPathComponent(rel)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(bytes).write(to: u)
        }
        return a
    }
    func loads(_ a: URL, _ rel: String) -> [String] { MachOEdit.read(a.appendingPathComponent(rel))?.primary?.loads.map(\.name) ?? ["<unreadable>"] }
    func bytes(_ a: URL, _ rel: String) -> [UInt8] { (try? [UInt8](Data(contentsOf: a.appendingPathComponent(rel)))) ?? [] }
    func refusal(_ body: () throws -> TweakFixer.Report) -> InstallFailure? {
        do { _ = try body(); return nil } catch let r as InstallFailure { return r } catch { return nil }
    }
    let substrateJB = "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
    let ellekitFW = "Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
    let mainExe = synthMachO(loads: ["@executable_path/Tweak.dylib", "/usr/lib/libSystem.B.dylib"], rpaths: ["@executable_path/Frameworks"])

    // Offsets that don't fit in an Int. The first segment of a dylib is __TEXT, and its file offset is 40 bytes in.
    for at in [40, 48] {
        var broken = synthMachO(filetype: MachOEdit.MH_DYLIB)
        broken.replaceSubrange((32 + at)..<(32 + at + 8), with: [UInt8](repeating: 0xFF, count: 8))
        let a = try app("offset\(at)", ["Tweak.dylib": broken])
        t.check(MachOEdit.read(a.appendingPathComponent("Tweak.dylib")) == nil, "macho: an impossible segment is refused, not a crash")
    }

    // MARK: Path rewrite: a jailbreak path the IPA carries points at the bundled copy, nothing else moves.
    do {
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, id: "/Library/MobileSubstrate/DynamicLibraries/Tweak.dylib",
                               loads: [substrateJB, "/usr/lib/libobjc.A.dylib"])
        let a = try app("rewrite", ["Syn": mainExe, "Tweak.dylib": tweak,
                                     ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)])
        let r = try TweakFixer.run(app: a, remove: [])
        let after = bytes(a, "Tweak.dylib")
        t.check(loads(a, "Tweak.dylib") == ["@rpath/CydiaSubstrate.framework/CydiaSubstrate", "/usr/lib/libobjc.A.dylib"],
                "tweaks: jailbreak substrate path rewritten to @rpath", "\(loads(a, "Tweak.dylib"))")
        t.check(r.changed == ["Tweak.dylib"], "tweaks: only the tweak dylib changed", "\(r.changed)")
        t.check(after.count == tweak.count && after[0x400...] == tweak[0x400...], "tweaks: rewrite touches the header only")
        t.check(r.notes.isEmpty, "tweaks: ElleKit-as-CydiaSubstrate gets no old-substrate note", "\(r.notes)")
        let f = MachOEdit.read(a.appendingPathComponent("Tweak.dylib"))
        t.check(f?.primary?.installName == "/Library/MobileSubstrate/DynamicLibraries/Tweak.dylib", "tweaks: install name untouched")
    }

    // A tweak made for a rootless jailbreak (/var/jb) gets our CydiaSubstrate. A dylib at the root is loaded from
    // @executable_path.
    do {
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, id: "@rpath/Tweak.dylib",
                               loads: ["/var/jb/usr/lib/libsubstrate.dylib", "/var/jb/Library/Frameworks/Helper.dylib"])
        let a = try app("rootless", ["Syn": mainExe, "Tweak.dylib": tweak, "Helper.dylib": synthMachO(filetype: MachOEdit.MH_DYLIB),
                                      ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)])
        _ = try TweakFixer.run(app: a, remove: [])
        t.check(loads(a, "Tweak.dylib") == ["@rpath/CydiaSubstrate.framework/CydiaSubstrate", "@executable_path/Helper.dylib"],
                "tweaks: rootless libsubstrate and a root dylib rewritten", "\(loads(a, "Tweak.dylib"))")
    }

    // MARK: Refusal: a non-weak jailbreak library the IPA lacks.
    do {
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, id: "@rpath/RocketLoader.dylib", loads: [substrateJB])
        let a = try app("missing", ["Syn": synthMachO(loads: ["@executable_path/RocketLoader.dylib"]), "RocketLoader.dylib": tweak])
        let r = refusal { try TweakFixer.run(app: a, remove: []) }
        t.check(r?.title == "This app needs a jailbreak", "tweaks: missing jailbreak library refused", "\(String(describing: r))")
        t.check(r?.reason.contains("RocketLoader needs CydiaSubstrate") == true && r?.reason.contains("\u{2014}") == false,
                "tweaks: refusal names the tweak and the library", r?.reason ?? "")
        t.check(bytes(a, "RocketLoader.dylib") == tweak, "tweaks: refused app left untouched")
    }

    // Weak jailbreak loads, jailbreak loads in an extension and in removed bundles are fine.
    do {
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, weak: ["/usr/lib/librocketbootstrap.dylib", substrateJB])
        let ext = synthMachO(loads: [substrateJB])
        let a = try app("weak", ["Syn": mainExe, "Tweak.dylib": tweak, "PlugIns/Share.appex/Share": ext,
                                  "PlugIns/Gone.appex/Gone": ext, "Frameworks/Unused.dylib": ext])
        let r = refusal { try TweakFixer.run(app: a, remove: ["PlugIns/Gone.appex"]) }
        t.check(r == nil, "tweaks: weak, extension-only and unloaded jailbreak loads aren't refused", "\(String(describing: r))")
        t.check(loads(a, "PlugIns/Share.appex/Share") == [substrateJB], "tweaks: extension code not rewritten")
    }

    // MARK: LC_RPATH: an @rpath load into Frameworks with no rpath gets @executable_path/Frameworks.
    do {
        let a = try app("rpath", ["Syn": synthMachO(loads: ["@rpath/Foo.framework/Foo"]),
                                   "Frameworks/Foo.framework/Foo": synthMachO(filetype: MachOEdit.MH_DYLIB, id: "@rpath/Foo.framework/Foo")])
        let r = try TweakFixer.run(app: a, remove: [])
        t.check(MachOEdit.read(a.appendingPathComponent("Syn"))?.primary?.rpaths == ["@executable_path/Frameworks"], "tweaks: rpath added", "\(r.log)")
        let b = try app("rpath-ok", ["Syn": synthMachO(loads: ["@rpath/Foo.framework/Foo"], rpaths: ["@loader_path/Frameworks"]),
                                      "Frameworks/Foo.framework/Foo": synthMachO(filetype: MachOEdit.MH_DYLIB)])
        let r2 = try TweakFixer.run(app: b, remove: [])
        t.check(r2.changed.isEmpty, "tweaks: @loader_path/Frameworks rpath already resolves, nothing added", "\(r2.changed)")
        let c = try app("swiftlibs", ["Syn": synthMachO(loads: ["@rpath/libswiftCore.dylib"], rpaths: ["/usr/lib/swift"])])
        let r3 = try TweakFixer.run(app: c, remove: [])
        t.check(r3.log.isEmpty && r3.changed.isEmpty, "tweaks: OS Swift libraries aren't flagged", "\(r3.log)")
    }

    // MARK: Free space: no room refuses by name; non-zero bytes in the gap don't count as room.
    do {
        // The new path is 16 bytes longer than /usr/lib/libsubstrate.dylib. There are 16 more after that, and the
        // signature needs those.
        let short = "/usr/lib/libsubstrate.dylib"
        let tight = synthMachO(filetype: MachOEdit.MH_DYLIB, lcPad: 16, loads: [short])
        let a = try app("tight", ["Syn": mainExe, "Tweak.dylib": tight,
                                   ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)])
        let r = refusal { try TweakFixer.run(app: a, remove: []) }
        t.check(r?.reason.contains("Tweak.dylib") == true && r?.reason.contains("no room") == true, "tweaks: full header refused by name", r?.reason ?? "nil")
        t.check(bytes(a, "Tweak.dylib") == tight, "tweaks: full header left untouched")
        let fits = synthMachO(filetype: MachOEdit.MH_DYLIB, lcPad: 32, loads: [short])
        let b = try app("fits", ["Syn": mainExe, "Tweak.dylib": fits,
                                  ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)])
        t.check(refusal { try TweakFixer.run(app: b, remove: []) } == nil, "tweaks: exactly enough room (16 + 16) fits")
        t.check(MachOEdit.read(b.appendingPathComponent("Tweak.dylib"))?.primary?.free == 0, "tweaks: 16 bytes still free for LC_CODE_SIGNATURE")
        var dirty = synthMachO(filetype: MachOEdit.MH_DYLIB, lcPad: 0x200, loads: [short])
        let tableEnd = 32 + Int(MachOEdit.u32(dirty, 20))
        dirty[tableEnd + 4] = 0xAA
        let c = try app("dirtygap", ["Syn": mainExe, "Tweak.dylib": dirty,
                                      ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)])
        t.check(refusal { try TweakFixer.run(app: c, remove: []) } != nil, "tweaks: data in the gap isn't free space")
    }

    // MARK: arm64e.old: fat arm64e slices get the pointer-auth ABI bit, in the fat entry and the slice.
    do {
        let fat = synthFat([synthMachO(filetype: MachOEdit.MH_DYLIB), synthMachO(filetype: MachOEdit.MH_DYLIB, sub: 2)])
        let thinE = synthMachO(filetype: MachOEdit.MH_DYLIB, sub: 2)
        let newE = synthFat([synthMachO(filetype: MachOEdit.MH_DYLIB), synthMachO(filetype: MachOEdit.MH_DYLIB, sub: 0x8000_0002)])
        let a = try app("arm64e", ["Syn": mainExe, "Tweak.dylib": fat, "Thin.dylib": thinE, "New.dylib": newE])
        let r = try TweakFixer.run(app: a, remove: [])
        let after = bytes(a, "Tweak.dylib")
        let slice = Int(MachOEdit.u32be(after, 8 + 20 + 8))
        t.check(MachOEdit.u32be(after, 8 + 20 + 4) == 0x8000_0002 && MachOEdit.u32(after, slice + 8) == 0x8000_0002,
                "tweaks: arm64e.old fixed in fat entry and slice header")
        t.check(MachOEdit.u32be(after, 8 + 4) == 0 && after.count == fat.count, "tweaks: arm64 slice untouched")
        var diff = 0
        for i in 0..<fat.count where fat[i] != after[i] { diff += 1 }
        t.check(diff == 2, "tweaks: arm64e.old changes exactly two bytes", "\(diff)")
        t.check(r.changed == ["Tweak.dylib"], "tweaks: thin arm64e and current-ABI arm64e untouched", "\(r.changed)")
    }

    // MARK: Old substrate: a note without ElleKit, a swap with it.
    do {
        let saurik = synthMachO(filetype: MachOEdit.MH_DYLIB, id: substrateJB, loads: ["/usr/lib/libSystem.B.dylib"])
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, loads: ["@rpath/CydiaSubstrate.framework/CydiaSubstrate"])
        let a = try app("saurik", ["Syn": mainExe, "Tweak.dylib": tweak, ellekitFW: saurik])
        let r = try TweakFixer.run(app: a, remove: [])
        t.check(r.notes.count == 1 && r.notes[0].contains("old version of Cydia Substrate") && !r.notes[0].contains("\u{2014}"),
                "tweaks: original Cydia Substrate gets a calm note", "\(r.notes)")
        let elle = root.appendingPathComponent("ellekit.dylib")
        try Data(synthMachO(filetype: MachOEdit.MH_DYLIB, id: "/usr/lib/libellekit.dylib", textSize: 0x8000)).write(to: elle)
        let b = try app("swap", ["Syn": mainExe, "Tweak.dylib": tweak, ellekitFW: saurik])
        let r2 = try TweakFixer.run(app: b, remove: [], elleKit: elle)
        let swapped = MachOEdit.read(b.appendingPathComponent(ellekitFW))
        t.check(r2.notes.isEmpty && swapped?.primary?.installName == TweakFixer.elleKitInstallName && bytes(b, ellekitFW).count == 0x8100,
                "tweaks: ElleKit swapped in with an @rpath install name", "\(r2.log)")
        // uYou changes a system function when it loads. With ElleKit the app closes, with the original it opens.
        let patcher = tweak + Array("\0_MSHookFunction\0".utf8)
        let d = try app("patcher", ["Syn": mainExe, "Tweak.dylib": patcher, ellekitFW: saurik])
        let r3 = try TweakFixer.run(app: d, remove: [], elleKit: elle)
        t.check(bytes(d, ellekitFW) == saurik && r3.changed.isEmpty && r3.notes.isEmpty && r3.log.contains { $0.contains("kept the original") },
                "tweaks: a tweak that patches functions keeps the original Cydia Substrate", "\(r3.log) \(r3.notes)")
        let e = try app("hooker", ["Syn": mainExe, "Tweak.dylib": tweak + Array("\0_MSHookMessageEx\0".utf8), "Spare.dylib": patcher, ellekitFW: saurik])
        t.check(try TweakFixer.run(app: e, remove: [], elleKit: elle).changed == [ellekitFW], "tweaks: hooking methods, or a patcher nothing loads, still gets ElleKit")
        let c = try app("unloaded", ["Syn": mainExe, ellekitFW: saurik])
        t.check(try TweakFixer.run(app: c, remove: []).notes.isEmpty, "tweaks: an unloaded old substrate gets no note")
    }

    // MARK: ElleKit added: a tweak needs Cydia Substrate and the IPA lacks it.
    let elleSynth = root.appendingPathComponent("ellekit-synth.dylib")
    try Data(synthMachO(filetype: MachOEdit.MH_DYLIB, id: "/usr/local/lib/libellekit.dylib", loads: ["/usr/lib/libSystem.B.dylib"],
                        rpaths: ["/usr/lib/swift"], textSize: 0x8000)).write(to: elleSynth)
    func plist(_ a: URL, _ rel: String) -> [String: Any] {
        (try? Data(contentsOf: a.appendingPathComponent(rel)))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
    }
    do {
        // A RocketLoader-style tweak: ElleKit goes in and the load points at it.
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, id: "@rpath/RocketLoader.dylib", loads: [substrateJB])
        let a = try app("add", ["Syn": synthMachO(loads: ["@executable_path/RocketLoader.dylib"]), "RocketLoader.dylib": tweak])
        let r = try TweakFixer.run(app: a, remove: [], elleKit: elleSynth)
        let added = MachOEdit.read(a.appendingPathComponent(ellekitFW))
        t.check(added?.primary?.installName == TweakFixer.elleKitInstallName && bytes(a, ellekitFW).count == 0x8100,
                "ElleKit: added as Frameworks/CydiaSubstrate.framework with an @rpath install name", "\(r.log)")
        t.check(loads(a, "RocketLoader.dylib") == [TweakFixer.elleKitInstallName], "ElleKit: missing substrate load rewritten",
                "\(loads(a, "RocketLoader.dylib"))")
        t.check(MachOEdit.read(a.appendingPathComponent("Syn"))?.primary?.rpaths == ["@executable_path/Frameworks"],
                "ElleKit: rpath to Frameworks added to the executable")
        let info = plist(a, "Frameworks/CydiaSubstrate.framework/Info.plist")
        t.check(info["CFBundleExecutable"] as? String == "CydiaSubstrate" && !(info["CFBundleIdentifier"] as? String ?? "").isEmpty
                && info["CFBundlePackageType"] as? String == "FMWK" && info["CFBundleVersion"] != nil,
                "ElleKit: the added framework has an Info.plist zsign can sign", "\(info)")
        t.check(r.notes == [TweakFixer.elleKitNote] && !r.notes[0].contains("\u{2014}"), "ElleKit: one calm note", "\(r.notes)")
        t.check(Set(r.changed) == ["RocketLoader.dylib", "Syn", ellekitFW], "ElleKit: changed lists the fixes", "\(r.changed)")
        t.check(bytes(a, "RocketLoader.dylib")[0x400...] == tweak[0x400...], "ElleKit: tweak rewrite touches the header only")
        let again = try TweakFixer.run(app: a, remove: [], elleKit: elleSynth)
        t.check(again.changed.isEmpty && again.notes.isEmpty, "ElleKit: a second run changes nothing", "\(again.changed) \(again.notes)")
        t.check((try fm.contentsOfDirectory(atPath: a.appendingPathComponent("Frameworks/CydiaSubstrate.framework").path)).sorted()
                    == ["CydiaSubstrate", "Info.plist"], "ElleKit: no temporary files left")
    }
    do {
        // Every way to load it: rootless, /usr/lib, a framework, or a dylib next to the app, from two files. If the
        // rpath already works, leave it.
        let one = synthMachO(filetype: MachOEdit.MH_DYLIB, loads: ["/var/jb/usr/lib/libsubstrate.dylib", "/usr/lib/libobjc.A.dylib"])
        let two = synthMachO(filetype: MachOEdit.MH_DYLIB, loads: ["@rpath/CydiaSubstrate.framework/CydiaSubstrate", "@executable_path/libsubstrate.dylib",
                                                                    "/usr/lib/libsubstrate.dylib"])
        let a = try app("add-names", ["Syn": synthMachO(loads: ["@executable_path/One.dylib", "@rpath/Two.dylib"], rpaths: ["@loader_path/Frameworks"]),
                                       "One.dylib": one, "Frameworks/Two.dylib": two])
        let r = try TweakFixer.run(app: a, remove: [], elleKit: elleSynth)
        t.check(loads(a, "One.dylib") == [TweakFixer.elleKitInstallName, "/usr/lib/libobjc.A.dylib"]
                && loads(a, "Frameworks/Two.dylib") == Array(repeating: TweakFixer.elleKitInstallName, count: 3),
                "ElleKit: every substrate name points at the added framework", "\(loads(a, "One.dylib")) \(loads(a, "Frameworks/Two.dylib"))")
        t.check(MachOEdit.read(a.appendingPathComponent("Syn"))?.primary?.rpaths == ["@loader_path/Frameworks"] && !r.changed.contains("Syn"),
                "ElleKit: an rpath already reaching Frameworks is enough", "\(r.log)")
    }
    do {
        // Weak loads too, the hook crashes without it anyway. Not in extensions though.
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, weak: [substrateJB])
        let a = try app("add-weak", ["Syn": mainExe, "Tweak.dylib": tweak])
        let r = try TweakFixer.run(app: a, remove: [], elleKit: elleSynth)
        t.check(fm.fileExists(atPath: a.appendingPathComponent(ellekitFW).path) && loads(a, "Tweak.dylib") == [TweakFixer.elleKitInstallName]
                && MachOEdit.read(a.appendingPathComponent("Tweak.dylib"))?.primary?.loads.first?.weak == true,
                "ElleKit: weak substrate load rewritten, still weak", "\(r.log)")
        let b = try app("add-ext", ["Syn": mainExe, "Tweak.dylib": synthMachO(filetype: MachOEdit.MH_DYLIB),
                                     "PlugIns/Share.appex/Share": synthMachO(loads: [substrateJB])])
        let r2 = try TweakFixer.run(app: b, remove: [], elleKit: elleSynth)
        t.check(r2.changed.isEmpty && !fm.fileExists(atPath: b.appendingPathComponent("Frameworks").path),
                "ElleKit: extension-only substrate loads add nothing", "\(r2.changed)")
    }
    do {
        // If another jailbreak library's missing as well, still refuse, and don't touch anything.
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, loads: [substrateJB, "/usr/lib/librocketbootstrap.dylib"])
        let a = try app("add-other", ["Syn": synthMachO(loads: ["@executable_path/Tweak.dylib"]), "Tweak.dylib": tweak])
        let r = refusal { try TweakFixer.run(app: a, remove: [], elleKit: elleSynth) }
        t.check(r?.title == "This app needs a jailbreak" && r?.reason.contains("Tweak needs librocketbootstrap") == true
                && r?.log.contains("CydiaSubstrate") == false,
                "ElleKit: a missing non-substrate library is still refused", "\(String(describing: r))")
        t.check(bytes(a, "Tweak.dylib") == tweak && !fm.fileExists(atPath: a.appendingPathComponent("Frameworks").path),
                "ElleKit: refused app left untouched, no ElleKit added")
        // No ElleKit to add: missing substrate is refused as before.
        let b = try app("add-none", ["Syn": synthMachO(loads: ["@executable_path/Tweak.dylib"]),
                                      "Tweak.dylib": synthMachO(filetype: MachOEdit.MH_DYLIB, loads: [substrateJB])])
        let r2 = refusal { try TweakFixer.run(app: b, remove: [], elleKit: nil) }
        t.check(r2?.reason.contains("Tweak needs CydiaSubstrate") == true, "ElleKit: without ElleKit, missing substrate refused", r2?.reason ?? "nil")
        // A tweak header with no room for the longer path: refused by name, nothing added.
        let tight = synthMachO(filetype: MachOEdit.MH_DYLIB, lcPad: 16, loads: ["/usr/lib/libsubstrate.dylib"])
        let c = try app("add-tight", ["Syn": mainExe, "Tweak.dylib": tight])
        let r3 = refusal { try TweakFixer.run(app: c, remove: [], elleKit: elleSynth) }
        t.check(r3?.reason.contains("no room") == true && bytes(c, "Tweak.dylib") == tight
                && !fm.fileExists(atPath: c.appendingPathComponent("Frameworks").path),
                "ElleKit: no room refused before anything is added", r3?.reason ?? "nil")
    }
    do {
        // If the original libsubstrate.dylib came with the tweak, swap that too. It's named after where it is.
        let saurik = synthMachO(filetype: MachOEdit.MH_DYLIB, id: "/usr/lib/libsubstrate.dylib", loads: ["/usr/lib/libSystem.B.dylib"])
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, loads: ["/usr/lib/libsubstrate.dylib"])
        let a = try app("swap-lib", ["Syn": mainExe, "Tweak.dylib": tweak, "libsubstrate.dylib": saurik])
        let r = try TweakFixer.run(app: a, remove: [], elleKit: elleSynth)
        t.check(loads(a, "Tweak.dylib") == ["@executable_path/libsubstrate.dylib"]
                && MachOEdit.read(a.appendingPathComponent("libsubstrate.dylib"))?.primary?.installName == "@executable_path/libsubstrate.dylib"
                && bytes(a, "libsubstrate.dylib").count == 0x8100 && r.notes.isEmpty && !fm.fileExists(atPath: a.appendingPathComponent("Frameworks").path),
                "ElleKit: a bundled original libsubstrate.dylib swapped in place", "\(r.log)")
    }
    do {
        // The ElleKit we ship: arm64 and arm64e, only loads system things, and has enough room for the @rpath name in
        // both.
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let real = repo.appendingPathComponent("FastSign/Sources/FastSign/ElleKit/CydiaSubstrate")
        let f = MachOEdit.read(real)
        t.check(f?.slices.count == 2 && f?.slices.contains { $0.isArm64 && !$0.isArm64e } == true && f?.slices.contains { $0.isArm64e } == true,
                "ElleKit: shipped build is fat arm64 + arm64e", real.path)
        let systemOnly = f?.slices.allSatisfy { s in
            s.loads.allSatisfy { l in l.name.hasPrefix("/usr/lib/") || l.name.hasPrefix("/System/Library/") || l.name.hasPrefix("@rpath/libswift") }
                && s.loads.allSatisfy { TweakFixer.jailbreakPath($0.name) == nil }
        } == true
        t.check(systemOnly, "ElleKit: shipped build loads only system libraries", "\(f?.primary?.loads.map(\.name) ?? [])")
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, loads: ["/var/jb/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"])
        let a = try app("add-real", ["Syn": mainExe, "Tweak.dylib": tweak])
        let r = try TweakFixer.run(app: a, remove: [], elleKit: real)
        let added = MachOEdit.read(a.appendingPathComponent(ellekitFW))
        let original = (try? [UInt8](Data(contentsOf: real))) ?? []
        let copy = bytes(a, ellekitFW)
        var diff = 0
        if copy.count == original.count, let f, let added {
            // Only the two slices' load-command tables may differ.
            var allowed = IndexSet()
            for (s, n) in zip(f.slices, added.slices) { allowed.insert(integersIn: s.offset..<(s.offset + max(s.limit, n.tableEnd))) }
            for i in 0..<copy.count where copy[i] != original[i] && !allowed.contains(i) { diff += 1 }
        } else { diff = -1 }
        t.check(added?.slices.count == 2 && added?.slices.allSatisfy { $0.installName == TweakFixer.elleKitInstallName } == true
                && diff == 0 && r.notes == [TweakFixer.elleKitNote],
                "ElleKit: shipped build added with the @rpath name in both slices, code untouched", "diff \(diff) \(r.log)")
    }

    // MARK: Determinism: the same input gives the same bytes.
    do {
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, loads: [substrateJB, "/var/jb/usr/lib/libsubstrate.dylib"])
        let fat = synthFat([synthMachO(filetype: MachOEdit.MH_DYLIB), synthMachO(filetype: MachOEdit.MH_DYLIB, sub: 2)])
        let files = ["Syn": synthMachO(loads: ["@executable_path/Tweak.dylib", "@rpath/F.dylib"]), "Tweak.dylib": tweak,
                     "Frameworks/F.dylib": fat, ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)]
        let a = try app("det1", files), b = try app("det2", files)
        let ra = try TweakFixer.run(app: a, remove: []), rb = try TweakFixer.run(app: b, remove: [])
        t.check(ra.log == rb.log && files.keys.allSatisfy { bytes(a, $0) == bytes(b, $0) }, "tweaks: deterministic output")
        let again = try TweakFixer.run(app: a, remove: [])
        t.check(again.changed.isEmpty, "tweaks: a second run changes nothing", "\(again.changed)")
    }

    // Garbage that looks like Mach-O is left alone, never crashes.
    do {
        var junk = synthMachO(filetype: MachOEdit.MH_DYLIB)
        junk.replaceSubrange(20..<24, with: MachOEdit.le(0xFFFF_FF00))
        let a = try app("junk", ["Syn": mainExe, "Tweak.dylib": junk, "Short.dylib": [0xCF, 0xFA, 0xED, 0xFE],
                                  "FakeFat.dylib": MachOEdit.be(0xCAFE_BABE) + MachOEdit.be(2) + [UInt8](repeating: 0xFF, count: 64)])
        let r = refusal { try TweakFixer.run(app: a, remove: []) }
        t.check(r == nil && bytes(a, "Tweak.dylib") == junk, "tweaks: unparseable Mach-Os skipped untouched")
    }

    // MARK: Bundle hygiene: removed and listed, or refused, before zsign sees them.
    do {
        func info(_ exe: String?, _ extra: [String: Any] = [:]) -> [UInt8] {
            var d: [String: Any] = ["CFBundleIdentifier": "com.fastsign.syn.x"]
            if let exe { d["CFBundleExecutable"] = exe }
            d.merge(extra) { $1 }
            return [UInt8](try! PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0))
        }
        let dylib = synthMachO(filetype: MachOEdit.MH_DYLIB)
        let a = try app("hygiene", [
            "Syn": mainExe, "Tweak.dylib": dylib,
            "Syn.app.dSYM/Contents/Resources/DWARF/Syn": synthMachO(filetype: 0xA),
            "PlugIns/NoPlist.appex/NoPlist": synthMachO(),
            "PlugIns/Empty.appex/Info.plist": info("Empty"), "PlugIns/Empty.appex/Empty": [],
            "PlugIns/Good.appex/Info.plist": info("Good"), "PlugIns/Good.appex/Good": synthMachO(),
            "Watch/W.app/W": synthMachO(),
            "Frameworks/Zero.framework/Info.plist": info("Zero"), "Frameworks/Zero.framework/Zero": [],
            "Frameworks/Script.framework/Info.plist": info("Script"), "Frameworks/Script.framework/Script": Array("#!/bin/sh\n".utf8),
            "Frameworks/Res.framework/Assets.car": [1, 2, 3],
            "Frameworks/Ok.framework/Info.plist": info("Ok"), "Frameworks/Ok.framework/Ok": dylib,
            "_CodeSignature/CodeResources": [1], "_CodeSignature/ResourceRules": [1], "_MASReceipt/receipt": [1],
            "Frameworks/Ok.framework/CodeResources": [1], "Data/CodeResources": [1],
            "Code.bundle/Info.plist": info("Code"), "Code.bundle/Code": dylib, "Code.bundle/CodeResources": [1],
            "Plain.bundle/Info.plist": info(nil), "Plain.bundle/CodeResources": [1],
            "Frameworks/Ok.framework/_CodeSignature/CodeResources": [1], "Frameworks/Ok.framework/_CodeSignature/CodeDirectory": [1],
        ])
        try fm.createSymbolicLink(atPath: a.appendingPathComponent("CodeResources").path, withDestinationPath: "nowhere")
        let r = try BundleHygiene.clean(app: a)
        let gone = ["PlugIns/Empty.appex", "PlugIns/NoPlist.appex", "Syn.app.dSYM",
                    "Frameworks/Script.framework", "Frameworks/Zero.framework",
                    "_CodeSignature/ResourceRules", "Frameworks/Ok.framework/_CodeSignature/CodeDirectory",
                    "CodeResources", "_MASReceipt", "Frameworks/Ok.framework/CodeResources", "Code.bundle/CodeResources"]
        t.check(r.removed.sorted() == gone.sorted(), "hygiene: dSYM, plist-less and empty bundles removed", "\(r.removed)")
        t.check(gone.allSatisfy { !fm.fileExists(atPath: a.appendingPathComponent($0).path) }, "hygiene: removed from disk")
        t.check(["PlugIns/Good.appex/Good", "Frameworks/Ok.framework/Ok", "Frameworks/Res.framework/Assets.car",
                 "Data/CodeResources", "Plain.bundle/CodeResources", "_CodeSignature/CodeResources", "Frameworks/Ok.framework/_CodeSignature/CodeResources"].allSatisfy {
            fm.fileExists(atPath: a.appendingPathComponent($0).path) }, "hygiene: good and resource-only bundles kept")
        t.check(r.notes.count == 4 && r.notes.allSatisfy { $0.hasPrefix("Removed ") && !$0.contains("\u{2014}") },
                "hygiene: every removal the user should know about is listed", "\(r.notes)")
        t.check(fm.fileExists(atPath: a.appendingPathComponent("Watch/W.app/W").path), "hygiene: Watch apps left for the signer to drop")
        t.check(r.notes.contains { $0.contains("NoPlist.appex") && $0.contains("no Info.plist") }, "hygiene: plist-less extension named")

        let b = try app("hygiene-main", ["Syn": []])
        let rb: InstallFailure?
        do { _ = try BundleHygiene.clean(app: b); rb = nil } catch let e as InstallFailure { rb = e }
        t.check(rb?.title == "This app is damaged" && rb?.reason.contains("main code file") == true, "hygiene: empty main executable refused", "\(String(describing: rb))")
        let c = try app("hygiene-fw", ["Syn": mainExe, "Frameworks/Bare.framework/Bare": dylib])
        let rc: InstallFailure?
        do { _ = try BundleHygiene.clean(app: c); rc = nil } catch let e as InstallFailure { rc = e }
        t.check(rc?.reason.contains("Bare.framework") == true && rc?.reason.contains("no Info.plist") == true, "hygiene: framework code without Info.plist refused by name", "\(String(describing: rc))")
    }

    // MARK: Nested bundles get the main app's version keys and a name; binary plists stay binary.
    do {
        let mainInfo: [String: Any] = ["CFBundleIdentifier": "com.fastsign.syn", "CFBundleExecutable": "Syn",
                                       "CFBundleVersion": "42", "CFBundleShortVersionString": "4.2"]
        let a = try app("b24", ["Syn": mainExe])
        try writePlist(mainInfo, a.appendingPathComponent("Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.share", "CFBundleExecutable": "Share"],
                       a.appendingPathComponent("PlugIns/Share.appex/Info.plist"), .binary)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.w", "CFBundleVersion": "7", "CFBundleName": "W"],
                       a.appendingPathComponent("PlugIns/Kept.appex/Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.gone"], a.appendingPathComponent("PlugIns/Gone.appex/Info.plist"), .xml)
        let log = try BundleHygiene.fillVersions(app: a, remove: ["PlugIns/Gone.appex"])
        let share = try readPlist(a.appendingPathComponent("PlugIns/Share.appex/Info.plist"))
        t.check(share.dict["CFBundleVersion"] as? String == "42" && share.dict["CFBundleShortVersionString"] as? String == "4.2"
                && share.dict["CFBundleName"] as? String == "Share" && share.binary, "nested plists: missing keys filled, binary kept", "\(share.dict)")
        let kept = try readPlist(a.appendingPathComponent("PlugIns/Kept.appex/Info.plist"))
        t.check(kept.dict["CFBundleVersion"] as? String == "7" && kept.dict["CFBundleShortVersionString"] as? String == "4.2",
                "nested plists: existing CFBundleVersion kept", "\(kept.dict)")
        t.check(try readPlist(a.appendingPathComponent("PlugIns/Gone.appex/Info.plist")).dict.count == 1, "nested plists: removed bundles untouched")
        t.check(log.count == 2, "nested plists: one log line per changed bundle", "\(log)")
        let again = try BundleHygiene.fillVersions(app: a, remove: [])
        t.check(again.count == 1 && again[0].contains("Gone.appex"), "nested plists: idempotent", "\(again)")
    }
    try? fm.removeItem(at: root)
}
