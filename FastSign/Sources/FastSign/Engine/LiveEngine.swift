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
    /// Set by the run just before it reports `.done` (Contract: lastReceipt).
    @ObservationIgnored private(set) var lastReceipt: InstallReceipt?
    /// B25: the Imports/<uuid> folder the current Get reads, kept when newer imports clear old ones.
    @ObservationIgnored private var importInUse: String?
    /// Imports Library records point at (ImportedIPA): kept so Reinstall can sign them again. nil until the app says.
    @ObservationIgnored private var keptImports: Set<String>?
    @ObservationIgnored private static let activeKey = "engine.activeCertificate"

    init() {
        certificates = store.loadAll().sorted { $0.expires > $1.expires }
        activeID = UserDefaults.standard.string(forKey: Self.activeKey)
        Self.cleanStaleWork()
    }

    // MARK: Certificates

    /// The import: read files and links, unlock and pair (CertificateIntake), check revocation for every
    /// candidate, decide, save. Never throws; every outcome is a result the sheet can act on.
    func importCertificate(_ request: CertificateImportRequest) async -> CertificateImportResult {
        let store = self.store
        let existing = certificates
        let device = DeviceContext.current
        let storePassword = CertificateImporter.newStorePassword()
        func problem(_ k: CertificateImportProblem.Kind, file: String? = nil) -> CertificateImportResult {
            .problem(Copy.problem(k, file: file, date: nil, found: .init()))
        }

        // 1. Files, read now, inside the coordinator.
        let picked = await Task.detached(priority: .userInitiated) { CertificateImporter.read(request.files) }.value
        if let f = picked.tooLarge { return problem(.tooLarge, file: f) }
        if let f = picked.unreadable { return problem(.unreadableFile, file: f) }
        var files = picked.files
        var linkPasswords: [String] = []

        // 2. Links: Feather's inline form only, so a link never makes FastSign fetch anything. The
        //    decoded .p12 and profile meet the same size and type checks as files (CertificateIntake.gather).
        for (i, url) in request.links.enumerated() {
            switch CertificateLink.parse(url) {
            case .inline(let p12, let profile, let password):
                files += [IntakeFile(path: "link \(i + 1)/certificate.p12", data: p12),
                          IntakeFile(path: "link \(i + 1)/profile.mobileprovision", data: profile)]
                linkPasswords.append(password)
            case nil: return problem(.linkInvalid)
            }
        }

        // 3. Unlock and pair, off the main actor (PBKDF2 and RC2 tries add up).
        let (allFiles, passwords) = (files, linkPasswords)
        let analysis = await Task.detached(priority: .userInitiated) {
            CertificateIntake.analyse(CertificateIntake.gather(allFiles, linkPasswords: passwords),
                                      typed: request.password, exportPassword: storePassword)
        }.value

        // 4. Revocation for every candidate certificate, before choosing (a revoked one never wins).
        var seen = Set<String>()
        let leaves = analysis.pairs.map(\.identity).filter { seen.insert($0.info.sha256).inserted }
            .map { (sha256: $0.info.sha256, leaf: $0.leafDER, issuer: $0.issuerDER) }
        let revocation = leaves.isEmpty ? [:] : await RevocationCheck.check(leaves)
        let ctx = CertificateIntake.Context(now: Date(), device: device, revocation: revocation)

        // 5. Decide and save.
        switch CertificateIntake.decide(analysis, ctx, choice: request.choice, skipLocked: request.skipLocked) {
        case .problem(let p): return .problem(p)
        case .choose(let c, let found): return .choose(c, found)
        case .ready(let pair, let found, let notes, let alternatives):
            // D16: the sheet was closed or cancelled while this ran: save nothing.
            if Task.isCancelled { return problem(.couldNotSave) }
            let cert = CertificateIntake.certificate(pair, ctx: ctx)
            let saved: CertificateImporter.Saved
            do {
                saved = try await Task.detached(priority: .userInitiated) {
                    try CertificateImporter.save(pair, cert: cert, storePassword: storePassword, existing: existing,
                                                 store: store)
                }.value
            } catch {
                return .problem(Copy.problem(.couldNotSave, file: nil, date: nil, found: found))
            }
            let (final, outcome): (Certificate, CertificateImportReport.Outcome) = switch saved {
            case .added: (cert, .added)
            case .alreadyAdded(let c): (c, .alreadyAdded)
            case .profileUpdated(let c): (c, .profileUpdated)
            }
            // D16: cancelled during the save: a certificate that's new is taken out again. (One that was already
            // there stays; a newer profile for it is kept, as the user meant to add exactly that.)
            if Task.isCancelled, outcome == .added {
                store.remove(final.id)
                return problem(.couldNotSave)
            }
            certificates.removeAll { $0.id == final.id }
            certificates.append(final)
            certificates.sort { $0.expires > $1.expires }
            if activeID == nil || !certificates.contains(where: { $0.id == activeID }) { setActive(final) }
            if final.revoked == nil { Task { _ = await self.checkRevocation(final) } }
            return .ready(final, CertificateImportReport(outcome: outcome, notes: notes, alternatives: alternatives,
                                                         found: found))
        }
    }

    /// Older entry point: the recommended pair when there's a choice, problems as CertificateImportError.
    func importCertificate(files: [URL], password: String?) async throws -> Certificate {
        var request = CertificateImportRequest(files: files, password: password)
        var result = await importCertificate(request)
        if case .choose(let candidates, _) = result, let pick = candidates.first(where: \.recommended) ?? candidates.first {
            request.choice = pick.id
            result = await importCertificate(request)
        }
        switch result {
        case .ready(let cert, _): return cert
        case .problem(let p): throw CertificateImportError(p)
        case .choose: throw CertificateImportError.invalid("Choose one of the certificates.")
        }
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

    /// When preflight last asked Apple about each certificate, answered or not.
    @ObservationIgnored private var revocationTried: [String: Date] = [:]

    /// OCSP straight to Apple. Best effort: nil means unknown (Engine/Revocation.swift).
    func checkRevocation(_ certificate: Certificate) async -> Certificate {
        var cert = certificates.first { $0.id == certificate.id } ?? certificate
        let p = store.paths(cert.id)
        guard let leaf = try? Data(contentsOf: p.leaf) else { return cert }
        let result = await RevocationCheck.check(leaf: leaf, issuer: try? Data(contentsOf: p.issuer), timeout: 8)
        guard result.revoked != nil else { return cert }
        cert.revoked = result.revoked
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
        var keep: Set<String> = [dir.lastPathComponent]
        if let importInUse { keep.insert(importInUse) }
        keep.formUnion(keptImports ?? [])
        let imports = Self.importsDir
        let local: URL = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            // B25: imports nothing can use any more go first, so they never add up.
            LibraryStorage.pruneImports(imports, keeping: keep, olderThan: LibraryStorage.importGrace)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var name = url.lastPathComponent
            if !name.lowercased().hasSuffix(".ipa") { name = (name as NSString).deletingPathExtension + ".ipa" }
            let dest = dir.appendingPathComponent(name)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            // D7: one copy at a time, retried when the provider is busy.
            do {
                try await LibraryStorage.copyIn(to: dest) { dest in
                    var copyError: Error?
                    var coordError: NSError?
                    // copyItem clones on APFS, so even big IPAs copy instantly when they're on the same volume.
                    NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { readURL in
                        do { try FileManager.default.copyItem(at: readURL, to: dest) } catch { copyError = error }
                    }
                    if let e = copyError ?? coordError { throw e }
                    if !FileManager.default.fileExists(atPath: dest.path) { throw CocoaError(.fileReadNoSuchFile) }
                }
            } catch {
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
        if let c = cert, RevocationCheck.due(checkedAt: c.checkedAt, triedAt: revocationTried[c.id]) {
            revocationTried[c.id] = Date()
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
        case true?: add("cert.device", "This \(Device.name)", "Included", .ok)
        case false?: add("cert.device", "This \(Device.name)", "Not included", .blocker,
                         "This \(Device.name) isn't in the certificate's profile, so iOS will refuse the app. Ask for this \(Device.name) to be added.")
        case nil: add("cert.device", "This \(Device.name)", "Unknown", .info, "FastSign can't tell if this \(Device.name) is in the profile.")
        }

        // App
        if let inspection, inspection.encrypted {
            // B26: EncryptedPolicy holds the rule and the copy (refuse the app, or remove encrypted extensions).
            switch EncryptedPolicy.decide(encryptedParts: inspection.encryptedParts ?? ["(app)"]) {
            case let .refuse(_, _, _, preflight):
                add("app.encrypted", "Encryption", "Encrypted", .blocker, preflight)
            case let .remove(_, names, _, preflight):
                // Calm: nothing to do, the app installs without them (the done screen says it again).
                add("app.encrypted", "Encryption", names.count == 1 ? "1 extension encrypted" : "\(names.count) extensions encrypted", .info, preflight)
            case .fine:
                add("app.encrypted", "Encryption", "Decrypted", .ok)
            }
        } else if inspection != nil {
            add("app.encrypted", "Encryption", "Decrypted", .ok)
        }

        let minOS = inspection?.minimumOS ?? minimumOS ?? ""
        if !minOS.isEmpty {
            let device = UIDevice.current.systemVersion
            if AppInspector.compareVersions(minOS, device) > 0 {
                add("app.minOS", "Needs iOS", minOS, .blocker, "This app needs iOS \(minOS) and this \(Device.name) has \(device). Update iOS or pick an older version.")
            } else {
                add("app.minOS", "Needs iOS", minOS, .ok)
            }
        }

        // C5: an iPad-only app on an iPhone, or capabilities this device can't have.
        if let fit = AppInspector.deviceFit(family: inspection?.deviceFamily, capabilities: inspection?.requiredCapabilities,
                                            arm64: inspection?.arm64, isPad: Device.isPad) {
            add("app.device", "Made for", fit.value, fit.blocker ? .blocker : .warning, fit.detail)
        }

        // Explicit App ID profiles keep each app's own bundle ID (only application-identifier is pinned).
        let finalID = inspection?.bundleID ?? bundleID
        add("app.bundleID", "Bundle ID", finalID, .ok)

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

        // Installed copy: the ledger's check scheme first, so iOS 27's proxy can't hide another team's copy.
        let copy = Workspace.copy(finalID)
        switch copy.installed {
        case true?:
            if let team = copy.teamID, !team.isEmpty, team != cert.teamID {
                add("app.installed", "Installed", copy.version ?? "Yes", .warning, Self.otherTeamDetail)
            } else {
                add("app.installed", "Installed", copy.version ?? "Yes", .ok)
            }
        case false?: add("app.installed", "Installed", "No", .ok)
        case nil: break   // can't tell on this iOS; the UI adds what Library knows (AppModel.libraryChecks)
        }

        // C9: an explicit App ID gives every app signed with it one identity in iOS.
        if let profile, !profile.isWildcard {
            let others = InstallLedger.sharingIdentity(appID: profile.applicationIdentifier, except: finalID)
            if others.isEmpty {
                add("cert.appID", "App ID", "One app", .info,
                    "This certificate has one App ID, so every app signed with it shares one identity in iOS. Sign one app with it.")
            } else {
                add("cert.appID", "App ID", "Shared", .warning,
                    "Another app signed with this certificate is installed, and both share one identity in iOS: file pickers, Open in and Now Playing can reach the wrong app.")
            }
        }

        // Space
        // Space. Callers pass the catalogue's IPA size (download, deleted after unzip) or, for a local
        // import, the inspection's unpacked size (the IPA is kept). SignPipeline rechecks with the exact plan.
        let local = inspection != nil && sizeBytes == inspection?.sizeBytes
        let plan = local ? SpacePlan.estimate(ipaBytes: nil, unpackedBytes: inspection?.sizeBytes, keepsIPA: true)
            : SpacePlan.estimate(ipaBytes: sizeBytes, unpackedBytes: inspection?.sizeBytes, keepsIPA: false)
        if let plan, let free = Self.freeSpace() {
            let onDisk = local ? plan.ipa : 0
            if free < plan.needFree(onDisk: onDisk) {
                add("device.space", "Free space", SpacePlan.format(free), .blocker, plan.shortfallMessage(free: free, onDisk: onDisk))
            } else {
                add("device.space", "Free space", SpacePlan.format(free), .ok)
            }
        }

        if await reachable {
            add("server.reachable", "Install server", "Reachable", .ok)
        } else {
            add("server.reachable", "Install server", "Unreachable", .blocker,
                "iOS needs FastSign's install server to show the install prompt and it can't be reached. Check your connection, VPN or DNS filter.")
        }
        return out
    }

    /// A11: said before Install when another developer's copy is on the iPhone.
    static let otherTeamDetail = "A copy from another developer is installed, and iOS won't replace it. Delete the old copy first; that clears its data. Or install a second copy."

    /// Either manifest host answering is enough.
    nonisolated static func manifestReachable() async -> Bool {
        for b in [ManifestEndpoint.base, ManifestEndpoint.fallback] {
            var req = URLRequest(url: b, timeoutInterval: 4)
            req.httpMethod = "HEAD"
            // Any HTTP answer (even 400 for missing parameters) proves the host is reachable.
            if (try? await URLSession.shared.data(for: req)).map({ $0.1 is HTTPURLResponse }) == true { return true }
        }
        return false
    }

    nonisolated static func freeSpace() -> Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: Install

    func install(_ source: AppSource, title: String, options: SignOptions) -> AsyncStream<InstallStage> {
        start(source, title: title, options: options, cert: activeCertificate, selfUpdate: nil)
    }

    /// One Get with `cert`. `selfUpdate`: FastSign signing a newer FastSign over itself.
    private func start(_ source: AppSource, title: String, options: SignOptions, cert: Certificate?,
                       selfUpdate: SelfUpdate.Target?, refusal: SelfUpdate.Problem? = nil) -> AsyncStream<InstallStage> {
        current?.cancel()
        let (stream, cont) = AsyncStream<InstallStage>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let run = InstallRun(cont: cont)
        current = run
        lastReceipt = nil
        run.onDone = { [weak self] receipt in self?.lastReceipt = receipt }
        cont.onTermination = { reason in
            if case .cancelled = reason { Task { @MainActor in run.cancel() } }
        }
        guard let cert else {
            run.finish(.failed(InstallFailure(title: "No certificate", reason: "There's no certificate to sign with.", action: "Add a certificate", log: "")))
            return stream
        }
        if let refusal {
            run.finish(.failed(InstallFailure(title: refusal.title, reason: refusal.reason, action: nil, log: "self-update: \(refusal)")))
            return stream
        }
        let paths = store.paths(cert.id)
        guard let password = Keychain.get(account: cert.id) else {
            run.finish(.failed(InstallFailure(title: "Certificate password missing",
                                              reason: "FastSign can't read this certificate's password from the Keychain. Remove the certificate and add it again.",
                                              action: nil, log: "keychain: no password item for \(cert.id)")))
            return stream
        }
        if case .local(let url) = source, url.path.hasPrefix(Self.importsDir.path) {
            importInUse = url.deletingLastPathComponent().lastPathComponent
        }
        // From the tap, while FastSign is in the foreground: continued processing on iOS 26+, else a grace
        // period. Notification permission is asked once the Get is underway (InstallRun.perform).
        var hasDownload = false
        if case .remote = source { hasDownload = true }
        let bg = BackgroundWork(title: title, hasDownload: hasDownload) { [weak run] line in
            Task { @MainActor in run?.log(line) }
        }
        bg.onExpire = { [weak run] in run?.backgroundExpired() }
        bg.onGraceExpired = { [weak run] in run?.gracePeriodEnded() }
        run.background = bg
        bg.start()
        run.task = Task { [weak self] in
            await run.perform(source: source, title: title, options: options, cert: cert, paths: paths, password: password,
                              selfUpdate: selfUpdate)
            if self?.current === run { self?.current = nil }
        }
        return stream
    }

    func cancel() {
        current?.cancel()
        current = nil
    }

    func reopenPrompt() { current?.reopenPrompt() }

    /// The ledger's check scheme first (it answers on every iOS), then LaunchServices.
    func isInstalled(bundleID: String) -> Bool {
        if InstallLedger.answers(bundleID) == true { return true }
        return Workspace.isInstalled(bundleID)
    }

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

    func keepImports(_ folders: Set<String>) {
        let first = keptImports == nil
        keptImports = folders
        // B25 at launch: only imports a Library record still points at survive (the inspector and the Get live in
        // memory). Waits for the app's list, so a kept IPA is never cleared before Library has loaded.
        if first {
            let dir = Self.importsDir
            Task.detached(priority: .utility) { LibraryStorage.pruneImports(dir, keeping: folders) }
        }
    }
}

// MARK: Self-update

extension LiveEngine: SelfUpdating {
    /// The certificate FastSign is signed with when it's one of yours, else the active one; and what iOS would say.
    func selfUpdateReadiness() -> SelfUpdateReadiness {
        let target = SelfUpdateLive.target()
        let candidates = certificates.map {
            SelfUpdate.Candidate(id: $0.id, profileUUID: $0.profileUUID, usable: $0.expires > Date() && $0.revoked != true)
        }
        let pick = SelfUpdate.pickCertificate(candidates, signerIDs: SelfUpdateLive.signerIDs,
                                              ownProfileUUID: ProvisioningProfile.own?.uuid, activeID: activeCertificate?.id)
        let cert = pick.flatMap { p in certificates.first { $0.id == p.id } }
        var problems: [SelfUpdate.Problem] = []
        if let cert, let profile = (try? Data(contentsOf: store.paths(cert.id).profile)).flatMap({ try? ProvisioningProfile(data: $0) }) {
            problems = SelfUpdate.problems(target: target, profileTeam: profile.teamID, profileAppID: profile.applicationIdentifier)
        }
        return SelfUpdateReadiness(certificate: cert, reason: pick?.reason, problems: problems, target: target)
    }

    func installSelf(_ source: AppSource, sha256: String?) -> AsyncStream<InstallStage> {
        let r = selfUpdateReadiness()
        var base = SignOptions()
        base.expectedSHA256 = sha256
        return start(source, title: "FastSign", options: SelfUpdate.signOptions(base, target: r.target), cert: r.certificate,
                     selfUpdate: r.target, refusal: r.problems.first)
    }
}

enum FSLog {
    static let engine = Logger(subsystem: "dev.fastsign", category: "engine")
}
