import Foundation
import Security

/// Where certificates live: Application Support/FastSign/Certificates/<id>/. The password is in the Keychain. None of
/// it goes in backups.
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
        // All of it or nothing. Without its password it would come back at the next launch and never sign anything.
        var saved = false
        defer { if !saved { remove(cert.id) } }
        try fm.createDirectory(at: files.dir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        try p12.write(to: files.p12, options: Self.writeOptions)
        try profile.write(to: files.profile, options: Self.writeOptions)
        try leaf.write(to: files.leaf, options: Self.writeOptions)
        if let issuer { try issuer.write(to: files.issuer, options: Self.writeOptions) }
        var dir = files.dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        try Keychain.set(password, account: cert.id)
        try saveMeta(cert)      // last, since loadAll goes by this one
        saved = true
    }

    /// Same certificate, newer profile. Swap the profile, keep the .p12 and its password.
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

/// Reading the picked files, and saving what comes out. Not on the main actor.
enum CertificateImporter {
    /// Read everything right away, because the link iOS gives us stops working after a while. Also tells you the first
    /// file we couldn't read, and the first one that was too big.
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
                // A folder gets read like a zip.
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

    /// We save the .p12 with a new random password. The one it came with isn't kept.
    static func newStorePassword() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<24).map { _ in UInt8.random(in: 0...255) }
        }
        return Data(bytes).base64EncodedString()
    }

    enum Saved { case added(Certificate), alreadyAdded(Certificate), profileUpdated(Certificate) }

    /// If we have it already, say so. If it's a newer profile, swap it. If it's another profile for the same
    /// certificate, keep both.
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
        // Not the profile's UUID, because that one can change later and then the old one might come back.
        if existing.contains(where: { $0.id == cert.id }) { added.id = cert.id + "." + UUID().uuidString }
        try store.save(added, p12: pair.identity.p12, profile: pair.profile.profile.raw, leaf: pair.identity.leafDER,
                       issuer: pair.identity.issuerDER, password: storePassword)
        return .added(added)
    }

    /// iOS copies files you open into Documents/Inbox and leaves them there. Clean that up.
    static func removeInboxCopy(_ url: URL) {
        // Files opened from other apps end up in Documents/Inbox, picked ones in tmp/<bundle ID>-Inbox.
        let inTmpInbox = url.deletingLastPathComponent().lastPathComponent.hasSuffix("-Inbox")
            && url.path.contains("/tmp/")
        if url.path.contains("/Documents/Inbox/") || inTmpInbox { try? FileManager.default.removeItem(at: url) }
    }
}
