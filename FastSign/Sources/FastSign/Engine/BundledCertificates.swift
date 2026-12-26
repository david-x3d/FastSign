import Foundation
#if canImport(CryptoKit)
import CryptoKit
#elseif canImport(Crypto)
import Crypto
#endif

/// Certificates that were put inside this copy of FastSign, so it already has one when you open it. Two ways to do
/// that:
///
/// - FastSign.app/signing-assets/<Name>/cert.p12, cert.mobileprovision, cert.txt (the password). Same as Feather.
/// - FastSign.app/embedded/*.p12, *.mobileprovision, pass.txt (passwords, one on each line).
///
/// They go through the normal import. A `repos.txt` next to them adds sources, one https link on each line, and a
/// `setup.json` changes settings. A folder can also have just one of those.
///
/// Each folder is only added once, even if it didn't work. That way, if you remove a certificate it doesn't come back
/// the next time you open the app. A changed folder counts as a new one.
enum BundledCertificates {
    struct Group: Sendable, Equatable {
        var name: String
        /// The certificate files and notes, for the certificate import (repos.txt is left out).
        var files: [URL]
        /// What's in the password file, exactly as it is. Tried first.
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

    /// One link on each line. Skips empty lines, lines with # and anything that isn't https.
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

    /// Names and contents, so a renewed certificate counts as a new folder.
    static func fingerprint(_ files: [URL]) -> String {
        var hash = SHA256()
        for url in files {
            hash.update(data: Data(url.lastPathComponent.lowercased().utf8))
            hash.update(data: (try? Data(contentsOf: url)) ?? Data())
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
