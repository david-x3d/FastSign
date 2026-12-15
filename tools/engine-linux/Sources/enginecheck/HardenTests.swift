import Foundation

// Tests for the harden branch (B7 and friends). Called from runTests with one line.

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
    func refusal(_ body: () throws -> TweakFixer.Report) -> TweakFixer.Refusal? {
        do { _ = try body(); return nil } catch let r as TweakFixer.Refusal { return r } catch { return nil }
    }
    let substrateJB = "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
    let ellekitFW = "Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
    let mainExe = synthMachO(loads: ["@executable_path/Tweak.dylib", "/usr/lib/libSystem.B.dylib"], rpaths: ["@executable_path/Frameworks"])

    // MARK: B7 path rewrite: a jailbreak path the IPA carries points at the bundled copy, nothing else moves.
    do {
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, id: "/Library/MobileSubstrate/DynamicLibraries/Tweak.dylib",
                               loads: [substrateJB, "/usr/lib/libobjc.A.dylib"])
        let a = try app("rewrite", ["Syn": mainExe, "Tweak.dylib": tweak,
                                     ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)])
        let r = try TweakFixer.run(app: a, remove: [])
        let after = bytes(a, "Tweak.dylib")
        t.check(loads(a, "Tweak.dylib") == ["@rpath/CydiaSubstrate.framework/CydiaSubstrate", "/usr/lib/libobjc.A.dylib"],
                "B7: jailbreak substrate path rewritten to @rpath", "\(loads(a, "Tweak.dylib"))")
        t.check(r.changed == ["Tweak.dylib"], "B7: only the tweak dylib changed", "\(r.changed)")
        t.check(after.count == tweak.count && after[0x400...] == tweak[0x400...], "B7: rewrite touches the header only")
        t.check(r.notes.isEmpty, "B7: ElleKit-as-CydiaSubstrate gets no old-substrate note", "\(r.notes)")
        let f = MachOEdit.read(a.appendingPathComponent("Tweak.dylib"))
        t.check(f?.primary?.installName == "/Library/MobileSubstrate/DynamicLibraries/Tweak.dylib", "B7: install name untouched")
    }

    // Rootless (/var/jb) libsubstrate maps to the bundled CydiaSubstrate framework; a root dylib gets @executable_path.
    do {
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, id: "@rpath/Tweak.dylib",
                               loads: ["/var/jb/usr/lib/libsubstrate.dylib", "/var/jb/Library/Frameworks/Helper.dylib"])
        let a = try app("rootless", ["Syn": mainExe, "Tweak.dylib": tweak, "Helper.dylib": synthMachO(filetype: MachOEdit.MH_DYLIB),
                                      ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)])
        _ = try TweakFixer.run(app: a, remove: [])
        t.check(loads(a, "Tweak.dylib") == ["@rpath/CydiaSubstrate.framework/CydiaSubstrate", "@executable_path/Helper.dylib"],
                "B7: rootless libsubstrate and a root dylib rewritten", "\(loads(a, "Tweak.dylib"))")
    }

    // MARK: B7 refusal: a non-weak jailbreak library the IPA lacks (instagram-pp's RocketLoader case).
    do {
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, id: "@rpath/RocketLoader.dylib", loads: [substrateJB])
        let a = try app("missing", ["Syn": synthMachO(loads: ["@executable_path/RocketLoader.dylib"]), "RocketLoader.dylib": tweak])
        let r = refusal { try TweakFixer.run(app: a, remove: []) }
        t.check(r?.title == "This app needs a jailbreak", "B7: missing jailbreak library refused", "\(String(describing: r))")
        t.check(r?.reason.contains("RocketLoader needs CydiaSubstrate") == true && r?.reason.contains("\u{2014}") == false,
                "B7: refusal names the tweak and the library", r?.reason ?? "")
        t.check(bytes(a, "RocketLoader.dylib") == tweak, "B7: refused app left untouched")
    }

    // Weak jailbreak loads, jailbreak loads in an extension and in removed bundles are fine.
    do {
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, weak: ["/usr/lib/librocketbootstrap.dylib", substrateJB])
        let ext = synthMachO(loads: [substrateJB])
        let a = try app("weak", ["Syn": mainExe, "Tweak.dylib": tweak, "PlugIns/Share.appex/Share": ext,
                                  "PlugIns/Gone.appex/Gone": ext, "Frameworks/Unused.dylib": ext])
        let r = refusal { try TweakFixer.run(app: a, remove: ["PlugIns/Gone.appex"]) }
        t.check(r == nil, "B7: weak, extension-only and unloaded jailbreak loads aren't refused", "\(String(describing: r))")
        t.check(loads(a, "PlugIns/Share.appex/Share") == [substrateJB], "B7: extension code not rewritten")
    }

    // MARK: B7 LC_RPATH: an @rpath load into Frameworks with no rpath gets @executable_path/Frameworks.
    do {
        let a = try app("rpath", ["Syn": synthMachO(loads: ["@rpath/Foo.framework/Foo"]),
                                   "Frameworks/Foo.framework/Foo": synthMachO(filetype: MachOEdit.MH_DYLIB, id: "@rpath/Foo.framework/Foo")])
        let r = try TweakFixer.run(app: a, remove: [])
        t.check(MachOEdit.read(a.appendingPathComponent("Syn"))?.primary?.rpaths == ["@executable_path/Frameworks"], "B7: rpath added", "\(r.log)")
        let b = try app("rpath-ok", ["Syn": synthMachO(loads: ["@rpath/Foo.framework/Foo"], rpaths: ["@loader_path/Frameworks"]),
                                      "Frameworks/Foo.framework/Foo": synthMachO(filetype: MachOEdit.MH_DYLIB)])
        let r2 = try TweakFixer.run(app: b, remove: [])
        t.check(r2.changed.isEmpty, "B7: @loader_path/Frameworks rpath already resolves, nothing added", "\(r2.changed)")
        let c = try app("swiftlibs", ["Syn": synthMachO(loads: ["@rpath/libswiftCore.dylib"], rpaths: ["/usr/lib/swift"])])
        let r3 = try TweakFixer.run(app: c, remove: [])
        t.check(r3.log.isEmpty && r3.changed.isEmpty, "B7: OS Swift libraries aren't flagged", "\(r3.log)")
    }

    // MARK: B7 free space: no room refuses by name; non-zero bytes in the gap don't count as room.
    do {
        // /usr/lib/libsubstrate.dylib (56-byte command) to @rpath/CydiaSubstrate.framework/CydiaSubstrate (72) grows
        // by 16 bytes; 16 more stay free for the signature.
        let short = "/usr/lib/libsubstrate.dylib"
        let tight = synthMachO(filetype: MachOEdit.MH_DYLIB, lcPad: 16, loads: [short])
        let a = try app("tight", ["Syn": mainExe, "Tweak.dylib": tight,
                                   ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)])
        let r = refusal { try TweakFixer.run(app: a, remove: []) }
        t.check(r?.reason.contains("Tweak.dylib") == true && r?.reason.contains("no room") == true, "B7: full header refused by name", r?.reason ?? "nil")
        t.check(bytes(a, "Tweak.dylib") == tight, "B7: full header left untouched")
        let fits = synthMachO(filetype: MachOEdit.MH_DYLIB, lcPad: 32, loads: [short])
        let b = try app("fits", ["Syn": mainExe, "Tweak.dylib": fits,
                                  ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)])
        t.check(refusal { try TweakFixer.run(app: b, remove: []) } == nil, "B7: exactly enough room (16 + 16) fits")
        t.check(MachOEdit.read(b.appendingPathComponent("Tweak.dylib"))?.primary?.free == 0, "B7: 16 bytes still free for LC_CODE_SIGNATURE")
        var dirty = synthMachO(filetype: MachOEdit.MH_DYLIB, lcPad: 0x200, loads: [short])
        let tableEnd = 32 + Int(MachOEdit.u32(dirty, 20))
        dirty[tableEnd + 4] = 0xAA
        let c = try app("dirtygap", ["Syn": mainExe, "Tweak.dylib": dirty,
                                      ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)])
        t.check(refusal { try TweakFixer.run(app: c, remove: []) } != nil, "B7: data in the gap isn't free space")
    }

    // MARK: B7 arm64e.old: fat arm64e slices get the pointer-auth ABI bit, in the fat entry and the slice.
    do {
        let fat = synthFat([synthMachO(filetype: MachOEdit.MH_DYLIB), synthMachO(filetype: MachOEdit.MH_DYLIB, sub: 2)])
        let thinE = synthMachO(filetype: MachOEdit.MH_DYLIB, sub: 2)
        let newE = synthFat([synthMachO(filetype: MachOEdit.MH_DYLIB), synthMachO(filetype: MachOEdit.MH_DYLIB, sub: 0x8000_0002)])
        let a = try app("arm64e", ["Syn": mainExe, "Tweak.dylib": fat, "Thin.dylib": thinE, "New.dylib": newE])
        let r = try TweakFixer.run(app: a, remove: [])
        let after = bytes(a, "Tweak.dylib")
        let slice = Int(MachOEdit.u32be(after, 8 + 20 + 8))
        t.check(MachOEdit.u32be(after, 8 + 20 + 4) == 0x8000_0002 && MachOEdit.u32(after, slice + 8) == 0x8000_0002,
                "B7: arm64e.old fixed in fat entry and slice header")
        t.check(MachOEdit.u32be(after, 8 + 4) == 0 && after.count == fat.count, "B7: arm64 slice untouched")
        var diff = 0
        for i in 0..<fat.count where fat[i] != after[i] { diff += 1 }
        t.check(diff == 2, "B7: arm64e.old changes exactly two bytes", "\(diff)")
        t.check(r.changed == ["Tweak.dylib"], "B7: thin arm64e and current-ABI arm64e untouched", "\(r.changed)")
    }

    // MARK: B7 old substrate: a note without ElleKit, a swap with it.
    do {
        let saurik = synthMachO(filetype: MachOEdit.MH_DYLIB, id: substrateJB, loads: ["/usr/lib/libSystem.B.dylib"])
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, loads: ["@rpath/CydiaSubstrate.framework/CydiaSubstrate"])
        let a = try app("saurik", ["Syn": mainExe, "Tweak.dylib": tweak, ellekitFW: saurik])
        let r = try TweakFixer.run(app: a, remove: [])
        t.check(r.notes.count == 1 && r.notes[0].contains("old version of Cydia Substrate") && !r.notes[0].contains("\u{2014}"),
                "B7: original Cydia Substrate gets a calm note", "\(r.notes)")
        let elle = root.appendingPathComponent("ellekit.dylib")
        try Data(synthMachO(filetype: MachOEdit.MH_DYLIB, id: "/usr/lib/libellekit.dylib", textSize: 0x8000)).write(to: elle)
        let b = try app("swap", ["Syn": mainExe, "Tweak.dylib": tweak, ellekitFW: saurik])
        let r2 = try TweakFixer.run(app: b, remove: [], elleKit: elle)
        let swapped = MachOEdit.read(b.appendingPathComponent(ellekitFW))
        t.check(r2.notes.isEmpty && swapped?.primary?.installName == TweakFixer.elleKitInstallName && bytes(b, ellekitFW).count == 0x8100,
                "B7: ElleKit swapped in with an @rpath install name", "\(r2.log)")
        let c = try app("unloaded", ["Syn": mainExe, ellekitFW: saurik])
        t.check(try TweakFixer.run(app: c, remove: []).notes.isEmpty, "B7: an unloaded old substrate gets no note")
    }

    // MARK: B7 determinism: the same input gives the same bytes.
    do {
        let tweak = synthMachO(filetype: MachOEdit.MH_DYLIB, loads: [substrateJB, "/var/jb/usr/lib/libsubstrate.dylib"])
        let fat = synthFat([synthMachO(filetype: MachOEdit.MH_DYLIB), synthMachO(filetype: MachOEdit.MH_DYLIB, sub: 2)])
        let files = ["Syn": synthMachO(loads: ["@executable_path/Tweak.dylib", "@rpath/F.dylib"]), "Tweak.dylib": tweak,
                     "Frameworks/F.dylib": fat, ellekitFW: synthMachO(filetype: MachOEdit.MH_DYLIB, id: TweakFixer.elleKitInstallName)]
        let a = try app("det1", files), b = try app("det2", files)
        let ra = try TweakFixer.run(app: a, remove: []), rb = try TweakFixer.run(app: b, remove: [])
        t.check(ra.log == rb.log && files.keys.allSatisfy { bytes(a, $0) == bytes(b, $0) }, "B7: deterministic output")
        let again = try TweakFixer.run(app: a, remove: [])
        t.check(again.changed.isEmpty, "B7: a second run changes nothing", "\(again.changed)")
    }

    // Garbage that looks like Mach-O is left alone, never crashes.
    do {
        var junk = synthMachO(filetype: MachOEdit.MH_DYLIB)
        junk.replaceSubrange(20..<24, with: MachOEdit.le(0xFFFF_FF00))
        let a = try app("junk", ["Syn": mainExe, "Tweak.dylib": junk, "Short.dylib": [0xCF, 0xFA, 0xED, 0xFE],
                                  "FakeFat.dylib": MachOEdit.be(0xCAFE_BABE) + MachOEdit.be(2) + [UInt8](repeating: 0xFF, count: 64)])
        let r = refusal { try TweakFixer.run(app: a, remove: []) }
        t.check(r == nil && bytes(a, "Tweak.dylib") == junk, "B7: unparseable Mach-Os skipped untouched")
    }
    try? fm.removeItem(at: root)
}
