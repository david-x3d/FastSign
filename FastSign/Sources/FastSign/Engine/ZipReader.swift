import Foundation
#if canImport(Compression)
import Compression
#endif

/// Minimal read-only zip reader (central directory + zip64) for inspecting an IPA without unpacking it.
final class ZipReader {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: UInt64
        let size: UInt64
        let localHeaderOffset: UInt64
        let externalAttributes: UInt32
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
        guard let d = try handle.read(upToCount: count), d.count == count else { throw ZipError.corrupt }
        return d
    }

    private func readCentralDirectory() throws {
        let size = try handle.seekToEnd()
        guard size >= 22 else { throw ZipError.notZip }
        let tailLen = Int(min(size, 65_557))
        let tail = try read(at: size - UInt64(tailLen), count: tailLen)
        guard let eocd = tail.lastRange(of: Data([0x50, 0x4b, 0x05, 0x06])) else { throw ZipError.notZip }
        let e = tail.subdata(in: eocd.lowerBound..<tail.endIndex)
        guard e.count >= 22 else { throw ZipError.corrupt }
        var count = UInt64(e.u16(10))
        var cdSize = UInt64(e.u32(12))
        var cdOffset = UInt64(e.u32(16))
        if count == 0xFFFF || cdOffset == 0xFFFF_FFFF || cdSize == 0xFFFF_FFFF {
            // zip64 locator sits right before the EOCD.
            let locPos = size - UInt64(tailLen) + UInt64(eocd.lowerBound) - 20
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
        var p = 0
        var out: [Entry] = []
        out.reserveCapacity(Int(min(count, 200_000)))
        for _ in 0..<count {
            guard p + 46 <= cd.count, cd.u32(p) == 0x02014b50 else { throw ZipError.corrupt }
            let method = cd.u16(p + 10)
            var csize = UInt64(cd.u32(p + 20))
            var usize = UInt64(cd.u32(p + 24))
            let nlen = Int(cd.u16(p + 28)), xlen = Int(cd.u16(p + 30)), clen = Int(cd.u16(p + 32))
            let attrs = cd.u32(p + 38)
            var off = UInt64(cd.u32(p + 42))
            guard p + 46 + nlen + xlen + clen <= cd.count else { throw ZipError.corrupt }
            let name = String(decoding: cd.subdata(in: (cd.startIndex + p + 46)..<(cd.startIndex + p + 46 + nlen)), as: UTF8.self)
            // zip64 extra field
            var x = p + 46 + nlen
            let xend = x + xlen
            while x + 4 <= xend {
                let id = cd.u16(x), len = Int(cd.u16(x + 2))
                if id == 0x0001 {
                    var q = x + 4
                    if usize == 0xFFFF_FFFF, q + 8 <= x + 4 + len { usize = cd.u64(q); q += 8 }
                    if csize == 0xFFFF_FFFF, q + 8 <= x + 4 + len { csize = cd.u64(q); q += 8 }
                    if off == 0xFFFF_FFFF, q + 8 <= x + 4 + len { off = cd.u64(q); q += 8 }
                }
                x += 4 + len
            }
            out.append(Entry(name: name, method: method, compressedSize: csize, size: usize, localHeaderOffset: off, externalAttributes: attrs))
            p += 46 + nlen + xlen + clen
        }
        entries = out
    }

    func entry(_ name: String) -> Entry? { entries.first { $0.name == name } }

    private func dataOffset(_ e: Entry) throws -> UInt64 {
        let h = try read(at: e.localHeaderOffset, count: 30)
        guard h.u32(0) == 0x04034b50 else { throw ZipError.corrupt }
        return e.localHeaderOffset + 30 + UInt64(h.u16(26)) + UInt64(h.u16(28))
    }

    /// Reads up to `limit` uncompressed bytes of an entry (stored or deflated).
    func read(_ e: Entry, limit: Int = .max) throws -> Data {
        let start = try dataOffset(e)
        let want = Int(min(UInt64(limit), e.size))
        switch e.method {
        case 0:
            return try read(at: start, count: want)
        case 8:
            return try inflate(from: start, compressed: e.compressedSize, want: want)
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
            let n = Int(min(remaining, 256 * 1024))
            guard let chunk = try handle.read(upToCount: n), !chunk.isEmpty else { break }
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
    func u16(_ o: Int) -> UInt16 {
        let i = startIndex + o
        return UInt16(self[i]) | (UInt16(self[i + 1]) << 8)
    }
    func u32(_ o: Int) -> UInt32 {
        let i = startIndex + o
        return UInt32(self[i]) | (UInt32(self[i + 1]) << 8) | (UInt32(self[i + 2]) << 16) | (UInt32(self[i + 3]) << 24)
    }
    func u64(_ o: Int) -> UInt64 { UInt64(u32(o)) | (UInt64(u32(o + 4)) << 32) }
}
