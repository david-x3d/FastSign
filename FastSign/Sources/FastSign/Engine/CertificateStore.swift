import Foundation
import Security

/// On-disk certificate storage: Application Support/FastSign/Certificates/<id>/ with the .p12, the profile, the leaf
/// and issuer DER (for OCSP) and meta.json (the Contract `Certificate`). Password lives in the Keychain.
/// Files use complete-until-first-unlock protection and are excluded from backups.
struct CertificateStore: Sendable {
    let root: URL

    private static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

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
        let decoder = JSONDecoder()
        return ids.compactMap { id in
            guard let data = try? Data(contentsOf: paths(id).meta) else { return nil }
            return try? decoder.decode(Certificate.self, from: data)
        }.sorted { $0.expires > $1.expires }
    }

    func save(_ cert: Certificate, p12: Data, profile: Data, leaf: Data, issuer: Data?, password: String) throws {
        let fm = FileManager.default
        let files = paths(cert.id)
        try fm.createDirectory(at: files.dir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        try p12.write(to: files.p12, options: Self.writeOptions)
        try profile.write(to: files.profile, options: Self.writeOptions)
        try leaf.write(to: files.leaf, options: Self.writeOptions)
        if let issuer { try issuer.write(to: files.issuer, options: Self.writeOptions) }
        try saveMeta(cert)
        var dir = files.dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        try Keychain.set(password, account: cert.id)
    }

    /// Same certificate, newer profile: swap the profile and the metadata, keep the .p12 and its password.
    func replaceProfile(_ cert: Certificate, profile: Data) throws {
        try profile.write(to: paths(cert.id).profile, options: Self.writeOptions)
        try saveMeta(cert)
    }

    func saveMeta(_ cert: Certificate) throws {
        let data = try JSONEncoder().encode(cert)
        try data.write(to: paths(cert.id).meta, options: Self.writeOptions)
    }

    func remove(_ id: String) {
        try? FileManager.default.removeItem(at: paths(id).dir)
        Keychain.delete(account: id)
    }

    func password(_ id: String) -> String { Keychain.get(account: id) ?? "" }
}

struct KeychainError: Error {
    let status: OSStatus
}

enum Keychain {
    static let service = "dev.fastsign.certificate"

    private static func query(_ account: String, _ extra: [String: Any] = [:]) -> CFDictionary {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        return base.merging(extra) { $1 } as CFDictionary
    }

    static func set(_ value: String, account: String) throws {
        delete(account: account)
        let status = SecItemAdd(query(account, [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(value.utf8),
        ]), nil)
        if status != errSecSuccess { throw KeychainError(status: status) }
    }

    static func get(account: String) -> String? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query(account, [
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]), &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        SecItemDelete(query(account))
    }
}

/// Certificate import plumbing around CertificateIntake: reading picked files and saving. Runs off the main actor.
enum CertificateImporter {
    /// Reads every picked file into memory inside a file coordinator straight away, since a picker URL read late can
    /// be gone, then tidies Inbox copies. Also returns the first file that couldn't be read and the first too large.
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

    enum Saved { case added(Certificate), alreadyAdded(Certificate), profileUpdated(Certificate) }

    /// Saves a ready pair. Same certificate and profile: already added. A newer copy of a stored profile: it's
    /// replaced (the stored .p12, its password and the id stay). Another profile for the same certificate: its own
    /// certificate beside the first.
    static func save(_ pair: CertificateIntake.Pair, cert: Certificate, storePassword: String,
                     existing: [Certificate], store: CertificateStore) throws -> Saved {
        if var old = CertificateIntake.stored(cert, in: existing) {
            let oldUUID = old.profileUUID ?? (try? ProvisioningProfile(data: Data(contentsOf: store.paths(old.id).profile)))?.uuid
            if oldUUID == cert.profileUUID {
                if cert.revoked != nil { old.revoked = cert.revoked; old.checkedAt = cert.checkedAt }
                old.includesThisDevice = cert.includesThisDevice
                old.profileName = cert.profileName
                old.profileUUID = cert.profileUUID
                try? store.saveMeta(old)
                return .alreadyAdded(old)
            }
            var updated = cert
            updated.id = old.id
            try store.replaceProfile(updated, profile: pair.profile.profile.raw)
            return .profileUpdated(updated)
        }
        var added = cert
        // Never the profile's UUID: the profile in this place can be replaced later and the old one come back.
        if existing.contains(where: { $0.id == cert.id }) { added.id = cert.id + "." + UUID().uuidString }
        try store.save(added, p12: pair.identity.p12, profile: pair.profile.profile.raw, leaf: pair.identity.leafDER,
                       issuer: pair.identity.issuerDER, password: storePassword)
        return .added(added)
    }

    /// With LSSupportsOpeningDocumentsInPlace = false, iOS copies opened files into Documents/Inbox: tidy up.
    static func removeInboxCopy(_ url: URL) {
        // Documents/Inbox: files opened in FastSign from elsewhere. tmp/<bundle ID>-Inbox: Files' copies (FilePicker).
        let inTmpInbox = url.deletingLastPathComponent().lastPathComponent.hasSuffix("-Inbox")
            && url.path.contains("/tmp/")
        if url.path.contains("/Documents/Inbox/") || inTmpInbox { try? FileManager.default.removeItem(at: url) }
    }
}
