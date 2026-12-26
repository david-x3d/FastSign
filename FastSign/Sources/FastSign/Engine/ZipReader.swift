import Foundation
#if canImport(Compression)
import Compression
#endif

/// Reads a zip's list of files, so we can look into an IPA without unpacking it.
final class ZipReader {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: UInt64
        let size: UInt64
        let localHeaderOffset: UInt64
        var isDirectory: Bool { name.hasSuffix("/") }
    }

    enum ZipError: Error { case notZip, corrupt, unsupported }

    /// More than any app could be. Whoever adds the sizes up can't overflow then.
    private static let mostUnpacked: UInt64 = 1 << 50

    let handle: FileHandle
    private var fileSize: UInt64 = 0
    private(set) var entries: [Entry] = []
    /// Only made when someone asks by name. Going through the list for every file takes forever in a big app.
    private lazy var positions = Dictionary(entries.indices.map { (entries[$0].name, $0) }, uniquingKeysWith: { first, _ in first })

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        try readCentralDirectory()
    }

    deinit { try? handle.close() }

    private func read(at offset: UInt64, count: Int) throws -> Data {
        // A broken file can claim any offset, and seeking to a silly one crashes.
        guard count >= 0, offset <= fileSize, UInt64(count) <= fileSize - offset else { throw ZipError.corrupt }
        if count == 0 { return Data() }
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else { throw ZipError.corrupt }
        return data
    }

    private func readCentralDirectory() throws {
        let size = try handle.seekToEnd()
        fileSize = size
        guard size >= 22 else { throw ZipError.notZip }
        let tailLen = Int(min(size, 65_557))
        let tail = try read(at: size - UInt64(tailLen), count: tailLen)
        guard let eocd = tail.lastRange(of: Data([0x50, 0x4b, 0x05, 0x06])) else { throw ZipError.notZip }
        let end = tail.subdata(in: eocd.lowerBound..<tail.endIndex)
        guard end.count >= 22 else { throw ZipError.corrupt }
        var count = UInt64(end.u16(10))
        var cdSize = UInt64(end.u32(12))
        var cdOffset = UInt64(end.u32(16))
        if count == 0xFFFF || cdOffset == 0xFFFF_FFFF || cdSize == 0xFFFF_FFFF {
            // zip64 locator sits right before the EOCD.
            let eocdPos = size - UInt64(tailLen) + UInt64(eocd.lowerBound)
            guard eocdPos >= 20 else { throw ZipError.corrupt }
            let locPos = eocdPos - 20
            let loc = try read(at: locPos, count: 20)
            guard loc.u32(0) == 0x07064b50 else { throw ZipError.corrupt }
            let z64 = try read(at: loc.u64(8), count: 56)
            guard z64.u32(0) == 0x06064b50 else { throw ZipError.corrupt }
            count = z64.u64(32)
            cdSize = z64.u64(40)
            cdOffset = z64.u64(48)
        }
        guard cdSize < 512 * 1024 * 1024 else { throw ZipError.unsupported }
        let cd = try read(at: cdOffset, count: Int(cdSize))
        var at = 0
        var found: [Entry] = []
        var unpacked: UInt64 = 0
        found.reserveCapacity(Int(min(count, 200_000)))
        for _ in 0..<count {
            guard at + 46 <= cd.count, cd.u32(at) == 0x02014b50 else { throw ZipError.corrupt }
            let method = cd.u16(at + 10)
            var compressedSize = UInt64(cd.u32(at + 20))
            var size = UInt64(cd.u32(at + 24))
            let nameLength = Int(cd.u16(at + 28)), extraLength = Int(cd.u16(at + 30)), commentLength = Int(cd.u16(at + 32))
            var offset = UInt64(cd.u32(at + 42))
            guard at + 46 + nameLength + extraLength + commentLength <= cd.count else { throw ZipError.corrupt }
            let nameStart = cd.startIndex + at + 46
            let name = String(decoding: cd.subdata(in: nameStart..<(nameStart + nameLength)), as: UTF8.self)
            // For big files the real numbers are in here, in this order.
            var field = at + 46 + nameLength
            let extraEnd = field + extraLength
            while field + 4 <= extraEnd {
                let id = cd.u16(field), length = Int(cd.u16(field + 2))
                if id == 0x0001 {
                    var value = field + 4
                    let valuesEnd = min(value + length, extraEnd)     // the length can be a lie
                    if size == 0xFFFF_FFFF, value + 8 <= valuesEnd { size = cd.u64(value); value += 8 }
                    if compressedSize == 0xFFFF_FFFF, value + 8 <= valuesEnd { compressedSize = cd.u64(value); value += 8 }
                    if offset == 0xFFFF_FFFF, value + 8 <= valuesEnd { offset = cd.u64(value); value += 8 }
                }
                field += 4 + length
            }
            guard size <= Self.mostUnpacked, unpacked + size <= Self.mostUnpacked else { throw ZipError.corrupt }
            unpacked += size
            found.append(Entry(name: name, method: method, compressedSize: compressedSize, size: size,
                               localHeaderOffset: offset))
            at += 46 + nameLength + extraLength + commentLength
        }
        entries = found
    }

    func entry(_ name: String) -> Entry? { positions[name].map { entries[$0] } }

    private func dataOffset(_ entry: Entry) throws -> UInt64 {
        let header = try read(at: entry.localHeaderOffset, count: 30)
        guard header.u32(0) == 0x04034b50 else { throw ZipError.corrupt }
        return entry.localHeaderOffset + 30 + UInt64(header.u16(26)) + UInt64(header.u16(28))
    }

    /// Reads up to `limit` uncompressed bytes of an entry (stored or deflated).
    func read(_ entry: Entry, limit: Int = .max) throws -> Data {
        var out = Data()
        out.reserveCapacity(Int(min(UInt64(limit), entry.size, 64 << 20)))
        try stream(entry, limit: limit) { out.append($0) }
        return out
    }

    /// The same, but into a file, so that a big one never has to fit in memory.
    func extract(_ entry: Entry, limit: Int = .max, to url: URL) throws {
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try stream(entry, limit: limit) { try file.write(contentsOf: $0) }
    }

    private static let piece = 1 << 20

    private func stream(_ entry: Entry, limit: Int, _ sink: (Data) throws -> Void) throws {
        let start = try dataOffset(entry)
        let want = Int(min(UInt64(limit), entry.size))
        switch entry.method {
        case 0:
            var done = 0
            while done < want {
                let count = min(want - done, Self.piece)
                try pooled { try sink(try read(at: start + UInt64(done), count: count)) }
                done += count
            }
        case 8:
            try inflate(from: start, compressed: entry.compressedSize, want: want, sink)
        default:
            throw ZipError.unsupported
        }
    }

    private func inflate(from start: UInt64, compressed: UInt64, want: Int, _ sink: (Data) throws -> Void) throws {
        guard want > 0 else { return }
        #if canImport(Compression)
        try handle.seek(toOffset: start)
        var remaining = compressed
        // Mostly we only want the first 4 bytes, to see if it's code. Don't read more than that takes.
        let filter = try InputFilter(.decompress, using: .zlib, bufferCapacity: want <= 4096 ? 4096 : 256 * 1024) { [handle] (count: Int) -> Data? in
            guard remaining > 0, let chunk = try handle.read(upToCount: Int(min(remaining, UInt64(count)))), !chunk.isEmpty else { return nil }
            remaining -= UInt64(chunk.count)
            return chunk
        }
        var left = want
        while left > 0 {
            let got = try pooled { () -> Int in
                guard let part = try filter.readData(ofLength: min(left, Self.piece)), !part.isEmpty else { return 0 }
                try sink(part)
                return part.count
            }
            if got == 0 { break }
            left -= got
        }
        #else
        throw ZipError.unsupported   // Linux test harness only
        #endif
    }

    /// FileHandle's buffers pile up until the pool is drained, which is the whole file if nobody does it in between.
    private func pooled<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        try autoreleasepool(invoking: body)
        #else
        try body()
        #endif
    }
}

extension Data {
    /// Little-endian integers at a byte offset from the start of the data.
    func u16(_ offset: Int) -> UInt16 {
        let i = startIndex + offset
        return UInt16(self[i]) | (UInt16(self[i + 1]) << 8)
    }
    func u32(_ offset: Int) -> UInt32 {
        let i = startIndex + offset
        return UInt32(self[i]) | (UInt32(self[i + 1]) << 8) | (UInt32(self[i + 2]) << 16) | (UInt32(self[i + 3]) << 24)
    }
    func u64(_ offset: Int) -> UInt64 { UInt64(u32(offset)) | (UInt64(u32(offset + 4)) << 32) }
}
