import Foundation
import ZSign
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// B20: serve the signed folder as a STORE zip built on the fly instead of writing one with ZS.zip (saves one
/// full copy of the app on disk). Behind a runtime flag that defaults OFF; it stays off until device proofs
/// (DP1b, DP2b, DP4, DP5 in SIGNING-SAFETY-AUDIT.md) show installd accepts it.
enum VirtualZip {
    static let defaultsKey = "dev.fastsign.virtualZip"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }
}

/// A fast recursive listing with lstat (no symlink following), for verify()'s seal check: Foundation's URL
/// enumerator costs about 0.3 ms a file on Linux, which made 70k files take 20 s.
enum FileTree {
    enum Kind { case dir, file, link, other }

    /// Every item under `root`, relative paths, folders included (and descended), symlinks not followed.
    static func list(_ root: String) -> [(rel: String, kind: Kind)] {
        var out: [(String, Kind)] = []
        func walk(_ dir: String, _ rel: String) {
            guard let d = opendir(dir) else { return }
            var names: [String] = []
            while let ent = readdir(d) {
                let name = withUnsafeBytes(of: ent.pointee.d_name) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
                if name != "." && name != ".." { names.append(name) }
            }
            closedir(d)
            for name in names {
                let path = dir + "/" + name, r = rel.isEmpty ? name : rel + "/" + name
                var st = stat()
                guard lstat(path, &st) == 0 else { out.append((r, .other)); continue }
                switch UInt32(st.st_mode) & UInt32(S_IFMT) {
                case UInt32(S_IFDIR): out.append((r, .dir)); walk(path, r)
                case UInt32(S_IFREG): out.append((r, .file))
                case UInt32(S_IFLNK): out.append((r, .link))
                default: out.append((r, .other))
                }
            }
        }
        walk(root, "")
        return out
    }
}

/// What LocalServer sends: a file, or a zip laid out over a folder. Reads happen on the server's serial queue.
protocol ServedBody: AnyObject, Sendable {
    var size: Int64 { get }
    func read(at offset: Int64, count: Int) throws -> Data
}

final class FileBody: ServedBody, @unchecked Sendable {
    let size: Int64
    private let handle: FileHandle
    private let lock = NSLock()

    init(_ url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        size = Int64((try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
    }

    deinit { try? handle.close() }

    func read(at offset: Int64, count: Int) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: count) ?? Data()
    }
}

/// The byte ranges sent so far, merged. `.finished` means every byte went out at least once, whatever order
/// installd asks for them in (a suffix range first used to flip the UI to installing early).
struct ByteCoverage: Equatable, Sendable {
    private(set) var ranges: [ClosedRange<Int64>] = []

    mutating func add(_ start: Int64, _ endExclusive: Int64) {
        guard endExclusive > start else { return }
        var r = start...(endExclusive - 1)
        var out: [ClosedRange<Int64>] = []
        var placed = false
        for x in ranges {
            if x.upperBound + 1 < r.lowerBound {
                out.append(x)
            } else if r.upperBound + 1 < x.lowerBound {
                if !placed { out.append(r); placed = true }
                out.append(x)
            } else {
                r = min(x.lowerBound, r.lowerBound)...max(x.upperBound, r.upperBound)
            }
        }
        if !placed { out.append(r) }
        ranges = out
    }

    func covers(_ size: Int64) -> Bool {
        size <= 0 || (ranges.count == 1 && ranges[0].lowerBound == 0 && ranges[0].upperBound >= size - 1)
    }
}

/// A STORE zip of `folder` (which holds Payload/), laid out from the disk, read by range. Layout as
/// tools/corpus-check/vzip.py: entries in byte order of their UTF-8 path, folders as "name/" entries, CRC-32 and
/// sizes in the local headers (no data descriptors), made by Unix, Mach-Os (by magic) get 0755 like ZS.zip,
/// symlinks stored as symlinks, the UTF-8 flag on non-ASCII names, zip64 extras and end records past 4 GiB.
/// Every file is stat'ed again when read: a changed size or mtime fails the read instead of sending a wrong CRC.
final class VirtualZipBody: ServedBody, @unchecked Sendable {
    enum Kind { case dir, file, link }

    struct Entry {
        var name: [UInt8]
        var path: String
        var kind: Kind
        var size: Int64
        var crc: UInt32 = 0
        var mode: UInt32
        var mtime: Int
        var mtimeNanos: Int
        var offset: Int64 = 0
        var localHeader = Data()
        var linkTarget = Data()
    }

    enum VZError: Error, CustomStringConvertible {
        case unreadable(String), changed(String)
        var description: String {
            switch self {
            case .unreadable(let p): return "Can't read \(p)"
            case .changed(let p): return "Changed after signing: \(p)"
            }
        }
    }

    private(set) var entries: [Entry] = []
    private var trailer = Data()
    private var trailerOffset: Int64 = 0
    private var starts: [Int64] = []          // per segment
    private var segments: [(start: Int64, end: Int64, entry: Int, header: Bool)] = []
    private(set) var size: Int64 = 0
    private let lock = NSLock()

    init(folder: URL) throws {
        let root = folder.standardizedFileURL.path
        try walk(root, rel: [])
        entries.sort { $0.name.lexicographicallyPrecedes($1.name) }
        try computeCRCs()
        layout()
    }

    // MARK: Building

    private static func lstatInfo(_ path: String) -> (mode: UInt32, size: Int64, mtime: Int, nanos: Int)? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        #if canImport(Glibc)
        return (UInt32(st.st_mode), Int64(st.st_size), Int(st.st_mtim.tv_sec), Int(st.st_mtim.tv_nsec))
        #else
        return (UInt32(st.st_mode), Int64(st.st_size), Int(st.st_mtimespec.tv_sec), Int(st.st_mtimespec.tv_nsec))
        #endif
    }

    private func walk(_ dir: String, rel: [UInt8]) throws {
        guard let d = opendir(dir) else { throw VZError.unreadable(dir) }
        defer { closedir(d) }
        var names: [[UInt8]] = []
        while let ent = readdir(d) {
            let name = withUnsafeBytes(of: ent.pointee.d_name) { raw -> [UInt8] in
                Array(raw.prefix { $0 != 0 })
            }
            if name == [0x2e] || name == [0x2e, 0x2e] { continue }
            names.append(name)
        }
        for name in names {
            let path = dir + "/" + String(decoding: name, as: UTF8.self)
            let r = rel.isEmpty ? name : rel + [0x2f] + name
            guard let info = Self.lstatInfo(path) else { throw VZError.unreadable(path) }
            let type = info.mode & UInt32(S_IFMT)
            if type == UInt32(S_IFDIR) {
                entries.append(Entry(name: r + [0x2f], path: path, kind: .dir, size: 0,
                                     mode: UInt32(S_IFDIR) | 0o755, mtime: info.mtime, mtimeNanos: info.nanos))
                try walk(path, rel: r)
            } else if type == UInt32(S_IFLNK) {
                var buf = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
                let n = readlink(path, &buf, buf.count - 1)
                guard n > 0 else { throw VZError.unreadable(path) }
                let target = Data(buf.prefix(n))
                var e = Entry(name: r, path: path, kind: .link, size: Int64(n), mode: UInt32(S_IFLNK) | 0o755,
                              mtime: info.mtime, mtimeNanos: info.nanos)
                e.linkTarget = target
                e.crc = Self.crc32(target)
                entries.append(e)
            } else if type == UInt32(S_IFREG) {
                var mode = info.mode & 0o7777
                if Self.isMachO(path) { mode |= 0o755 }
                entries.append(Entry(name: r, path: path, kind: .file, size: info.size, mode: UInt32(S_IFREG) | mode,
                                     mtime: info.mtime, mtimeNanos: info.nanos))
            } else {
                throw VZError.unreadable(path)
            }
        }
    }

    private static func isMachO(_ path: String) -> Bool {
        guard let f = fopen(path, "rb") else { return false }
        defer { fclose(f) }
        var b = [UInt8](repeating: 0, count: 4)
        guard fread(&b, 1, 4, f) == 4 else { return false }
        return SpacePlan.isMachOMagic(Data(b))
    }

    /// Results written by the CRC threads, one slot each.
    private final class Slots: @unchecked Sendable {
        let crc: UnsafeMutablePointer<UInt32>
        let ok: UnsafeMutablePointer<Bool>
        init(_ n: Int) {
            crc = .allocate(capacity: max(n, 1)); crc.initialize(repeating: 0, count: max(n, 1))
            ok = .allocate(capacity: max(n, 1)); ok.initialize(repeating: false, count: max(n, 1))
        }
        deinit { crc.deallocate(); ok.deallocate() }
    }

    /// One read pass after signing, 4 threads (as B23).
    private func computeCRCs() throws {
        let files = entries.indices.filter { entries[$0].kind == .file && entries[$0].size > 0 }
        let paths = files.map { entries[$0].path }
        let slots = Slots(paths.count)
        DispatchQueue.concurrentPerform(iterations: 4) { t in
            var i = t
            while i < paths.count {
                var v: UInt32 = 0
                if zs_crc32_file(paths[i], &v) == 0 { slots.crc[i] = v; slots.ok[i] = true }
                i += 4
            }
        }
        for (k, i) in files.enumerated() {
            guard slots.ok[k] else { throw VZError.unreadable(paths[k]) }
            entries[i].crc = slots.crc[k]
        }
    }

    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in d {
            c ^= UInt32(b)
            for _ in 0..<8 { c = (c >> 1) ^ (0xEDB8_8320 & (0 &- (c & 1))) }
        }
        return ~c
    }

    private static func dosTime(_ t: Int) -> (time: UInt16, date: UInt16) {
        var tt = time_t(t)
        var tmv = tm()
        localtime_r(&tt, &tmv)
        if tmv.tm_year + 1900 < 1980 { return (0, (1 << 5) | 1) }
        let time = UInt16(tmv.tm_hour) << 11 | UInt16(tmv.tm_min) << 5 | UInt16(tmv.tm_sec / 2)
        let date = UInt16(tmv.tm_year + 1900 - 1980) << 9 | UInt16(tmv.tm_mon + 1) << 5 | UInt16(tmv.tm_mday)
        return (time, date)
    }

    private func layout() {
        let u32: Int64 = 0xFFFF_FFFF
        func flags(_ n: [UInt8]) -> UInt16 { n.contains { $0 > 127 } ? 0x800 : 0 }
        var off: Int64 = 0
        for i in entries.indices {
            let e = entries[i]
            let (t, d) = Self.dosTime(e.mtime)
            var extra = Data()
            var sz32 = UInt32(truncatingIfNeeded: e.size)
            var ver: UInt16 = 20
            if e.size >= u32 {
                extra.le16(1); extra.le16(16); extra.le64(UInt64(e.size)); extra.le64(UInt64(e.size))
                sz32 = 0xFFFF_FFFF
                ver = 45
            }
            var lh = Data()
            lh.le32(0x0403_4B50); lh.le16(ver); lh.le16(flags(e.name)); lh.le16(0); lh.le16(t); lh.le16(d)
            lh.le32(e.crc); lh.le32(sz32); lh.le32(sz32); lh.le16(UInt16(e.name.count)); lh.le16(UInt16(extra.count))
            lh.append(contentsOf: e.name); lh.append(extra)
            entries[i].offset = off
            entries[i].localHeader = lh
            segments.append((off, off + Int64(lh.count), i, true))
            off += Int64(lh.count)
            if e.size > 0 {
                segments.append((off, off + e.size, i, false))
                off += e.size
            }
        }
        let cdOffset = off
        var cd = Data()
        for e in entries {
            let (t, d) = Self.dosTime(e.mtime)
            var z64 = Data()
            var sz32 = UInt32(truncatingIfNeeded: e.size)
            var loff = UInt32(truncatingIfNeeded: e.offset)
            if e.size >= u32 { z64.le64(UInt64(e.size)); z64.le64(UInt64(e.size)); sz32 = 0xFFFF_FFFF }
            if e.offset >= u32 { z64.le64(UInt64(e.offset)); loff = 0xFFFF_FFFF }
            var extra = Data()
            if !z64.isEmpty { extra.le16(1); extra.le16(UInt16(z64.count)); extra.append(z64) }
            let ver: UInt16 = z64.isEmpty ? 20 : 45
            let ext = (e.mode << 16) | (e.kind == .dir ? 0x10 : 0)
            cd.le32(0x0201_4B50); cd.le16(0x0300 | 30); cd.le16(ver); cd.le16(flags(e.name)); cd.le16(0); cd.le16(t); cd.le16(d)
            cd.le32(e.crc); cd.le32(sz32); cd.le32(sz32); cd.le16(UInt16(e.name.count)); cd.le16(UInt16(extra.count))
            cd.le16(0); cd.le16(0); cd.le16(0); cd.le32(ext); cd.le32(loff)
            cd.append(contentsOf: e.name); cd.append(extra)
        }
        let n = Int64(entries.count)
        let cdEnd = cdOffset + Int64(cd.count)
        var tail = Data()
        if n >= 0xFFFF || cdOffset >= u32 || Int64(cd.count) >= u32 || cdEnd >= u32 {
            tail.le32(0x0606_4B50); tail.le64(44); tail.le16(0x031E); tail.le16(45); tail.le32(0); tail.le32(0)
            tail.le64(UInt64(n)); tail.le64(UInt64(n)); tail.le64(UInt64(cd.count)); tail.le64(UInt64(cdOffset))
            tail.le32(0x0706_4B50); tail.le32(0); tail.le64(UInt64(cdEnd)); tail.le32(1)
        }
        tail.le32(0x0605_4B50); tail.le16(0); tail.le16(0)
        tail.le16(UInt16(min(n, 0xFFFF))); tail.le16(UInt16(min(n, 0xFFFF)))
        tail.le32(UInt32(min(Int64(cd.count), u32))); tail.le32(UInt32(min(cdOffset, u32))); tail.le16(0)
        trailer = cd + tail
        trailerOffset = cdOffset
        size = cdOffset + Int64(trailer.count)
        starts = segments.map(\.start)
    }

    // MARK: Reading

    func read(at offset: Int64, count: Int) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        var out = Data()
        var pos = offset
        let end = min(size, offset + Int64(count))
        // Last segment starting at or before pos.
        var lo = 0, hi = starts.count
        while lo < hi { let m = (lo + hi) / 2; if starts[m] <= pos { lo = m + 1 } else { hi = m } }
        var i = max(0, lo - 1)
        while pos < end {
            if pos >= trailerOffset {
                let a = Int(pos - trailerOffset), b = Int(end - trailerOffset)
                out.append(trailer.subdata(in: a..<b))
                break
            }
            let s = segments[i]
            if s.end <= pos { i += 1; continue }
            let a = pos - s.start, b = min(end, s.end) - s.start
            let e = entries[s.entry]
            if s.header {
                out.append(e.localHeader.subdata(in: Int(a)..<Int(b)))
            } else if e.kind == .link {
                out.append(e.linkTarget.subdata(in: Int(a)..<Int(b)))
            } else {
                guard let info = Self.lstatInfo(e.path), info.size == e.size, info.mtime == e.mtime, info.nanos == e.mtimeNanos else {
                    throw VZError.changed(e.path)
                }
                guard let fh = FileHandle(forReadingAtPath: e.path) else { throw VZError.unreadable(e.path) }
                defer { try? fh.close() }
                try fh.seek(toOffset: UInt64(a))
                let want = Int(b - a)
                let chunk = try fh.read(upToCount: want) ?? Data()
                guard chunk.count == want else { throw VZError.changed(e.path) }
                out.append(chunk)
            }
            pos = s.start + b
            i += 1
        }
        return out
    }
}

private extension Data {
    mutating func le16(_ v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func le32(_ v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func le64(_ v: UInt64) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
