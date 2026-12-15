import Foundation
import os
import Observation
import UIKit

/// Errors from importIPA / inspect, phrased as cause + one action.
struct EngineError: LocalizedError, Sendable {
    var message: String
    var errorDescription: String? { message }
}

/// The real engine: everything happens on this iPhone. The only network calls are the catalogue download (when the
/// source is remote), the OCSP check to Apple and the manifest echo that iOS itself fetches.
@MainActor
@Observable
final class LiveEngine: SigningEngine {
    private(set) var certificates: [Certificate] = []
    private var activeID: String?

    var activeCertificate: Certificate? {
        certificates.first { $0.id == activeID } ?? certificates.first
    }

    @ObservationIgnored private let store = CertificateStore.shared
    @ObservationIgnored private var current: InstallRun?
    @ObservationIgnored private static let activeKey = "engine.activeCertificate"

    init() {
        certificates = store.loadAll().sorted { $0.expires > $1.expires }
        activeID = UserDefaults.standard.string(forKey: Self.activeKey)
        Self.cleanStaleWork()
    }

    // MARK: Certificates

    func importCertificate(files: [URL], password: String?) async throws -> Certificate {
        let store = self.store
        let cert = try await Task.detached(priority: .userInitiated) {
            try CertificateImporter.importFiles(files, password: password, store: store)
        }.value
        certificates.removeAll { $0.id == cert.id }
        certificates.append(cert)
        if activeID == nil || !certificates.contains(where: { $0.id == activeID }) { setActive(cert) }
        Task { _ = await self.checkRevocation(cert) }
        return cert
    }

    func setActive(_ certificate: Certificate) {
        activeID = certificate.id
        UserDefaults.standard.set(certificate.id, forKey: Self.activeKey)
    }

    func remove(_ certificate: Certificate) {
        store.remove(certificate.id)
        certificates.removeAll { $0.id == certificate.id }
        if activeID == certificate.id {
            activeID = certificates.first?.id
            UserDefaults.standard.set(activeID, forKey: Self.activeKey)
        }
    }

    /// OCSP straight to Apple. Best effort: the response signature isn't verified, nil means unknown.
    func checkRevocation(_ certificate: Certificate) async -> Certificate {
        var cert = certificates.first { $0.id == certificate.id } ?? certificate
        let p = store.paths(cert.id)
        guard let leaf = try? Data(contentsOf: p.leaf), let issuer = try? Data(contentsOf: p.issuer),
              let body = ZS.ocspRequest(leaf: leaf, issuer: issuer),
              let info = ZS.certInfo(leaf) else { return cert }
        let responder = URL(string: info.ocspURL.isEmpty ? "http://ocsp.apple.com/ocsp03-wwdrg3" : info.ocspURL)
        guard let responder else { return cert }
        var req = URLRequest(url: responder, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/ocsp-request", forHTTPHeaderField: "Content-Type")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let parsed = ZS.ocspParse(data, leaf: leaf, issuer: issuer) else { return cert }
        switch parsed.status {
        case 0: cert.revoked = false
        case 1: cert.revoked = true
        default: cert.revoked = nil
        }
        cert.checkedAt = Date()
        try? store.saveMeta(cert)
        if let i = certificates.firstIndex(where: { $0.id == cert.id }) { certificates[i] = cert }
        return cert
    }

    // MARK: Apps

    static var importsDir: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Imports", isDirectory: true)
    }

    func importIPA(_ url: URL) async throws -> (local: URL, inspection: AppInspection) {
        let dir = Self.importsDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let local: URL = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var name = url.lastPathComponent
            if !name.lowercased().hasSuffix(".ipa") { name = (name as NSString).deletingPathExtension + ".ipa" }
            let dest = dir.appendingPathComponent(name)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var copyError: Error?
            var coordError: NSError?
            // copyItem clones on APFS, so even big IPAs copy instantly when they're on the same volume.
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { readURL in
                do { try fm.copyItem(at: readURL, to: dest) } catch { copyError = error }
            }
            if copyError != nil || coordError != nil || !fm.fileExists(atPath: dest.path) {
                try? fm.removeItem(at: dir)
                throw EngineError(message: "Couldn't read \(url.lastPathComponent). Choose the file again.")
            }
            CertificateImporter.removeInboxCopy(url)
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            var d = dir
            try? d.setResourceValues(rv)
            return dest
        }.value
        do {
            return (local, try await inspect(local))
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    func inspect(_ localIPA: URL) async throws -> AppInspection {
        try await Task.detached(priority: .userInitiated) {
            do { return try AppInspector.inspect(ipa: localIPA) } catch let e as AppInspector.InspectError {
                throw EngineError(message: e.errorDescription ?? "This file isn't a valid IPA. Download it again.")
            } catch {
                throw EngineError(message: "This file isn't a valid IPA. Download it again.")
            }
        }.value
    }

    // MARK: Preflight

    func preflight(_ inspection: AppInspection?, sizeBytes: Int64?, minimumOS: String?, bundleID: String) async -> [PreflightCheck] {
        var out: [PreflightCheck] = []
        func add(_ id: String, _ label: String, _ value: String, _ level: PreflightCheck.Level, _ detail: String? = nil) {
            out.append(PreflightCheck(id: id, label: label, value: value, level: level, detail: detail))
        }

        // Start the network checks now, read them at the end.
        async let reachable = Self.manifestReachable()
        var cert = activeCertificate
        if let c = cert, c.checkedAt == nil || c.checkedAt! < Date().addingTimeInterval(-3600) {
            cert = await checkRevocation(c)
        }

        guard let cert else {
            add("cert.none", "Certificate", "None", .blocker, "There's no certificate to sign with. Add one in Library.")
            return out
        }
        let profile = (try? Data(contentsOf: store.paths(cert.id).profile)).flatMap { try? ProvisioningProfile(data: $0) }

        // Expiry
        let days = Int(floor(cert.expires.timeIntervalSinceNow / 86_400))
        if cert.expires < Date() {
            add("cert.expiry", "Expires", "Expired", .blocker, "This certificate has expired. Add a new one in Library.")
        } else if days < 7 {
            add("cert.expiry", "Expires", days < 1 ? "Today" : "\(days) days", .warning,
                "This certificate expires soon and apps signed with it will stop opening. Get a new one before then.")
        } else {
            add("cert.expiry", "Expires", "\(days) days", .ok)
        }

        // Revocation
        switch cert.revoked {
        case true?:
            add("cert.revoked", "Status", "Revoked", .blocker, "Apple has revoked this certificate, so iOS won't open apps signed with it. Add a new one in Library.")
        case false?:
            add("cert.revoked", "Status", "Valid", .ok)
        case nil:
            add("cert.revoked", "Status", "Not checked", .info, "Apple's revocation check didn't answer. FastSign will still try to install.")
        }

        // Type and Developer Mode
        let typeName: String
        switch cert.kind {
        case .development: typeName = "Development"
        case .adHoc: typeName = "Ad hoc"
        case .enterprise: typeName = "Enterprise"
        case .appStore: typeName = "App Store"
        case .unknown: typeName = "Unknown"
        }
        if cert.kind == .development || cert.kind == .adHoc {
            let ownNeedsDevMode = ProvisioningProfile.own.map { !$0.provisionsAllDevices && !$0.devices.isEmpty } ?? false
            if ownNeedsDevMode {
                add("cert.type", "Type", typeName, .ok)
            } else {
                add("cert.type", "Type", typeName, .info,
                    "Apps signed with this certificate need Developer Mode. Turn it on in Settings, Privacy & Security.")
            }
        } else {
            add("cert.type", "Type", typeName, .ok)
        }

        // This device: worked out live from the stored profile, not the value saved at import.
        let includes = profile?.includesThisDevice() ?? cert.includesThisDevice
        FSLog.engine.notice("device check: own=\(ProvisioningProfile.own?.devices.count ?? -1, privacy: .public) ownAll=\(ProvisioningProfile.own?.provisionsAllDevices ?? false, privacy: .public) cert=\(profile?.devices.count ?? -1, privacy: .public) saved=\(String(describing: cert.includesThisDevice), privacy: .public) live=\(String(describing: includes), privacy: .public) overlap=\(Set(ProvisioningProfile.own?.devices ?? []).intersection(profile?.devices ?? []).count, privacy: .public)")
        switch includes {
        case true?: add("cert.device", "This iPhone", "Included", .ok)
        case false?: add("cert.device", "This iPhone", "Not included", .blocker,
                         "This iPhone isn't in the certificate's profile, so iOS will refuse the app. Ask for this iPhone to be added.")
        case nil: add("cert.device", "This iPhone", "Unknown", .info, "FastSign can't tell if this iPhone is in the profile.")
        }

        // App
        if inspection?.encrypted == true {
            add("app.encrypted", "Encryption", "Encrypted", .blocker,
                "This IPA comes from the App Store and is still encrypted, so it won't open. Use a decrypted IPA.")
        } else if inspection != nil {
            add("app.encrypted", "Encryption", "Decrypted", .ok)
        }

        let minOS = inspection?.minimumOS ?? minimumOS ?? ""
        if !minOS.isEmpty {
            let device = UIDevice.current.systemVersion
            if AppInspector.compareVersions(minOS, device) > 0 {
                add("app.minOS", "Needs iOS", minOS, .blocker, "This app needs iOS \(minOS) and this iPhone has \(device). Update iOS or pick an older version.")
            } else {
                add("app.minOS", "Needs iOS", minOS, .ok)
            }
        }

        var finalID = inspection?.bundleID ?? bundleID
        if let explicit = profile?.explicitBundleID {
            finalID = explicit
            if explicit.caseInsensitiveCompare(Bundle.main.bundleIdentifier ?? "") == .orderedSame {
                // FastSign itself was signed with this one-app profile: installing would overwrite FastSign.
                add("app.bundleID", "Bundle ID", explicit, .blocker,
                    "This certificate's only app ID is FastSign's own, so this would replace FastSign. Use a wildcard certificate.")
            } else if Workspace.installed(explicit) != nil && explicit != (inspection?.bundleID ?? bundleID) {
                add("app.bundleID", "Bundle ID", explicit, .warning,
                    "This certificate signs every app as \(explicit), so this replaces the app you last installed with it.")
            } else {
                add("app.bundleID", "Bundle ID", explicit, .info, "This certificate signs every app with this one bundle ID.")
            }
        } else {
            add("app.bundleID", "Bundle ID", finalID, .ok)
        }

        if let ext = inspection?.extensions, !ext.isEmpty {
            if profile?.isWildcard == false {
                add("app.extensions", "Extensions", "\(ext.count) removed", .info,
                    "Widgets and other extensions are removed because this certificate covers one app only.")
            } else {
                add("app.extensions", "Extensions", "\(ext.count)", .ok)
            }
        }

        if let inj = inspection?.injectedLibraries, !inj.isEmpty {
            add("app.injected", "Tweaks", "\(inj.count)", .info, "Includes \(inj.prefix(3).joined(separator: ", "))\(inj.count > 3 ? " and more" : "").")
        }

        // Installed copy
        if let installed = Workspace.installed(finalID), !installed.isPlaceholder {
            if let team = installed.teamID, !team.isEmpty, team != cert.teamID {
                add("app.installed", "Installed", installed.shortVersion ?? "Yes", .warning,
                    "A copy signed by someone else is installed and iOS will refuse to replace it. Delete it first (its data will be lost) or install a second copy.")
            } else {
                add("app.installed", "Installed", installed.shortVersion ?? "Yes", .ok)
            }
        } else {
            add("app.installed", "Installed", "No", .ok)
        }

        // Space
        let size = sizeBytes ?? inspection?.sizeBytes ?? 0
        if size > 0, let free = Self.freeSpace() {
            let need = size * 2
            let fmt = { (b: Int64) in ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
            if free < need {
                add("device.space", "Free space", fmt(free), .blocker, "Signing needs about \(fmt(need)) free. Free up some space.")
            } else {
                add("device.space", "Free space", fmt(free), .ok)
            }
        }

        if await reachable {
            add("server.reachable", "fastsign.dev", "Reachable", .ok)
        } else {
            add("server.reachable", "fastsign.dev", "Unreachable", .blocker,
                "iOS needs fastsign.dev to show the install prompt and it can't be reached. Check your connection, VPN or DNS filter.")
        }
        return out
    }

    nonisolated static func manifestReachable() async -> Bool {
        var req = URLRequest(url: ManifestEndpoint.base, timeoutInterval: 4)
        req.httpMethod = "HEAD"
        // Any HTTP answer (even 400 for missing parameters) proves the host is reachable.
        return (try? await URLSession.shared.data(for: req)).map { $0.1 is HTTPURLResponse } ?? false
    }

    nonisolated static func freeSpace() -> Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: Install

    func install(_ source: AppSource, title: String, options: SignOptions) -> AsyncStream<InstallStage> {
        current?.cancel()
        let (stream, cont) = AsyncStream<InstallStage>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let run = InstallRun(cont: cont)
        current = run
        cont.onTermination = { reason in
            if case .cancelled = reason { Task { @MainActor in run.cancel() } }
        }
        guard let cert = activeCertificate else {
            run.finish(.failed(InstallFailure(title: "No certificate", reason: "There's no certificate to sign with.", action: "Add a certificate", log: "")))
            return stream
        }
        let paths = store.paths(cert.id)
        let password = store.password(cert.id)
        run.task = Task { [weak self] in
            await run.perform(source: source, title: title, options: options, cert: cert, paths: paths, password: password)
            if self?.current === run { self?.current = nil }
        }
        return stream
    }

    func cancel() {
        current?.cancel()
        current = nil
    }

    func reopenPrompt() { current?.reopenPrompt() }

    func isInstalled(bundleID: String) -> Bool { Workspace.isInstalled(bundleID) }

    func open(bundleID: String) -> Bool { Workspace.open(bundleID) }

    /// Work folders left behind by a crash or a kill.
    private static func cleanStaleWork() {
        let tmp = FileManager.default.temporaryDirectory
        let items = (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        for u in items where u.lastPathComponent.hasPrefix("install-") || u.lastPathComponent.hasPrefix("inspect-")
            || u.lastPathComponent.hasPrefix("cert-import-") {
            try? FileManager.default.removeItem(at: u)
        }
    }
}


enum FSLog {
    static let engine = Logger(subsystem: "dev.fastsign", category: "engine")
}
