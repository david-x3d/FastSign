import Foundation

/// Storage a sign-and-install job needs, stage by stage, from the IPA's central directory (no unpacking). A flat
/// "2x the IPA" rule lets apps pass and still run out of space.
///
/// - I: the IPA.
/// - U: unpacked Payload/ as it sits on disk (what zs_unzip writes): every file and folder rounded up to 4 KB blocks,
///   which matters for apps with tens of thousands of small files, plus the CodeResources zsign adds.
/// - Z: the STORE zip of the signed app (file bytes, seals and headers).
/// - L: the largest Mach-O (zsign writes a grown binary next to the old one).
/// - D: installd's own copy, counted as one more U.
struct SpacePlan: Equatable, Sendable {
    var ipa: Int64
    var unpacked: Int64
    var zipped: Int64
    var largestMachO: Int64
    /// The IPA stays on disk after unzipping (local imports); downloads are deleted once unpacked.
    var keepsIPA: Bool
    /// The signed folder is served as a zip built on the fly, so there is no zip on disk.
    var virtualZip: Bool = VirtualZip.enabled

    static let fixedHeadroom: Int64 = 50 << 20
    static let block: Int64 = 4096

    var installd: Int64 { unpacked }
    /// 1% of U plus 50 MB, and the largest Mach-O for zsign's transient copy. The 50 MB also covers ElleKit (0.8 MB),
    /// which TweakFixer adds to tweaks that need Cydia Substrate after this plan is made.
    var headroom: Int64 { largestMachO + unpacked / 100 + Self.fixedHeadroom }

    /// Bytes on disk at each stage, before headroom.
    var stages: [(name: String, bytes: Int64)] {
        let kept = keepsIPA ? ipa : 0
        if virtualZip {
            return [("unzip", ipa + unpacked), ("sign", kept + unpacked), ("install", kept + unpacked + installd)]
        }
        return [("unzip", ipa + unpacked), ("sign", kept + unpacked), ("package", kept + unpacked + zipped),
                ("install", kept + zipped + installd)]
    }

    /// The most the job has on disk at once, headroom included.
    var peak: Int64 { (stages.map(\.bytes).max() ?? 0) + headroom }

    /// Free space needed now when `onDisk` of the plan already exists (the downloaded IPA: pass `ipa`).
    func needFree(onDisk: Int64 = 0) -> Int64 { max(0, peak - onDisk) }

    /// Free space needed just before packaging, with the unpacked folder on disk. Zip: Z now, and once the folder
    /// (U) is deleted installd's D = U fits in what it frees. Virtual zip: installd's copy next to the folder.
    var needBeforePackaging: Int64 { (virtualZip ? installd : zipped) + headroom }

    /// From a local IPA's central directory. Duplicates count once, last one wins (as unzip does).
    static func measure(ipa url: URL, keepsIPA: Bool) throws -> SpacePlan {
        let zip = try ZipReader(url: url)
        let ipaBytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        var sizes: [String: ZipReader.Entry] = [:]
        var dirs = Set<Substring>()
        var headers: Int64 = 0
        var seal: Int64 = 0
        for entry in zip.entries where entry.name.hasPrefix("Payload/") {
            // Every parent folder takes at least one block and gets its own zip entry, listed in the input or not.
            var parent = Substring(entry.name)
            while let slash = parent.lastIndex(of: "/") {
                parent = parent[..<slash]
                if !dirs.insert(parent).inserted { break }
            }
            if entry.isDirectory { continue }
            let nameLength = Int64(entry.name.utf8.count)
            let zip64 = entry.size >= 0xFFFF_FFFF || entry.localHeaderOffset >= 0xFFFF_FFFF
            headers += 30 + 46 + 2 * nameLength + (zip64 ? 48 : 0)
            // Its CodeResources entries (files and files2, XML): measured at 280 bytes a file on a 70,000-file app.
            seal += 2 * nameLength + 240
            sizes[entry.name] = entry
        }
        for dir in dirs { headers += 30 + 46 + 2 * Int64(dir.utf8.count + 1) }
        headers += 22 + 56 + 20  // end of central directory, zip64 record and locator
        let files = sizes.values.sorted { $0.size > $1.size }
        let bytes = files.reduce(Int64(0)) { $0 + Int64(clamping: $1.size) } + seal
        let blocks = files.reduce(Int64(0)) { $0 + roundUp(Int64(clamping: $1.size)) } + Int64(dirs.count) * block + roundUp(seal)
        // Largest Mach-O: look at the biggest entries first; after 64 non-Mach-Os, the next size bounds any Mach-O
        // left. An entry we can't read counts as a Mach-O (on Linux ZipReader can't inflate, so L = the largest file).
        var largest: Int64 = 0
        for (i, entry) in files.enumerated() {
            guard i < 64, let head = try? zip.read(entry, limit: 4), !isMachOMagic(head) else {
                largest = Int64(clamping: entry.size)
                break
            }
        }
        return SpacePlan(ipa: ipaBytes, unpacked: blocks, zipped: bytes + headers, largestMachO: largest, keepsIPA: keepsIPA)
    }

    /// When only one size is known (catalogue IPA size, or an inspection's unpacked size). Unpacked is taken as
    /// 3.2x the IPA, above the test corpus maximum of 3.13x; the IPA as the unpacked size (no compression).
    static func estimate(ipaBytes: Int64?, unpackedBytes: Int64?, keepsIPA: Bool) -> SpacePlan? {
        guard let ipa = ipaBytes ?? unpackedBytes, let unpacked = unpackedBytes ?? ipaBytes.map({ $0 * 32 / 10 }),
              ipa > 0, unpacked > 0 else { return nil }
        return SpacePlan(ipa: ipa, unpacked: unpacked, zipped: unpacked + unpacked / 100, largestMachO: unpacked / 4,
                         keepsIPA: keepsIPA)
    }

    static func roundUp(_ n: Int64) -> Int64 { (n + block - 1) / block * block }

    static func isMachOMagic(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let magic = data.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return [0xFEEDFACE, 0xFEEDFACF, 0xCEFAEDFE, 0xCFFAEDFE, 0xCAFEBABE, 0xCAFEBABF, 0xBEBAFECA, 0xBFBAFECA].contains(magic)
    }

    static func format(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    /// "This app needs about 2.1 GB free to sign and install. 1.2 GB is free: free up 900 MB more."
    func shortfallMessage(free: Int64, onDisk: Int64 = 0) -> String {
        let need = needFree(onDisk: onDisk)
        return "This app needs about \(Self.format(need)) free to sign and install. \(Self.format(free)) is free: free up \(Self.format(need - free)) more."
    }
}
