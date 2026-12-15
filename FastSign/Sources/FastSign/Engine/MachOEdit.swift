import Foundation

/// Load-command reading and editing for the tweak fixes. Pure Foundation, so it runs in tools/engine-linux.
///
/// Only headers are read and written (a 200 MB executable costs a few KB). An edit rebuilds a slice's load-command
/// table in place: commands may move within the table (nothing points at a load command by offset), the table may
/// grow only into free space before the first section or segment data that reads as zeros on disk, and 16 bytes stay
/// free for LC_CODE_SIGNATURE when the slice has none yet (zsign adds it, B30). Anything that doesn't fit throws;
/// nothing is ever written past the free space.
enum MachOEdit {
    struct Failure: Error, CustomStringConvertible {
        var reason: String
        var description: String { reason }
    }

    static let LC_SEGMENT: UInt32 = 0x1, LC_SEGMENT_64: UInt32 = 0x19
    static let LC_LOAD_DYLIB: UInt32 = 0xC, LC_ID_DYLIB: UInt32 = 0xD
    static let LC_LOAD_WEAK_DYLIB: UInt32 = 0x8000_0018, LC_REEXPORT_DYLIB: UInt32 = 0x8000_001F
    static let LC_LAZY_LOAD_DYLIB: UInt32 = 0x20, LC_LOAD_UPWARD_DYLIB: UInt32 = 0x8000_0023
    static let LC_RPATH: UInt32 = 0x8000_001C, LC_CODE_SIGNATURE: UInt32 = 0x1D
    static let loadCommands: Set<UInt32> = [LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LAZY_LOAD_DYLIB, LC_LOAD_UPWARD_DYLIB]
    static let CPU_TYPE_ARM64: UInt32 = 0x0100_000C
    static let CPU_SUBTYPE_ARM64E: UInt32 = 2
    static let CPU_SUBTYPE_PTRAUTH_ABI: UInt32 = 0x8000_0000
    static let MH_EXECUTE: UInt32 = 2, MH_DYLIB: UInt32 = 6, MH_BUNDLE: UInt32 = 8

    struct Command {
        var cmd: UInt32
        var bytes: [UInt8]
        /// The string a dylib or rpath command carries.
        var string: String? {
            guard MachOEdit.loadCommands.contains(cmd) || cmd == MachOEdit.LC_ID_DYLIB || cmd == MachOEdit.LC_RPATH,
                  bytes.count >= 12 else { return nil }
            let at = Int(MachOEdit.u32(bytes, 8))
            guard at < bytes.count else { return nil }
            let end = bytes[at...].firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes[at..<end], as: UTF8.self)
        }
        var isWeak: Bool { cmd == MachOEdit.LC_LOAD_WEAK_DYLIB }
        var isLoad: Bool { MachOEdit.loadCommands.contains(cmd) }
    }

    struct Slice {
        var offset: Int              // in the file
        var size: Int
        var is64: Bool
        var cputype: UInt32
        var cpusubtype: UInt32
        var filetype: UInt32
        var commands: [Command]
        var tableEnd: Int            // header + sizeofcmds, relative to the slice
        var limit: Int               // end of the zeroed free space, relative to the slice
        var dirty = false
        var dirtyEnd = 0             // bytes from the slice start that must be written back
        var headerSize: Int { is64 ? 32 : 28 }
        var hasSignature: Bool { commands.contains { $0.cmd == MachOEdit.LC_CODE_SIGNATURE } }
        var loads: [(name: String, weak: Bool)] {
            commands.filter(\.isLoad).compactMap { c in c.string.map { ($0, c.isWeak) } }
        }
        var rpaths: [String] { commands.filter { $0.cmd == MachOEdit.LC_RPATH }.compactMap(\.string) }
        var installName: String? { commands.first { $0.cmd == MachOEdit.LC_ID_DYLIB }?.string }
        var isArm64: Bool { cputype == MachOEdit.CPU_TYPE_ARM64 }
        var isArm64e: Bool { isArm64 && (cpusubtype & 0xFF) == MachOEdit.CPU_SUBTYPE_ARM64E }
        /// Free bytes after the table, less the code-signature reserve.
        var free: Int { limit - tableEnd - (hasSignature ? 0 : 16) }
    }

    struct FatArch { var cputype: UInt32; var cpusubtype: UInt32; var offset: Int; var size: Int }

    struct File {
        var fat: [FatArch]           // empty for a thin file
        var fatDirty = false
        var slices: [Slice]
        var dirty: Bool { fatDirty || slices.contains(where: \.dirty) }
        /// What a third-party process loads: the arm64 slice, else the first.
        var primary: Slice? { slices.first { $0.isArm64 && !$0.isArm64e } ?? slices.first }
    }

    static func u32(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
    }
    static func u32be(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) << 24 | UInt32(b[at + 1]) << 16 | UInt32(b[at + 2]) << 8 | UInt32(b[at + 3])
    }
    static func u64(_ b: [UInt8], _ at: Int) -> UInt64 { UInt64(u32(b, at)) | UInt64(u32(b, at + 4)) << 32 }
    static func le(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)] }
    static func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    /// Reads `count` bytes at `offset`, nil when short.
    private static func read(_ h: FileHandle, _ offset: Int, _ count: Int) -> [UInt8]? {
        guard count >= 0 else { return nil }
        if count == 0 { return [] }
        do {
            try h.seek(toOffset: UInt64(offset))
            guard let d = try h.read(upToCount: count), d.count == count else { return nil }
            return [UInt8](d)
        } catch { return nil }
    }

    private static func fileSize(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Whether the file starts with a Mach-O or fat magic (cheap, 4 bytes).
    static func looksLikeMachO(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let b = read(h, 0, 4) else { return false }
        let m = u32(b, 0)
        return m == 0xFEED_FACF || m == 0xFEED_FACE || u32be(b, 0) == 0xCAFE_BABE
    }

    /// Parses the headers of a thin or fat (FAT_MAGIC) Mach-O. nil when it isn't one or any header doesn't hold up.
    static func read(_ url: URL) -> File? {
        let total = fileSize(url)
        guard total >= 28, let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let head = read(h, 0, 8) else { return nil }
        if u32be(head, 0) == 0xCAFE_BABE {
            let n = Int(u32be(head, 4))
            guard n >= 1, n <= 32, let table = read(h, 8, n * 20) else { return nil }
            var fat: [FatArch] = []
            var slices: [Slice] = []
            for i in 0..<n {
                let e = i * 20
                let off = Int(u32be(table, e + 8)), size = Int(u32be(table, e + 12))
                guard off >= 8 + n * 20, size >= 28, off + size <= total, let s = slice(h, off, size) else { return nil }
                fat.append(FatArch(cputype: u32be(table, e), cpusubtype: u32be(table, e + 4), offset: off, size: size))
                slices.append(s)
            }
            return File(fat: fat, slices: slices)
        }
        guard let s = slice(h, 0, total) else { return nil }
        return File(fat: [], slices: [s])
    }

    private static func slice(_ h: FileHandle, _ off: Int, _ size: Int) -> Slice? {
        guard let hb = read(h, off, 28) else { return nil }
        let magic = u32(hb, 0)
        guard magic == 0xFEED_FACF || magic == 0xFEED_FACE else { return nil }
        let is64 = magic == 0xFEED_FACF
        let hdr = is64 ? 32 : 28
        let ncmds = Int(u32(hb, 16)), sizeofcmds = Int(u32(hb, 20))
        guard hdr + sizeofcmds <= size, ncmds <= 4096, sizeofcmds <= 1 << 20,
              let table = read(h, off + hdr, sizeofcmds) else { return nil }
        var cmds: [Command] = []
        var p = 0
        var limit = size
        for _ in 0..<ncmds {
            guard p + 8 <= sizeofcmds else { return nil }
            let cmd = u32(table, p), cs = Int(u32(table, p + 4))
            guard cs >= 8, p + cs <= sizeofcmds else { return nil }
            let body = Array(table[p..<(p + cs)])
            if cmd == LC_SEGMENT_64 || cmd == LC_SEGMENT {
                let w = cmd == LC_SEGMENT_64
                guard body.count >= (w ? 72 : 56) else { return nil }
                let fileoff = w ? Int(u64(body, 40)) : Int(u32(body, 32))
                let filesize = w ? Int(u64(body, 48)) : Int(u32(body, 36))
                if fileoff > 0, filesize > 0 { limit = min(limit, fileoff) }
                let nsects = Int(u32(body, w ? 64 : 48))
                let s0 = w ? 72 : 56, ss = w ? 80 : 68, offAt = w ? 48 : 40, flagsAt = w ? 64 : 56
                for j in 0..<nsects {
                    let sp = s0 + j * ss
                    guard sp + ss <= body.count else { return nil }
                    let soff = Int(u32(body, sp + offAt))
                    let type = u32(body, sp + flagsAt) & 0xFF
                    // Zero-fill sections (S_ZEROFILL, S_GB_ZEROFILL, S_THREAD_LOCAL_ZEROFILL) have no file data.
                    if soff > 0, type != 0x1, type != 0xC, type != 0x12 { limit = min(limit, soff) }
                }
            }
            cmds.append(Command(cmd: cmd, bytes: body))
            p += cs
        }
        guard limit >= hdr + sizeofcmds else { return nil }
        // The free space only counts while it reads as zeros: anything else there is data we don't understand.
        let gap = min(limit - hdr - sizeofcmds, 64 << 10)
        limit = hdr + sizeofcmds + gap
        if gap > 0 {
            guard let bytes = read(h, off + hdr + sizeofcmds, gap) else { return nil }
            if let used = bytes.firstIndex(where: { $0 != 0 }) { limit = hdr + sizeofcmds + used }
        }
        return Slice(offset: off, size: size, is64: is64, cputype: u32(hb, 4), cpusubtype: u32(hb, 8),
                     filetype: u32(hb, 12), commands: cmds, tableEnd: hdr + sizeofcmds, limit: limit)
    }

    /// A dylib or rpath command carrying `string`, padded to the slice's alignment, timestamps and versions copied
    /// from `like`.
    static func command(_ cmd: UInt32, string: String, like: Command?, is64: Bool) -> Command {
        let align = is64 ? 8 : 4
        let header = cmd == LC_RPATH ? 12 : 24
        let s = Array(string.utf8) + [0]
        let total = (header + s.count + align - 1) / align * align
        var b = [UInt8](repeating: 0, count: total)
        b.replaceSubrange(0..<4, with: le(cmd))
        b.replaceSubrange(4..<8, with: le(UInt32(total)))
        b.replaceSubrange(8..<12, with: le(UInt32(header)))
        if header == 24 {
            if let like, like.bytes.count >= 24 { b.replaceSubrange(12..<24, with: like.bytes[12..<24]) }
            else { b.replaceSubrange(16..<24, with: le(0x10000) + le(0x10000)) }
        }
        b.replaceSubrange(header..<(header + s.count), with: s)
        return Command(cmd: cmd, bytes: b)
    }

    /// Sets a slice's new load-command table. Throws when it doesn't fit in front of the first section (keeping 16
    /// bytes for LC_CODE_SIGNATURE when the slice has none).
    static func replaceCommands(_ file: inout File, slice index: Int, with commands: [Command]) throws {
        var s = file.slices[index]
        let size = commands.reduce(0) { $0 + $1.bytes.count }
        let reserve = commands.contains { $0.cmd == LC_CODE_SIGNATURE } ? 0 : 16
        guard s.headerSize + size + reserve <= s.limit else {
            let grow = size - (s.tableEnd - s.headerSize)
            throw Failure(reason: "its header has no room for the change (needs \(grow) more bytes, has \(max(0, s.free)))")
        }
        s.dirtyEnd = max(s.dirtyEnd, s.tableEnd, s.headerSize + size)
        s.commands = commands
        s.tableEnd = s.headerSize + size
        s.dirty = true
        file.slices[index] = s
    }

    /// Rewrites one load path in every slice. Returns how many slices changed.
    @discardableResult
    static func rewriteLoad(_ file: inout File, from old: String, to new: String) throws -> Int {
        var n = 0
        for i in file.slices.indices {
            let s = file.slices[i]
            var changed = false
            let cmds = s.commands.map { c -> Command in
                guard c.isLoad, c.string == old else { return c }
                changed = true
                return command(c.cmd, string: new, like: c, is64: s.is64)
            }
            if changed { try replaceCommands(&file, slice: i, with: cmds); n += 1 }
        }
        return n
    }

    /// Sets the install name (LC_ID_DYLIB) in every slice that has one.
    static func setInstallName(_ file: inout File, to new: String) throws {
        for i in file.slices.indices {
            let s = file.slices[i]
            guard s.installName != nil, s.installName != new else { continue }
            let cmds = s.commands.map { c in c.cmd == LC_ID_DYLIB ? command(c.cmd, string: new, like: c, is64: s.is64) : c }
            try replaceCommands(&file, slice: i, with: cmds)
        }
    }

    /// Adds an LC_RPATH to every slice that lacks it, after the last existing one (else at the end).
    static func addRpath(_ file: inout File, _ path: String) throws {
        for i in file.slices.indices {
            let s = file.slices[i]
            guard !s.rpaths.contains(path) else { continue }
            var cmds = s.commands
            let at = (cmds.lastIndex { $0.cmd == LC_RPATH }).map { $0 + 1 } ?? cmds.count
            cmds.insert(command(LC_RPATH, string: path, like: nil, is64: s.is64), at: at)
            try replaceCommands(&file, slice: i, with: cmds)
        }
    }

    /// LiveContainer's and Feather's iOS 26 fix: a fat arm64e slice without the pointer-auth ABI bit
    /// (`arm64e.old`) gets CPU_SUBTYPE_PTRAUTH_ABI in its fat entry and its own header. Returns whether anything changed.
    static func fixLegacyArm64e(_ file: inout File) -> Bool {
        var changed = false
        for i in file.fat.indices where file.fat[i].cputype == CPU_TYPE_ARM64 && file.fat[i].cpusubtype == CPU_SUBTYPE_ARM64E {
            file.fat[i].cpusubtype |= CPU_SUBTYPE_PTRAUTH_ABI
            file.slices[i].cpusubtype |= CPU_SUBTYPE_PTRAUTH_ABI
            file.slices[i].dirty = true
            file.slices[i].dirtyEnd = max(file.slices[i].dirtyEnd, file.slices[i].tableEnd)
            file.fatDirty = true
            changed = true
        }
        return changed
    }

    /// Writes the changed headers back. Only the fat table and each dirty slice's header and table are touched.
    static func write(_ file: File, to url: URL) throws {
        guard file.dirty else { return }
        let h = try FileHandle(forUpdating: url)
        defer { try? h.close() }
        if file.fatDirty {
            for (i, a) in file.fat.enumerated() {
                try h.seek(toOffset: UInt64(8 + i * 20 + 4))
                try h.write(contentsOf: Data(be(a.cpusubtype)))
            }
        }
        for s in file.slices where s.dirty {
            // magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds; flags and reserved stay as they are.
            let header = le(s.is64 ? 0xFEED_FACF : 0xFEED_FACE) + le(s.cputype) + le(s.cpusubtype) + le(s.filetype)
                + le(UInt32(s.commands.count)) + le(UInt32(s.tableEnd - s.headerSize))
            var table: [UInt8] = []
            for c in s.commands { table += c.bytes }
            table += [UInt8](repeating: 0, count: max(0, s.dirtyEnd - s.tableEnd))
            try h.seek(toOffset: UInt64(s.offset))
            try h.write(contentsOf: Data(header))
            try h.seek(toOffset: UInt64(s.offset + s.headerSize))
            try h.write(contentsOf: Data(table))
        }
    }
}
