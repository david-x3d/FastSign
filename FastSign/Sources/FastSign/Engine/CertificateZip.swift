import Foundation

/// The certificate files in a small zip, read in memory: nothing in it is ever written to disk by its path.
enum CertificateZip {
    struct Entry { var name: String; var data: Data }

    static func looksLikeZip(_ data: Data) -> Bool {
        data.count >= 22 && data[data.startIndex] == 0x50 && data[data.startIndex + 1] == 0x4b &&
            ((data[data.startIndex + 2] == 3 && data[data.startIndex + 3] == 4) || (data[data.startIndex + 2] == 5 && data[data.startIndex + 3] == 6))
    }

    private struct Central {
        var name: String
        var flags: UInt16
        var method: UInt16
        var crc: UInt32
        var compressedSize: Int
        var size: Int
        var localHeader: Int
        var mode: UInt32
    }

    private static func centralDirectory(_ data: Data) -> [Central]? {
        let bytes = [UInt8](data)
        func u16(_ offset: Int) -> Int { Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 }
        func u32(_ offset: Int) -> Int { u16(offset) | u16(offset + 2) << 16 }
        guard bytes.count >= 22 else { return nil }
        var end = bytes.count - 22
        let stop = max(0, bytes.count - 22 - 65_535)
        while end >= stop {
            if bytes[end] == 0x50, bytes[end + 1] == 0x4b, bytes[end + 2] == 5, bytes[end + 3] == 6 { break }
            end -= 1
        }
        guard end >= stop else { return nil }
        let count = u16(end + 10)
        var at = u32(end + 16)
        var entries: [Central] = []
        for _ in 0..<count {
            guard at + 46 <= bytes.count, u32(at) == 0x02014b50 else { return entries.isEmpty && count > 0 ? nil : entries }
            let flags = UInt16(u16(at + 8)), method = UInt16(u16(at + 10))
            let crc = UInt32(u32(at + 16)), compressedSize = u32(at + 20), size = u32(at + 24)
            let nameLength = u16(at + 28), extraLength = u16(at + 30), commentLength = u16(at + 32)
            let attributes = UInt32(truncatingIfNeeded: u32(at + 38)), localHeader = u32(at + 42)
            guard at + 46 + nameLength <= bytes.count else { return nil }
            let raw = Data(bytes[(at + 46)..<(at + 46 + nameLength)])
            let name = (flags & 0x800) != 0 ? String(decoding: raw, as: UTF8.self)
                : (String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? "")
            entries.append(Central(name: name.replacingOccurrences(of: "\\", with: "/"), flags: flags, method: method, crc: crc,
                                   compressedSize: compressedSize, size: size, localHeader: localHeader, mode: attributes >> 16))
            at += 46 + nameLength + extraLength + commentLength
            if entries.count > CertificateIntake.maxZipEntries { break }
        }
        return entries
    }

    static func names(_ data: Data) -> [String] { centralDirectory(data)?.map(\.name) ?? [] }

    /// Reads the entries `want` asks for (want returns a byte cap, 0 = skip).
    static func read(_ data: Data, want: (String, Int) -> Int, budget: inout Int) -> Result<[Entry], ZipError> {
        guard let dir = centralDirectory(data) else { return .failure(.damagedZip) }
        if dir.count > CertificateIntake.maxZipEntries { return .failure(.tooLarge) }
        let base = data.startIndex
        var entries: [Entry] = []
        for entry in dir {
            if entry.name.hasSuffix("/") || (entry.mode & 0o170000) == 0o120000 { continue }   // folders, symlinks
            if entry.name.split(separator: "/").contains("..") || entry.name.hasPrefix("/") { continue }
            let cap = want(entry.name, entry.size)
            if cap <= 0 { continue }
            if entry.flags & 1 != 0 { return .failure(.encryptedZip) }
            if entry.size > cap || entry.size == 0xFFFF_FFFF || entry.compressedSize == 0xFFFF_FFFF { continue }
            budget -= entry.size
            if budget < 0 { return .failure(.tooLarge) }
            guard entry.localHeader + 30 <= data.count else { return .failure(.damagedZip) }
            let header = data.subdata(in: (base + entry.localHeader)..<(base + entry.localHeader + 30))
            guard header[0] == 0x50, header[1] == 0x4b, header[2] == 3, header[3] == 4 else { return .failure(.damagedZip) }
            let start = entry.localHeader + 30 + (Int(header[26]) | Int(header[27]) << 8) + (Int(header[28]) | Int(header[29]) << 8)
            guard start + entry.compressedSize <= data.count else { return .failure(.damagedZip) }
            let raw = data.subdata(in: (base + start)..<(base + start + entry.compressedSize))
            let content: Data?
            switch entry.method {
            case 0: content = raw
            case 8: content = CertCrypto.inflate(raw, size: entry.size)
            default: content = nil                                     // bzip2, deflate64...: skip
            }
            guard let content else { if entry.method == 0 || entry.method == 8 { return .failure(.damagedZip) }; continue }
            guard CertCrypto.crc32(content) == entry.crc else { return .failure(.damagedZip) }
            entries.append(Entry(name: entry.name, data: content))
        }
        return .success(entries)
    }

    typealias ZipError = CertificateImportProblem.Kind
}
