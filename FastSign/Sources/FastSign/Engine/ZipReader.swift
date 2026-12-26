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

    let handle: FileHandle
    private(set) var entries: [Entry] = []

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        try readCentralDirectory()
    }

    deinit { try? handle.close() }

    private func read(at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else { throw ZipError.corrupt }
        return data
    }

    private func readCentralDirectory() throws {
        let size = try handle.seekToEnd()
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
                    let valuesEnd = value + length
                    if size == 0xFFFF_FFFF, value + 8 <= valuesEnd { size = cd.u64(value); value += 8 }
                    if compressedSize == 0xFFFF_FFFF, value + 8 <= valuesEnd { compressedSize = cd.u64(value); value += 8 }
                    if offset == 0xFFFF_FFFF, value + 8 <= valuesEnd { offset = cd.u64(value); value += 8 }
                }
                field += 4 + length
            }
            found.append(Entry(name: name, method: method, compressedSize: compressedSize, size: size,
                               localHeaderOffset: offset))
            at += 46 + nameLength + extraLength + commentLength
        }
        entries = found
    }

    func entry(_ name: String) -> Entry? { entries.first { $0.name == name } }

    private func dataOffset(_ entry: Entry) throws -> UInt64 {
        let header = try read(at: entry.localHeaderOffset, count: 30)
        guard header.u32(0) == 0x04034b50 else { throw ZipError.corrupt }
        return entry.localHeaderOffset + 30 + UInt64(header.u16(26)) + UInt64(header.u16(28))
    }

    /// Reads up to `limit` uncompressed bytes of an entry (stored or deflated).
    func read(_ entry: Entry, limit: Int = .max) throws -> Data {
        let start = try dataOffset(entry)
        let want = Int(min(UInt64(limit), entry.size))
        switch entry.method {
        case 0:
            return try read(at: start, count: want)
        case 8:
            return try inflate(from: start, compressed: entry.compressedSize, want: want)
        default:
            throw ZipError.unsupported
        }
    }

    private func inflate(from start: UInt64, compressed: UInt64, want: Int) throws -> Data {
        guard want > 0 else { return Data() }
        #if canImport(Compression)
        var out = Data()
        out.reserveCapacity(min(want, 64 << 20))
        try handle.seek(toOffset: start)
        var remaining = compressed
        let filter = try OutputFilter(.decompress, using: .zlib) { chunk in
            if let chunk { out.append(chunk) }
        }
        while remaining > 0 && out.count < want {
            guard let chunk = try handle.read(upToCount: Int(min(remaining, 256 * 1024))), !chunk.isEmpty else { break }
            remaining -= UInt64(chunk.count)
            try filter.write(chunk)
        }
        if out.count < want { try? filter.finalize() }
        if out.count > want { out = out.prefix(want) }
        return out
        #else
        throw ZipError.unsupported   // Linux test harness only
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
