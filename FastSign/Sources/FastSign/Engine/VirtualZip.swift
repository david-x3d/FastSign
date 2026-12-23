import Foundation
import ZSign
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Serves the signed folder as a STORE zip built on the fly instead of writing one with ZS.zip, which saves one full
/// copy of the app on disk. Behind a runtime flag that stays off until installd is proven to accept it on device.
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
        var items: [(String, Kind)] = []
        func walk(_ dir: String, _ rel: String) {
            guard let handle = opendir(dir) else { return }
            var names: [(name: String, type: Int32)] = []
            while let entry = readdir(handle) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
                if name != "." && name != ".." { names.append((name, Int32(entry.pointee.d_type))) }
            }
            closedir(handle)
            for (name, type) in names {
                let path = dir + "/" + name, itemRel = rel.isEmpty ? name : rel + "/" + name
                // The folder says what most items are, which saves asking about each one. Planning lists the app seven times.
                switch type {
                case Int32(DT_DIR): items.append((itemRel, .dir)); walk(path, itemRel); continue
                case Int32(DT_REG): items.append((itemRel, .file)); continue
                case Int32(DT_LNK): items.append((itemRel, .link)); continue
                default: break
                }
                var st = stat()
                guard lstat(path, &st) == 0 else { items.append((itemRel, .other)); continue }
                switch UInt32(st.st_mode) & UInt32(S_IFMT) {
                case UInt32(S_IFDIR): items.append((itemRel, .dir)); walk(path, itemRel)
                case UInt32(S_IFREG): items.append((itemRel, .file))
                case UInt32(S_IFLNK): items.append((itemRel, .link))
                default: items.append((itemRel, .other))
                }
            }
        }
        walk(root, "")
        return items
    }

    /// Up to `count` bytes from the start of a file; empty when it can't be read.
    static func head(_ path: String, _ count: Int) -> [UInt8] {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var bytes = [UInt8](repeating: 0, count: count)
        let got = read(fd, &bytes, count)
        return got > 0 ? Array(bytes.prefix(got)) : []
    }
}

/// What LocalServer sends: a file, a zip laid out over a folder, or an app still being signed. Reads may block, and
/// come from several threads when iOS asks for several ranges.
protocol ServedBody: AnyObject, Sendable {
    var size: Int64 { get }
    func read(at offset: Int64, count: Int) throws -> Data
}

/// Nothing to serve, while one body makes room for the next.
final class NoBody: ServedBody {
    let size: Int64 = 0
    func read(at offset: Int64, count: Int) throws -> Data { Data() }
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

/// The byte ranges sent so far, merged. `covers` means every byte went out at least once, whatever order installd
/// asks for them in, so a suffix range asked for first can't flip the UI to installing early.
struct ByteCoverage: Equatable, Sendable {
    private(set) var ranges: [ClosedRange<Int64>] = []

    mutating func add(_ start: Int64, _ endExclusive: Int64) {
        guard endExclusive > start else { return }
        var new = start...(endExclusive - 1)
        var merged: [ClosedRange<Int64>] = []
        var placed = false
        for range in ranges {
            if range.upperBound + 1 < new.lowerBound {
                merged.append(range)
            } else if new.upperBound + 1 < range.lowerBound {
                if !placed { merged.append(new); placed = true }
                merged.append(range)
            } else {
                new = min(range.lowerBound, new.lowerBound)...max(range.upperBound, new.upperBound)
            }
        }
        if !placed { merged.append(new) }
        ranges = merged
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
            case .unreadable(let path): return "Can't read \(path)"
            case .changed(let path): return "Changed after signing: \(path)"
            }
        }
    }

    private(set) var entries: [Entry] = []
    private var trailer = Data()
    private var trailerOffset: Int64 = 0
    private var starts: [Int64] = []          // each segment's start, for binary search
    private var segments: [(start: Int64, end: Int64, entry: Int, header: Bool)] = []
    private(set) var size: Int64 = 0
    private let lock = NSLock()

    init(folder: URL) throws {
        try walk(folder.standardizedFileURL.path, rel: [])
        entries.sort { $0.name.lexicographicallyPrecedes($1.name) }
        try computeCRCs()
        layout()
    }

    // MARK: - Building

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
        guard let handle = opendir(dir) else { throw VZError.unreadable(dir) }
        defer { closedir(handle) }
        var names: [[UInt8]] = []
        while let entry = readdir(handle) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw -> [UInt8] in
                Array(raw.prefix { $0 != 0 })
            }
            if name == [0x2e] || name == [0x2e, 0x2e] { continue }
            names.append(name)
        }
        for name in names {
            let path = dir + "/" + String(decoding: name, as: UTF8.self)
            let entryName = rel.isEmpty ? name : rel + [0x2f] + name
            guard let info = Self.lstatInfo(path) else { throw VZError.unreadable(path) }
            let type = info.mode & UInt32(S_IFMT)
            if type == UInt32(S_IFDIR) {
                entries.append(Entry(name: entryName + [0x2f], path: path, kind: .dir, size: 0,
                                     mode: UInt32(S_IFDIR) | 0o755, mtime: info.mtime, mtimeNanos: info.nanos))
                try walk(path, rel: entryName)
            } else if type == UInt32(S_IFLNK) {
                var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
                let length = readlink(path, &buffer, buffer.count - 1)
                guard length > 0 else { throw VZError.unreadable(path) }
                let target = Data(buffer.prefix(length))
                var link = Entry(name: entryName, path: path, kind: .link, size: Int64(length), mode: UInt32(S_IFLNK) | 0o755,
                                 mtime: info.mtime, mtimeNanos: info.nanos)
                link.linkTarget = target
                link.crc = Self.crc32(target)
                entries.append(link)
            } else if type == UInt32(S_IFREG) {
                var mode = info.mode & 0o7777
                if Self.isMachO(path) { mode |= 0o755 }
                entries.append(Entry(name: entryName, path: path, kind: .file, size: info.size, mode: UInt32(S_IFREG) | mode,
                                     mtime: info.mtime, mtimeNanos: info.nanos))
            } else {
                throw VZError.unreadable(path)
            }
        }
    }

    private static func isMachO(_ path: String) -> Bool {
        guard let file = fopen(path, "rb") else { return false }
        defer { fclose(file) }
        var magic = [UInt8](repeating: 0, count: 4)
        guard fread(&magic, 1, 4, file) == 4 else { return false }
        return SpacePlan.isMachOMagic(Data(magic))
    }

    /// Results written by the CRC threads, one slot each.
    private final class Slots: @unchecked Sendable {
        let crc: UnsafeMutablePointer<UInt32>
        let ok: UnsafeMutablePointer<Bool>
        init(_ count: Int) {
            let capacity = max(count, 1)
            crc = .allocate(capacity: capacity); crc.initialize(repeating: 0, count: capacity)
            ok = .allocate(capacity: capacity); ok.initialize(repeating: false, count: capacity)
        }
        deinit { crc.deallocate(); ok.deallocate() }
    }

    /// One read pass after signing, on 4 threads.
    private func computeCRCs() throws {
        let files = entries.indices.filter { entries[$0].kind == .file && entries[$0].size > 0 }
        let paths = files.map { entries[$0].path }
        let slots = Slots(paths.count)
        DispatchQueue.concurrentPerform(iterations: 4) { thread in
            for i in stride(from: thread, to: paths.count, by: 4) {
                var crc: UInt32 = 0
                if zs_crc32_file(paths[i], &crc) == 0 { slots.crc[i] = crc; slots.ok[i] = true }
            }
        }
        for (slot, entry) in files.enumerated() {
            guard slots.ok[slot] else { throw VZError.unreadable(paths[slot]) }
            entries[entry].crc = slots.crc[slot]
        }
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }

    private static func dosTime(_ seconds: Int) -> (time: UInt16, date: UInt16) {
        var unixTime = time_t(seconds)
        var local = tm()
        localtime_r(&unixTime, &local)
        if local.tm_year + 1900 < 1980 { return (0, (1 << 5) | 1) }
        let time = UInt16(local.tm_hour) << 11 | UInt16(local.tm_min) << 5 | UInt16(local.tm_sec / 2)
        let date = UInt16(local.tm_year + 1900 - 1980) << 9 | UInt16(local.tm_mon + 1) << 5 | UInt16(local.tm_mday)
        return (time, date)
    }

    private func layout() {
        let u32: Int64 = 0xFFFF_FFFF
        func flags(_ name: [UInt8]) -> UInt16 { name.contains { $0 > 127 } ? 0x800 : 0 }
        var offset: Int64 = 0
        for i in entries.indices {
            let entry = entries[i]
            let (time, date) = Self.dosTime(entry.mtime)
            var extra = Data()
            var size32 = UInt32(truncatingIfNeeded: entry.size)
            var version: UInt16 = 20
            if entry.size >= u32 {
                extra.le16(1); extra.le16(16); extra.le64(UInt64(entry.size)); extra.le64(UInt64(entry.size))
                size32 = 0xFFFF_FFFF
                version = 45
            }
            var header = Data()
            header.le32(0x0403_4B50); header.le16(version); header.le16(flags(entry.name)); header.le16(0)
            header.le16(time); header.le16(date)
            header.le32(entry.crc); header.le32(size32); header.le32(size32)
            header.le16(UInt16(entry.name.count)); header.le16(UInt16(extra.count))
            header.append(contentsOf: entry.name); header.append(extra)
            entries[i].offset = offset
            entries[i].localHeader = header
            segments.append((offset, offset + Int64(header.count), i, true))
            offset += Int64(header.count)
            if entry.size > 0 {
                segments.append((offset, offset + entry.size, i, false))
                offset += entry.size
            }
        }
        let cdOffset = offset
        var cd = Data()
        for entry in entries {
            let (time, date) = Self.dosTime(entry.mtime)
            var zip64 = Data()
            var size32 = UInt32(truncatingIfNeeded: entry.size)
            var offset32 = UInt32(truncatingIfNeeded: entry.offset)
            if entry.size >= u32 { zip64.le64(UInt64(entry.size)); zip64.le64(UInt64(entry.size)); size32 = 0xFFFF_FFFF }
            if entry.offset >= u32 { zip64.le64(UInt64(entry.offset)); offset32 = 0xFFFF_FFFF }
            var extra = Data()
            if !zip64.isEmpty { extra.le16(1); extra.le16(UInt16(zip64.count)); extra.append(zip64) }
            let version: UInt16 = zip64.isEmpty ? 20 : 45
            let attributes = (entry.mode << 16) | (entry.kind == .dir ? 0x10 : 0)
            cd.le32(0x0201_4B50); cd.le16(0x0300 | 30); cd.le16(version); cd.le16(flags(entry.name)); cd.le16(0)
            cd.le16(time); cd.le16(date)
            cd.le32(entry.crc); cd.le32(size32); cd.le32(size32)
            cd.le16(UInt16(entry.name.count)); cd.le16(UInt16(extra.count))
            cd.le16(0); cd.le16(0); cd.le16(0); cd.le32(attributes); cd.le32(offset32)
            cd.append(contentsOf: entry.name); cd.append(extra)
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

    // MARK: - Reading

    func read(at offset: Int64, count: Int) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        var out = Data()
        var pos = offset
        let end = min(size, offset + Int64(count))
        // Last segment starting at or before pos.
        var lo = 0, hi = starts.count
        while lo < hi { let mid = (lo + hi) / 2; if starts[mid] <= pos { lo = mid + 1 } else { hi = mid } }
        var i = max(0, lo - 1)
        while pos < end {
            if pos >= trailerOffset {
                out.append(trailer.subdata(in: Int(pos - trailerOffset)..<Int(end - trailerOffset)))
                break
            }
            let segment = segments[i]
            if segment.end <= pos { i += 1; continue }
            let from = pos - segment.start, to = min(end, segment.end) - segment.start
            let entry = entries[segment.entry]
            if segment.header {
                out.append(entry.localHeader.subdata(in: Int(from)..<Int(to)))
            } else if entry.kind == .link {
                out.append(entry.linkTarget.subdata(in: Int(from)..<Int(to)))
            } else {
                guard let info = Self.lstatInfo(entry.path), info.size == entry.size, info.mtime == entry.mtime,
                      info.nanos == entry.mtimeNanos else {
                    throw VZError.changed(entry.path)
                }
                guard let file = FileHandle(forReadingAtPath: entry.path) else { throw VZError.unreadable(entry.path) }
                defer { try? file.close() }
                try file.seek(toOffset: UInt64(from))
                let want = Int(to - from)
                let chunk = try file.read(upToCount: want) ?? Data()
                guard chunk.count == want else { throw VZError.changed(entry.path) }
                out.append(chunk)
            }
            pos = segment.start + to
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
