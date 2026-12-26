import Foundation

/// Reads a folder as if it was a zip, with the same limits. Works for "certs/Pass 1234/cert.p12" too.
enum IntakeFolder {
    /// Deeper than a seller's "name/dist/Pass 1234/cert.p12" is not a certificate folder.
    static let maxDepth = 4
    static let maxFiles = CertificateIntake.maxZipEntries

    struct Entry: Sendable {
        var url: URL
        /// Inside the folder, "dist/cert.p12".
        var relative: String
        var size: Int
    }

    /// The files worth reading, by name. No hidden files, links or packages, and not too deep. Certificates that are
    /// too big stay in, so we can say which one it was.
    static func entries(_ root: URL) -> [Entry] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var found: [Entry] = []
        var seen = 0
        for case let url as URL in walk {
            seen += 1
            if seen > maxFiles * 4 { break }   // a huge folder picked by mistake: stop walking
            if walk.level > maxDepth { walk.skipDescendants(); continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true,
                  values.isRegularFile == true
            else { continue }
            let relative = url.pathComponents.suffix(walk.level).joined(separator: "/")
            let size = values.fileSize ?? 0
            let want = CertificateIntake.wantedSize(name: relative, size: size)
            guard want > 0 else { continue }
            if size > want {
                let ext = url.pathExtension.lowercased()
                guard ["p12", "pfx", "mobileprovision", "provisionprofile"].contains(ext),
                      size <= CertificateIntake.maxInputBytes else { continue }
            }
            found.append(Entry(url: url, relative: relative, size: size))
        }
        found.sort { $0.relative.localizedStandardCompare($1.relative) == .orderedAscending }
        var budget = CertificateIntake.maxZipTotal
        var kept: [Entry] = []
        for entry in found where kept.count < maxFiles {
            guard entry.size <= budget else { continue }
            budget -= entry.size
            kept.append(entry)
        }
        return kept
    }

    /// Each file has the folder in its name, because sometimes that's where the password is.
    static func read(_ root: URL, name: String? = nil) -> [IntakeFile] {
        let folder = name ?? root.lastPathComponent
        return entries(root).compactMap { entry in
            guard let data = try? Data(contentsOf: entry.url) else { return nil }
            return IntakeFile(path: folder + "/" + entry.relative, data: data)
        }
    }

    static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
