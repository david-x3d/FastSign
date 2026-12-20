import Foundation
#if canImport(CryptoKit)
import CryptoKit
#elseif canImport(Crypto)
import Crypto
#endif

/// Certificates a seller put inside this copy of FastSign before signing it for a customer, so the app opens with
/// the customer's certificate already added. Two layouts, so existing seller tooling works unchanged:
///
///     FastSign.app/signing-assets/<Name>/cert.p12, cert.mobileprovision, cert.txt (password)   Feather's
///     FastSign.app/embedded/*.p12, *.mobileprovision, pass.txt (passwords, one per line)
///
/// Each folder goes through the normal import (pairing by certificate, password ladder, revocation), so a folder
/// holding several .p12s adds them all. A `repos.txt` beside them (one https link per line) adds the seller's repos
/// too; a `setup.json` sets preferences, and a folder may hold only either of those. A folder is imported once: its
/// fingerprint is remembered whatever the outcome, so removing a pre-loaded certificate, repo or setup doesn't bring
/// it back on the next launch, while a new folder (a seller's later copy with a renewed certificate) is still picked
/// up.
enum BundledCertificates {
    struct Group: Sendable, Equatable {
        var name: String
        /// The certificate files and notes, for the certificate import (repos.txt is left out).
        var files: [URL]
        /// The password file's text as written (Feather reads cert.txt whole), tried before anything else.
        var passwords: [String]
        /// Repos from repos.txt, to add once.
        var repos: [URL] = []
        var fingerprint: String
        /// setup.json as written, to apply once (left out of the certificate import).
        var setup: Data? = nil

        var hasCertificate: Bool { files.contains { ["p12", "pfx"].contains($0.pathExtension.lowercased()) } }
    }

    static let reposFile = "repos.txt"
    static let setupFile = PreloadedSetup.fileName
    static let maxRepos = 12

    /// repos.txt: one link per line. Blank lines and lines starting with # are skipped; only https links count.
    static func repoLinks(_ text: String) -> [URL] {
        var seen: Set<String> = []
        var result: [URL] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"),
                  let url = URL(string: line), url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
                  seen.insert(url.absoluteString.lowercased()).inserted else { continue }
            result.append(url)
            if result.count == maxRepos { break }
        }
        return result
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
        func group(_ name: String, _ all: [URL], passwordFile: String) -> Group? {
            let reposURL = all.first { $0.lastPathComponent.lowercased() == reposFile }
            let repos = reposURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(repoLinks) ?? []
            let setupURL = all.first { $0.lastPathComponent.lowercased() == setupFile }
            let setup = setupURL.flatMap { try? Data(contentsOf: $0) }
            let files = all.filter { $0 != reposURL && $0 != setupURL }
            let hasP12 = files.contains { ["p12", "pfx"].contains($0.pathExtension.lowercased()) }
            guard hasP12 || !repos.isEmpty || setupURL != nil else { return nil }
            var passwords: [String] = []
            if let url = files.first(where: { $0.lastPathComponent.lowercased() == passwordFile }),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                passwords.append(text)
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed != text { passwords.append(trimmed) }
                // pass.txt: one password per line, or "team: password".
                for line in trimmed.split(whereSeparator: \.isNewline).prefix(12) {
                    let line = line.trimmingCharacters(in: .whitespaces)
                    if !line.isEmpty, line != trimmed { passwords.append(line) }
                }
            }
            return Group(name: name, files: hasP12 ? files : [], passwords: passwords, repos: repos, fingerprint: fingerprint(all), setup: setup)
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
