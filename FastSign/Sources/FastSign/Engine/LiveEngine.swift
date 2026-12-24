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

    private func certificate(_ id: String?) -> Certificate? {
        certificates.first { $0.id == id } ?? activeCertificate
    }

    @ObservationIgnored private let store = CertificateStore.shared
    @ObservationIgnored private var current: InstallRun?
    /// Set by the run once the app is signed (Contract: lastReceipt).
    @ObservationIgnored private(set) var lastReceipt: InstallReceipt?
    @ObservationIgnored private var lastRun: InstallRun?
    var lastAttempt: InstallAttempt? { lastRun?.attempt }
    /// The Imports/<uuid> folder the current Get reads, kept when newer imports clear old ones.
    @ObservationIgnored private var importInUse: String?
    /// Imports Library records point at (ImportedIPA): kept so Reinstall can sign them again. nil until the app says.
    @ObservationIgnored private var keptImports: Set<String>?
    @ObservationIgnored private static let activeKey = "engine.activeCertificate"

    init() {
        certificates = store.loadAll().sorted { $0.expires > $1.expires }
        activeID = UserDefaults.standard.string(forKey: Self.activeKey)
        Self.cleanStaleWork()
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { _ in
            BurrowDesk.shared.clear()
        }
    }

    // MARK: - Certificates

    /// The import: read files and links, unlock and pair (CertificateIntake), check revocation for every
    /// candidate, decide, save. Never throws; every outcome is a result the sheet can act on.
    func importCertificate(_ request: CertificateImportRequest) async -> CertificateImportResult {
        let store = self.store
        let existing = certificates
        let device = DeviceContext.current
        let storePassword = CertificateImporter.newStorePassword()
        func problem(_ kind: CertificateImportProblem.Kind, file: String? = nil) -> CertificateImportResult {
            .problem(CertificateCopy.problem(kind, file: file, date: nil, found: .init()))
        }

        // 1. Files, read now, inside the coordinator.
        let picked = await Task.detached(priority: .userInitiated) { CertificateImporter.read(request.files) }.value
        if let file = picked.tooLarge { return problem(.tooLarge, file: file) }
        if let file = picked.unreadable { return problem(.unreadableFile, file: file) }
        var files = picked.files
        var linkPasswords = request.passwords

        // 2. Links: Feather's inline form only, so a link never makes FastSign fetch anything. The
        //    decoded .p12 and profile meet the same size and type checks as files (CertificateIntake.gather).
        for (index, url) in request.links.enumerated() {
            switch CertificateLink.parse(url) {
            case .inline(let p12, let profile, let password):
                files += [IntakeFile(path: "link \(index + 1)/certificate.p12", data: p12),
                          IntakeFile(path: "link \(index + 1)/profile.mobileprovision", data: profile)]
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
        let context = CertificateIntake.Context(now: Date(), device: device, revocation: revocation)

        // 5. Decide and save. Several equally good certificates are all added, the recommended one first.
        var decision = CertificateIntake.decide(analysis, context, choice: request.choice, skipLocked: request.skipLocked)
        if case .choose(let candidates, _) = decision, let pick = candidates.first(where: \.recommended) ?? candidates.first {
            decision = CertificateIntake.decide(analysis, context, choice: pick.id, skipLocked: request.skipLocked)
        }
        switch decision {
        case .problem(let problem): return .problem(problem)
        case .choose(let candidates, let found): return .choose(candidates, found)
        case .ready(let pair, let found, var notes, let alternatives):
            // The sheet was closed or cancelled while this ran: save nothing.
            if Task.isCancelled { return problem(.couldNotSave) }
            let cert = CertificateIntake.certificate(pair, ctx: context)
            let saved: CertificateImporter.Saved
            do {
                saved = try await Task.detached(priority: .userInitiated) {
                    try CertificateImporter.save(pair, cert: cert, storePassword: storePassword, existing: existing,
                                                 store: store)
                }.value
            } catch {
                return .problem(CertificateCopy.problem(.couldNotSave, file: nil, date: nil, found: found))
            }
            let (final, outcome): (Certificate, CertificateImportReport.Outcome) = switch saved {
            case .added(let new): (new, .added)
            case .alreadyAdded(let existing): (existing, .alreadyAdded)
            case .profileUpdated(let updated): (updated, .profileUpdated)
            }
            // Cancelled during the save: a certificate that's new is taken out again. (One that was already
            // there stays; a newer profile for it is kept, as the user meant to add exactly that.)
            if Task.isCancelled, outcome == .added {
                store.remove(final.id)
                return problem(.couldNotSave)
            }
            keep(final)
            if activeID == nil || !certificates.contains(where: { $0.id == activeID }) { setActive(final) }

            let alsoAdded = await addExtras(CertificateIntake.extras(analysis, context, besides: pair), context, storePassword: storePassword)
            certificates.sort { $0.expires > $1.expires }
            if !alsoAdded.isEmpty {
                notes.removeAll { $0.kind == .otherPairs }
                notes.insert(CertificateIntake.alsoAddedNote(alsoAdded.count), at: 0)
            }
            return .ready(final, CertificateImportReport(outcome: outcome, notes: notes, alternatives: alternatives,
                                                         found: found, alsoAdded: alsoAdded))
        }
    }

    /// The rest of a multi-certificate ZIP: saved as well, never made active. One that fails to save is skipped quietly;
    /// the chosen certificate is what the sheet reports on.
    private func addExtras(_ pairs: [CertificateIntake.Pair], _ context: CertificateIntake.Context, storePassword: String) async -> [Certificate] {
        let store = self.store
        var added: [Certificate] = []
        for pair in pairs where !Task.isCancelled {
            let cert = CertificateIntake.certificate(pair, ctx: context)
            let known = certificates
            let saved = try? await Task.detached(priority: .userInitiated) {
                try CertificateImporter.save(pair, cert: cert, storePassword: storePassword, existing: known, store: store)
            }.value
            switch saved {
            case .added(let stored), .profileUpdated(let stored):
                keep(stored)
                added.append(stored)
            case .alreadyAdded, nil: continue
            }
        }
        return added
    }

    /// Lists a saved certificate, in place of its older self, and asks Apple about it if nobody has.
    private func keep(_ certificate: Certificate) {
        certificates.removeAll { $0.id == certificate.id }
        certificates.append(certificate)
        if certificate.revoked == nil { Task { _ = await self.checkRevocation(certificate) } }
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
        let paths = store.paths(cert.id)
        guard let leaf = try? Data(contentsOf: paths.leaf) else { return cert }
        let result = await RevocationCheck.check(leaf: leaf, issuer: try? Data(contentsOf: paths.issuer), timeout: 8)
        guard result.revoked != nil else { return cert }
        cert.revoked = result.revoked
        cert.checkedAt = Date()
        // Apple's answer is about the certificate, so it holds for every profile stored with it.
        for index in certificates.indices where certificates[index].leafID == cert.leafID {
            certificates[index].revoked = cert.revoked
            certificates[index].checkedAt = cert.checkedAt
            try? store.saveMeta(certificates[index])
        }
        return certificates.first { $0.id == cert.id } ?? cert
    }

    /// The profile saved with a certificate, nil when it's missing or unreadable.
    private func storedProfile(_ cert: Certificate) -> ProvisioningProfile? {
        (try? Data(contentsOf: store.paths(cert.id).profile)).flatMap { try? ProvisioningProfile(data: $0) }
    }

    // MARK: - Apps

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
            // Imports nothing can use any more go first, so they never add up.
            LibraryStorage.pruneImports(imports, keeping: keep, olderThan: LibraryStorage.importGrace)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var name = url.lastPathComponent
            if !name.lowercased().hasSuffix(".ipa") { name = (name as NSString).deletingPathExtension + ".ipa" }
            let dest = dir.appendingPathComponent(name)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            // One copy at a time, retried when the provider is busy.
            do {
                try await LibraryStorage.copyIn(to: dest) { dest in
                    var copyError: Error?
                    var coordinationError: NSError?
                    // copyItem clones on APFS, so even big IPAs copy instantly when they're on the same volume.
                    NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readURL in
                        do { try FileManager.default.copyItem(at: readURL, to: dest) } catch { copyError = error }
                    }
                    if let error = copyError ?? coordinationError { throw error }
                    if !FileManager.default.fileExists(atPath: dest.path) { throw CocoaError(.fileReadNoSuchFile) }
                }
            } catch {
                try? fm.removeItem(at: dir)
                throw EngineError(message: "Couldn't read \(url.lastPathComponent). Choose the file again.")
            }
            CertificateImporter.removeInboxCopy(url)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = dir
            try? folder.setResourceValues(values)
            return dest
        }.value
        // Signing can start with the hashes while the file is being read and its page opens.
        if BurrowSigner.enabled { Task.detached(priority: .userInitiated) { _ = try? BurrowDesk.shared.open(local) } }
        do {
            return (local, try await inspect(local))
        } catch {
            BurrowDesk.shared.close(local)
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    func inspect(_ localIPA: URL) async throws -> AppInspection {
        try await Task.detached(priority: .userInitiated) {
            do { return try AppInspector.inspect(ipa: localIPA) } catch let error as AppInspector.InspectError {
                throw EngineError(message: error.errorDescription ?? "This file isn't a valid IPA. Download it again.")
            } catch {
                throw EngineError(message: "This file isn't a valid IPA. Download it again.")
            }
        }.value
    }

    // MARK: - Preflight

    func preflight(_ inspection: AppInspection?, sizeBytes: Int64?, minimumOS: String?, bundleID: String,
                   certificateID: String?) async -> [PreflightCheck] {
        var checks: [PreflightCheck] = []
        func add(_ id: String, _ label: String, _ value: String, _ level: PreflightCheck.Level, _ detail: String? = nil) {
            checks.append(PreflightCheck(id: id, label: label, value: value, level: level, detail: detail))
        }

        // Start the network checks now, read them at the end.
        async let reachable = Self.manifestReachable()
        var cert = certificate(certificateID)
        if let due = cert, RevocationCheck.due(checkedAt: due.checkedAt, triedAt: revocationTried[due.id]) {
            revocationTried[due.id] = Date()
            cert = await checkRevocation(due)
        }

        guard let cert else {
            add("cert.none", "Certificate", "None", .blocker, "There's no certificate to sign with. Add one in Library.")
            return checks
        }
        let profile = storedProfile(cert)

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
            // FastSign itself running from a device-listed profile means Developer Mode is already on.
            if ProvisioningProfile.own?.needsDeveloperMode == true {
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
                         "This certificate was made for other devices, so apps signed with it won't install here.")
        case nil: add("cert.device", "This \(Device.name)", "Unknown", .info, "FastSign can't tell if this \(Device.name) is in the profile.")
        }

        // App
        if let inspection, inspection.encrypted {
            // EncryptedPolicy holds the rule and the copy.
            if let warning = inspection.encryptionWarning { add("app.encrypted", "Encryption", "Encrypted", .warning, warning) }
            switch EncryptedPolicy.decide(encryptedParts: inspection.encryptedParts ?? []) {
            case let .refuse(_, _, _, preflight):
                add("app.encrypted", "Encryption", "Encrypted", .blocker, preflight)
            case let .remove(_, names, _, preflight):
                // Calm: nothing to do, the app installs without them (the done screen says it again).
                add("app.encryptedExtensions", "Encryption", names.count == 1 ? "1 extension encrypted" : "\(names.count) extensions encrypted", .info, preflight)
            case .fine: break
            }
        } else if inspection != nil {
            add("app.encrypted", "Encryption", "Decrypted", .ok)
        }

        let minOS = inspection?.minimumOS ?? minimumOS ?? ""
        if !minOS.isEmpty {
            let device = UIDevice.current.systemVersion
            if AppInspector.compareVersions(minOS, device) > 0 {
                add("app.minOS", "Needs iOS", minOS, .blocker, "This app needs iOS \(minOS) and this \(Device.name) has \(device). Update iOS or pick an older version.")
            } else if let built = inspection?.builtForOS, AppInspector.compareVersions(built, device) > 0 {
                add("app.minOS", "Made for iOS", built, .warning, "This app's code was made for iOS \(built) and this \(Device.name) has \(device), so it may not open.")
            } else {
                add("app.minOS", "Needs iOS", minOS, .ok)
            }
        }

        // An iPad-only app on an iPhone, or capabilities this device can't have.
        if let fit = AppInspector.deviceFit(family: inspection?.deviceFamily, capabilities: inspection?.requiredCapabilities,
                                            arm64: inspection?.arm64, isPad: Device.isPad) {
            add("app.device", "Made for", fit.value, fit.blocker ? .blocker : .warning, fit.detail)
        }

        // Explicit App ID profiles keep each app's own bundle ID (only application-identifier is pinned).
        let finalID = inspection?.bundleID ?? bundleID
        add("app.bundleID", "Bundle ID", finalID, .ok)

        if let extensions = inspection?.extensions, !extensions.isEmpty {
            add("app.extensions", "Extensions", "\(extensions.count)", .ok)
        }

        if let injected = inspection?.injectedLibraries, !injected.isEmpty {
            add("app.injected", "Tweaks", "\(injected.count)", .info,
                "Includes \(injected.prefix(3).joined(separator: ", "))\(injected.count > 3 ? " and more" : "").")
        }

        // Installed copy: the ledger's check scheme first, so iOS 27's proxy can't hide another team's copy.
        let copy = Workspace.copy(finalID)
        switch copy.installed {
        case true?:
            if let team = copy.teamID, !team.isEmpty, team != cert.teamID {
                add("app.installed", "Installed", copy.version ?? "Yes", .warning, Self.otherTeamDetail)
            } else if InstallLedger.changesAppID(finalID, to: cert) {
                add("app.installed", "Installed", copy.version ?? "Yes", .warning, Self.otherAppIDDetail)
            } else {
                add("app.installed", "Installed", copy.version ?? "Yes", .ok)
            }
        case false?: add("app.installed", "Installed", "No", .ok)
        case nil: break   // can't tell on this iOS; the UI adds what Library knows (AppModel.libraryChecks)
        }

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

        switch await reachable {
        case .ok: add("server.reachable", "Install server", "Reachable", .ok)
        case .offline: add("server.reachable", "Internet", "Offline", .blocker, "Connect to Wi-Fi or mobile data to install apps.")
        case .blocked:
            add("server.reachable", "Install server", "Unreachable", .blocker,
                "Apple's install prompt needs FastSign's install server, and it can't be reached. A VPN or DNS filter may be blocking it.")
        }
        return checks
    }

    /// Said before Install when another developer's copy is on the iPhone.
    static let otherTeamDetail = "A copy from another developer is installed, and iOS won't replace it. Delete the old copy first; that clears its data. Or install a second copy."

    /// Said before Install when the copy on the iPhone was signed under another App ID (InstallDiagnosis.otherAppID).
    static let otherAppIDDetail = "The copy on this iPhone was signed under a different App ID, and iOS won't replace it. Use the certificate and profile it was installed with, or delete the old copy first; that clears its data."

    /// Either manifest host answering is enough: the install picks whichever works.
    enum Reach: Sendable { case ok, offline, blocked }

    nonisolated static func manifestReachable() async -> Reach {
        var offline = true
        for host in [ManifestEndpoint.reachabilityProbe, ManifestEndpoint.fallback] {
            var request = URLRequest(url: host, timeoutInterval: 4)
            request.httpMethod = "HEAD"
            // Any HTTP answer proves the host is reachable; the static asset avoids invoking the manifest Worker.
            do {
                if try await URLSession.shared.data(for: request).1 is HTTPURLResponse { return .ok }
                offline = false
            } catch let error as URLError {
                let noNetwork: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff]
                if !noNetwork.contains(error.code) { offline = false }
            } catch { offline = false }
        }
        return offline ? .offline : .blocked
    }

    nonisolated static func freeSpace() -> Int64? {
        SignPipeline.freeSpace(URL(fileURLWithPath: NSHomeDirectory()))
    }

    // MARK: - Install

    /// Signs an app that is on screen before anyone taps Install, with the options the tap would use. Best effort and
    /// silent: the tap signs whatever isn't ready, or has changed.
    func signAhead(_ ipa: URL, options: SignOptions, certificateID: String?) async {
        guard BurrowSigner.enabled, current == nil, let cert = certificate(certificateID), options.certificateApp == nil,
              let profile = storedProfile(cert), let password = Keychain.get(account: cert.id) else { return }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("install-ahead-\(UUID().uuidString)", isDirectory: true)
        let input = InstallRun.signInput(ipa: ipa, deleteAfterUnzip: false, work: work, cert: cert, paths: store.paths(cert.id),
                                         password: password, profile: profile, options: options, checkScheme: InstallRun.freeCheckScheme())
        await Task.detached(priority: .userInitiated) {
            defer { try? FileManager.default.removeItem(at: work) }
            guard (try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)) != nil else { return }
            BurrowDesk.shared.signAhead(input)
        }.value
    }

    func install(_ source: AppSource, title: String, options: SignOptions, certificateID: String?) -> AsyncStream<InstallStage> {
        start(source, title: title, options: options, cert: certificate(certificateID), selfUpdate: nil)
    }

    /// One Get with `cert`. `selfUpdate`: FastSign signing a newer FastSign over itself.
    private func start(_ source: AppSource, title: String, options: SignOptions, cert: Certificate?,
                       selfUpdate: SelfUpdate.Target?, refusal: SelfUpdate.Problem? = nil) -> AsyncStream<InstallStage> {
        current?.cancel()
        let (stream, continuation) = AsyncStream<InstallStage>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let run = InstallRun(cont: continuation)
        current = run
        lastRun = run
        run.describe(title: title, source: source, options: options, cert: cert, selfUpdate: selfUpdate != nil)
        lastReceipt = nil
        run.onSigning = { [weak self, weak run] news in if let run, self?.current === run { self?.onSigning?(news) } }
        run.onSigned = { [weak self] receipt in self?.lastReceipt = receipt }
        // perform() returns once Apple's prompt is open; the run lives on (prompt, transfer, installd) until it
        // finishes, and Show Apple's Prompt Again and Cancel need it until then.
        run.onFinished = { [weak self, weak run] in if let run, self?.current === run { self?.current = nil } }
        continuation.onTermination = { reason in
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
        run.task = Task {
            await run.perform(source: source, title: title, options: options, cert: cert, paths: paths, password: password,
                              selfUpdate: selfUpdate)
        }
        return stream
    }

    func cancel() {
        current?.cancel()
        current = nil
    }

    @ObservationIgnored var onSigning: ((SigningNews) -> Void)?
    var hashed: @Sendable () -> Double? { { BurrowDesk.shared.hashed } }

    func reopenPrompt() { current?.reopenPrompt() }

    /// Installs that ended without the app and have landed since: the ledger learns them, so the copy on the phone
    /// is known again.
    func lateLandings() -> [InstallAttempt] {
        let landed = AttemptLog.store.noteLateLandings { scheme in
            URL(string: "\(scheme)://").map(UIApplication.shared.canOpenURL) ?? false
        }
        for attempt in landed.reversed() {
            guard let scheme = attempt.checkScheme, let team = attempt.new.teamID, let appID = attempt.new.appID else { continue }
            InstallLedger.record(bundleID: attempt.bundleID, scheme: scheme, teamID: team, appID: appID,
                                 version: attempt.new.version, build: attempt.new.build,
                                 certificateID: attempt.new.certificateID, profileID: attempt.new.profileID)
        }
        return landed
    }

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
        let prefixes = ["install-", "inspect-", "cert-import-"]
        for item in items where prefixes.contains(where: { item.lastPathComponent.hasPrefix($0) }) {
            try? FileManager.default.removeItem(at: item)
        }
    }

    func keepImports(_ folders: Set<String>) {
        let first = keptImports == nil
        keptImports = folders
        // At launch only imports a Library record still points at survive (an open app page and the Get live in
        // memory). Waits for the app's list, so a kept IPA is never cleared before Library has loaded.
        if first {
            let dir = Self.importsDir
            Task.detached(priority: .utility) { LibraryStorage.pruneImports(dir, keeping: folders) }
        }
    }
}

// MARK: - Self-update

extension LiveEngine: SelfUpdating {
    /// The certificate FastSign is signed with when it's one of yours, else the active one; and what iOS would say.
    func selfUpdateReadiness() -> SelfUpdateReadiness {
        let target = SelfUpdateLive.target()
        let candidates = certificates.map {
            SelfUpdate.Candidate(id: $0.id, profileUUID: $0.profileUUID, usable: $0.expires > Date() && $0.revoked != true,
                                 fits: SelfUpdate.problems(target: target, profileTeam: $0.teamID,
                                                           profileAppID: $0.applicationIdentifier).isEmpty)
        }
        let pick = SelfUpdate.pickCertificate(candidates, signerIDs: SelfUpdateLive.signerIDs,
                                              ownProfileUUID: ProvisioningProfile.own?.uuid, activeID: activeCertificate?.id)
        let cert = pick.flatMap { pick in certificates.first { $0.id == pick.id } }
        var problems: [SelfUpdate.Problem] = []
        if let cert, let profile = storedProfile(cert) {
            problems = SelfUpdate.problems(target: target, profileTeam: profile.teamID, profileAppID: profile.applicationIdentifier)
        }
        return SelfUpdateReadiness(certificate: cert, reason: pick?.reason, problems: problems, target: target)
    }

    func installSelf(_ source: AppSource, sha256: String?, returningTo: SelfUpdate.Version?) -> AsyncStream<InstallStage> {
        var readiness = selfUpdateReadiness()
        readiness.target.returningTo = returningTo
        var base = SignOptions()
        base.expectedSHA256 = sha256
        return start(source, title: "FastSign", options: SelfUpdate.signOptions(base, target: readiness.target),
                     cert: readiness.certificate, selfUpdate: readiness.target, refusal: readiness.problems.first)
    }
}

enum FSLog {
    static let engine = Logger(subsystem: "dev.fastsign", category: "engine")
}
