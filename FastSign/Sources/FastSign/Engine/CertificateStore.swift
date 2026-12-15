import Foundation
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

    /// Same certificate, newer profile: swap the profile and the metadata, keep the .p12 and its password.
    func replaceProfile(_ cert: Certificate, profile: Data) throws {
        try profile.write(to: paths(cert.id).profile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try saveMeta(cert)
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

/// Certificate import plumbing around CertificateIntake: reading picked files, links, saving.
/// Runs off the main actor.
enum CertificateImporter {
    /// Reads every picked file into memory inside a file coordinator, straight away (Feather #196: a picker URL read
    /// late can be gone), then tidies Inbox copies. Returns the first file that couldn't be read.
    static func read(_ urls: [URL]) -> (files: [IntakeFile], unreadable: String?, tooLarge: String?) {
        var files: [IntakeFile] = []
        var unreadable: String?
        var tooLarge: String?
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var data: Data?
            var coordError: NSError?
            if IntakeFolder.isFolder(url) {
                // A folder (picked, or staged from one): its files, read like a ZIP's, inside the same scope.
                var inside: [IntakeFile] = []
                NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { readURL in
                    inside = IntakeFolder.read(readURL, name: url.lastPathComponent)
                }
                files += inside
                continue
            }
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { readURL in
                let size = (try? readURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size > CertificateIntake.maxInputBytes { tooLarge = tooLarge ?? url.lastPathComponent; return }
                data = try? Data(contentsOf: readURL, options: .mappedIfSafe)
            }
            if let data { files.append(IntakeFile(path: url.lastPathComponent, data: Data(data))) }
            else if tooLarge == nil { unreadable = unreadable ?? url.lastPathComponent }
            removeInboxCopy(url)
        }
        return (files, unreadable, tooLarge)
    }

    /// A random password for the re-exported .p12, kept in the Keychain. The seller's password is never stored.
    static func newStorePassword() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<24).map { _ in UInt8.random(in: 0...255) }
        }
        return Data(bytes).base64EncodedString()
    }

    enum Saved { case added, alreadyAdded(Certificate), profileUpdated(Certificate) }

    /// Saves a ready pair. Same certificate and profile: already added. Same certificate, another profile: the
    /// profile is replaced (the stored .p12 and its password stay).
    static func save(_ pair: CertificateIntake.Pair, cert: Certificate, storePassword: String,
                     existing: [Certificate], store: CertificateStore) throws -> Saved {
        if var old = existing.first(where: { $0.id == cert.id }) {
            let oldUUID = old.profileUUID ?? (try? ProvisioningProfile(data: Data(contentsOf: store.paths(old.id).profile)))?.uuid
            if oldUUID == cert.profileUUID {
                if cert.revoked != nil { old.revoked = cert.revoked; old.checkedAt = cert.checkedAt }
                old.includesThisDevice = cert.includesThisDevice
                old.profileName = cert.profileName
                old.profileUUID = cert.profileUUID
                try? store.saveMeta(old)
                return .alreadyAdded(old)
            }
            try store.replaceProfile(cert, profile: pair.profile.profile.raw)
            return .profileUpdated(cert)
        }
        try store.save(cert, p12: pair.identity.p12, profile: pair.profile.profile.raw, leaf: pair.identity.leafDER,
                       issuer: pair.identity.issuerDER, password: storePassword)
        return .added
    }

    /// With LSSupportsOpeningDocumentsInPlace = false, iOS copies opened files into Documents/Inbox: tidy up.
    static func removeInboxCopy(_ url: URL) {
        if url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
    }
}
