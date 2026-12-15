import Foundation
import CryptoKit
import Security

/// On-disk certificate storage: Application Support/FastSign/Certificates/<id>/ with the .p12, the profile, the leaf
/// and issuer DER (for OCSP) and meta.json (the Contract `Certificate`). Password lives in the Keychain.
/// Files use complete-until-first-unlock protection and are excluded from backups.
struct CertificateStore: Sendable {
    let root: URL

    static let shared: CertificateStore = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return CertificateStore(root: base.appendingPathComponent("FastSign/Certificates", isDirectory: true))
    }()

    struct Paths {
        let dir: URL
        var p12: URL { dir.appendingPathComponent("identity.p12") }
        var profile: URL { dir.appendingPathComponent("profile.mobileprovision") }
        var leaf: URL { dir.appendingPathComponent("leaf.der") }
        var issuer: URL { dir.appendingPathComponent("issuer.der") }
        var meta: URL { dir.appendingPathComponent("meta.json") }
    }

    func paths(_ id: String) -> Paths { Paths(dir: root.appendingPathComponent(id, isDirectory: true)) }

    func loadAll() -> [Certificate] {
        let fm = FileManager.default
        guard let ids = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }
        let dec = JSONDecoder()
        return ids.compactMap { id in
            guard let data = try? Data(contentsOf: paths(id).meta) else { return nil }
            return try? dec.decode(Certificate.self, from: data)
        }.sorted { $0.expires > $1.expires }
    }

    func save(_ cert: Certificate, p12: Data, profile: Data, leaf: Data, issuer: Data?, password: String) throws {
        let fm = FileManager.default
        let p = paths(cert.id)
        try fm.createDirectory(at: p.dir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let opts: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        try p12.write(to: p.p12, options: opts)
        try profile.write(to: p.profile, options: opts)
        try leaf.write(to: p.leaf, options: opts)
        if let issuer { try issuer.write(to: p.issuer, options: opts) }
        try saveMeta(cert)
        var dir = p.dir
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? dir.setResourceValues(rv)
        try Keychain.set(password, account: cert.id)
    }

    func saveMeta(_ cert: Certificate) throws {
        let data = try JSONEncoder().encode(cert)
        try data.write(to: paths(cert.id).meta, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func remove(_ id: String) {
        try? FileManager.default.removeItem(at: paths(id).dir)
        Keychain.delete(account: id)
    }

    func password(_ id: String) -> String { Keychain.get(account: id) ?? "" }
}

enum Keychain {
    static let service = "dev.fastsign.certificate"

    static func set(_ value: String, account: String) throws {
        delete(account: account)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(value.utf8),
        ]
        let status = SecItemAdd(q as CFDictionary, nil)
        if status != errSecSuccess { throw CertificateImportError.invalid("Couldn't save the password in the Keychain (\(status)).") }
    }

    static func get(account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }
}

/// Certificate import. Runs off the main actor.
enum CertificateImporter {
    struct Result: Sendable {
        var certificate: Certificate
    }

    static func importFiles(_ urls: [URL], password: String?, store: CertificateStore) throws -> Certificate {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("cert-import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }

        var p12s: [URL] = []
        var profiles: [URL] = []
        var passwordHints: [String] = []

        func collect(_ url: URL) {
            let ext = url.pathExtension.lowercased()
            let name = url.lastPathComponent
            if name.hasPrefix("._") || url.path.contains("/__MACOSX/") { return }
            switch ext {
            case "p12", "pfx": p12s.append(url)
            case "mobileprovision", "provisionprofile": profiles.append(url)
            case "txt":
                // Sellers often ship the password in a text file next to the p12.
                if let s = try? String(contentsOf: url, encoding: .utf8), s.count < 400 {
                    for line in s.split(whereSeparator: \.isNewline) {
                        var t = line.trimmingCharacters(in: .whitespaces)
                        if let r = t.range(of: ":") { t = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces) }
                        if !t.isEmpty, t.count <= 64 { passwordHints.append(t) }
                    }
                }
            default: break
            }
        }

        for (i, url) in urls.enumerated() {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let local = scratch.appendingPathComponent("in-\(i)-\(url.lastPathComponent)")
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: nil) { readURL in
                do { try fm.copyItem(at: readURL, to: local) } catch { copyError = error }
            }
            if copyError != nil || !fm.fileExists(atPath: local.path) {
                throw CertificateImportError.missingFiles("Couldn't read \(url.lastPathComponent). Choose the file again.")
            }
            if url.pathExtension.lowercased() == "zip" || ZipSniff.isZip(local) {
                let out = scratch.appendingPathComponent("zip-\(i)", isDirectory: true)
                do { try ZS.unzip(local, to: out) } catch {
                    throw CertificateImportError.invalid("The zip file couldn't be opened. Download it again.")
                }
                if let e = fm.enumerator(at: out, includingPropertiesForKeys: nil) {
                    for case let f as URL in e { collect(f) }
                }
            } else {
                collect(local)
            }
            removeInboxCopy(url)
        }

        guard let p12URL = p12s.first else {
            throw CertificateImportError.missingFiles("No .p12 certificate found. Add the .p12 file that came with the profile.")
        }
        guard !profiles.isEmpty else {
            throw CertificateImportError.missingFiles("No .mobileprovision profile found. Add the profile that came with the certificate.")
        }

        // Password: given one, else empty, else hints from a text file.
        let identity: P12Identity
        var usedPassword = password ?? ""
        do {
            identity = try ZS.openP12(p12URL, password: password)
        } catch let f as ZSignFailure where f.code == ZS.needsPassword && password == nil {
            var found: P12Identity?
            for hint in passwordHints {
                if let id = try? ZS.openP12(p12URL, password: hint) { found = id; usedPassword = hint; break }
            }
            guard let found else { throw CertificateImportError.needsPassword }
            identity = found
        } catch let f as ZSignFailure where f.code == ZS.wrongPassword || f.code == ZS.needsPassword {
            throw password == nil ? CertificateImportError.needsPassword : CertificateImportError.wrongPassword
        } catch let f as ZSignFailure {
            throw CertificateImportError.invalid("\(f.reason) Export the certificate again as .p12.")
        }

        // Pick the profile that contains this certificate.
        var parsed: [(URL, ProvisioningProfile)] = []
        for url in profiles {
            if let data = try? Data(contentsOf: url), let prof = try? ProvisioningProfile(data: data) { parsed.append((url, prof)) }
        }
        guard !parsed.isEmpty else {
            throw CertificateImportError.invalid("The provisioning profile can't be read. Download it again.")
        }
        guard let (profileURL, profile) = parsed.first(where: { $0.1.contains(certificateDER: identity.leafDER) }) else {
            throw CertificateImportError.invalid("This certificate isn't in the provisioning profile. Use the profile that came with this certificate.")
        }

        let kind = profile.kind(leafCommonName: identity.commonName)
        if kind == .appStore {
            throw CertificateImportError.invalid("This is an App Store profile, which can't install apps directly. Use a development or ad hoc profile.")
        }
        if profile.expiration < Date() || identity.notAfter < Date() {
            throw CertificateImportError.invalid("This certificate or profile has expired. Get a new one from your provider.")
        }

        let id = SHA256.hash(data: identity.leafDER).map { String(format: "%02x", $0) }.joined()
        let teamName = profile.teamName.isEmpty ? identity.commonName : profile.teamName
        let cert = Certificate(
            id: id,
            name: identity.commonName,
            teamID: profile.teamID,
            teamName: teamName,
            kind: kind,
            applicationIdentifier: profile.applicationIdentifier,
            expires: min(profile.expiration, identity.notAfter),
            deviceCount: profile.devices.count,
            includesThisDevice: profile.includesThisDevice(),
            grantedEntitlements: profile.entitlements.keys.sorted(),
            appGroups: profile.appGroups,
            revoked: nil,
            checkedAt: nil
        )
        try store.save(cert, p12: try Data(contentsOf: p12URL), profile: profile.raw, leaf: identity.leafDER,
                       issuer: identity.issuerDER, password: usedPassword)
        _ = profileURL
        return cert
    }

    /// With LSSupportsOpeningDocumentsInPlace = false, iOS copies opened files into Documents/Inbox: tidy up.
    static func removeInboxCopy(_ url: URL) {
        if url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
    }
}

enum ZipSniff {
    static func isZip(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        return (try? fh.read(upToCount: 4)) == Data([0x50, 0x4b, 0x03, 0x04])
    }
}
