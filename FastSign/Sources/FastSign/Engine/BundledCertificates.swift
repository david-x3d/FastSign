import CryptoKit
import Foundation

/// Certificates a seller put inside this copy of FastSign before signing it for a customer, so the app opens with
/// the customer's certificate already added. Two layouts, so existing seller tooling works unchanged:
///
///     FastSign.app/signing-assets/<Name>/cert.p12, cert.mobileprovision, cert.txt (password)   Feather's
///     FastSign.app/embedded/*.p12, *.mobileprovision, pass.txt (passwords, one per line)        Mango's
///
/// Each folder goes through the normal import (pairing by certificate, password ladder, revocation), so a folder
/// holding several .p12s adds them all. A folder is imported once: its fingerprint is remembered whatever the
/// outcome, so removing a pre-loaded certificate in the Library doesn't bring it back on the next launch, while a
/// new folder (a seller's later copy with a renewed certificate) is still picked up.
enum BundledCertificates {
    struct Group: Sendable, Equatable {
        var name: String
        var files: [URL]
        /// The password file's text as written (Feather reads cert.txt whole), tried before anything else.
        var passwords: [String]
        var fingerprint: String
    }

    static let seenKey = "certificates.bundledSeen"
    static let maxFilesPerGroup = 24
    static let maxFileBytes = 8 << 20

    /// Every certificate folder inside the app bundle, imported or not.
    static func groups(in app: URL = Bundle.main.bundleURL) -> [Group] {
        let fm = FileManager.default
        func files(in folder: URL) -> [URL] {
            let urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                    options: .skipsHiddenFiles)) ?? []
            return urls.filter { url in
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                return values?.isRegularFile == true && (values?.fileSize ?? 0) <= maxFileBytes
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .prefix(maxFilesPerGroup).map { $0 }
        }
        func group(_ name: String, _ files: [URL], passwordFile: String) -> Group? {
            guard files.contains(where: { ["p12", "pfx"].contains($0.pathExtension.lowercased()) }) else { return nil }
            var passwords: [String] = []
            if let url = files.first(where: { $0.lastPathComponent.lowercased() == passwordFile }),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                passwords.append(text)
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed != text { passwords.append(trimmed) }
                // Mango's pass.txt: one password per line, or "team: password".
                for line in trimmed.split(whereSeparator: \.isNewline).prefix(12) {
                    let line = line.trimmingCharacters(in: .whitespaces)
                    if !line.isEmpty, line != trimmed { passwords.append(line) }
                }
            }
            return Group(name: name, files: files, passwords: passwords, fingerprint: fingerprint(files))
        }

        var result: [Group] = []
        let assets = app.appendingPathComponent("signing-assets", isDirectory: true)
        let folders = ((try? fm.contentsOfDirectory(at: assets, includingPropertiesForKeys: [.isDirectoryKey],
                                                    options: .skipsHiddenFiles)) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for folder in folders {
            if let g = group(folder.lastPathComponent, files(in: folder), passwordFile: "cert.txt") { result.append(g) }
        }
        if let g = group("embedded", files(in: app.appendingPathComponent("embedded", isDirectory: true)), passwordFile: "pass.txt") {
            result.append(g)
        }
        return result
    }

    /// The folders not imported on an earlier launch.
    static func pending(in app: URL = Bundle.main.bundleURL, defaults: UserDefaults = .standard) -> [Group] {
        let seen = Set(defaults.stringArray(forKey: seenKey) ?? [])
        return groups(in: app).filter { !seen.contains($0.fingerprint) }
    }

    static func markSeen(_ group: Group, defaults: UserDefaults = .standard) {
        var seen = defaults.stringArray(forKey: seenKey) ?? []
        guard !seen.contains(group.fingerprint) else { return }
        seen.append(group.fingerprint)
        defaults.set(Array(seen.suffix(64)), forKey: seenKey)
    }

    /// The folder's file names and contents: a changed or renewed certificate is a new folder to import.
    static func fingerprint(_ files: [URL]) -> String {
        var hash = SHA256()
        for url in files {
            hash.update(data: Data(url.lastPathComponent.lowercased().utf8))
            hash.update(data: (try? Data(contentsOf: url)) ?? Data())
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
