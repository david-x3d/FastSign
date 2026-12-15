// A picked folder, read the way a ZIP is.
// Foundation only, so tools/cert-linux runs it too. CertificateIntake stays pure: this only turns a folder on disk
// into IntakeFiles ("certs/Pass 1234/cert.p12"), with the same caps and junk rules as a ZIP.

import Foundation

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

    /// The files worth reading under `root`, in name order: no hidden files, no symlinks, no packages, nothing deeper
    /// than `maxDepth`, nothing the intake would skip in a ZIP, within the ZIP total. Identity and profile files
    /// over their cap stay in (up to the input cap) so the intake can say which one is too large.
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
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true, v.isRegularFile == true
            else { continue }
            let relative = url.pathComponents.suffix(walk.level).joined(separator: "/")
            let size = v.fileSize ?? 0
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
        var out: [Entry] = []
        for e in found where out.count < maxFiles {
            guard e.size <= budget else { continue }
            budget -= e.size
            out.append(e)
        }
        return out
    }

    /// Every wanted file's bytes, named "<folder>/<relative path>" so folder names can carry the password.
    static func read(_ root: URL, name: String? = nil) -> [IntakeFile] {
        let folder = name ?? root.lastPathComponent
        return entries(root).compactMap { e in
            guard let d = try? Data(contentsOf: e.url) else { return nil }
            return IntakeFile(path: folder + "/" + e.relative, data: d)
        }
    }

    static func isFolder(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }
}
