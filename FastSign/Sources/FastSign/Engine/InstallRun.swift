import CryptoKit
import Foundation
import UIKit

/// One Get, from the tap to .done / .failed.
///
/// Watchdog, after iOS has been asked to open the itms-services link:
///   opened      -> no resign-active and no request in 20 s: the prompt never appeared (DNS, VPN, endpoint down)
///   prompt      -> back to active with no request within 5 s: the user tapped Cancel; 180 s with no answer: timed out
///   transfer    -> asked for its size only: QueueWatch waits for iOS's turn, up to ten minutes; no bytes for 60 s
///                  after iOS began: stalled
///   installing  -> InstallWatch decides: the check scheme answering is done; progress that vanished or a
///                  return from iOS's alert with nothing landing is a refusal, explained by InstallDiagnosis;
///                  60 s + 60 s per GB after the last byte: didn't finish. Replacing a copy: HoldWatch asks the
///                  user to close the old one, and there are five more minutes to do it
///
/// Self-update: no check scheme and no InstallWatch, since success is the new build running after FastSign
/// closes. A pending record is written before Apple's prompt; once iOS has every byte FastSign hands off
/// (SelfUpdate.HandOff: Home Screen, then exit); the next launch compares versions (AppModel).
@MainActor
final class InstallRun {
    enum Phase { case preparing, opened, prompt, transfer, installing, finished }

    private let cont: AsyncStream<InstallStage>.Continuation
    var task: Task<Void, Never>?
    private var phase: Phase = .preparing
    private var log: [String] = []
    /// The same story as named fields, kept on disk as it goes (Copy Log, also after FastSign was closed).
    private(set) var attempt = InstallAttempt()
    private var attemptSavedAt = Date.distantPast
    private var scrubber = AttemptLog.scrubber()
    private let started = Date()
    /// When signing had everything it needs: the download, or the tap for an imported app.
    private var ready = Date()

    private var server: LocalServer?
    private var flash: FlashApp?
    /// The download, which the signer keeps open until told to let go.
    private var downloaded: URL?
    private var downloader: Downloader?
    private var appTitle = ""
    private let keepAlive = KeepAlive()
    private var work: URL?
    private var observers: [NSObjectProtocol] = []
    private var ticker: Task<Void, Never>?

    // Watchdog state
    private var phaseSince = Date()
    private var requested = false
    private var lastByte = Date()
    /// iOS has begun to fetch the app, not just asked for its size.
    private var fetching = false
    private var queued = false
    private var resignedDuringInstall = false
    private var activeAgainAt: Date?
    private var transferFraction = 0.0
    private var installFraction: Double?
    private var watch = InstallWatch(hasScheme: false, proxyReliable: false, limit: 60, workingLimit: 600)
    private var hold = HoldWatch(possible: false, bytes: 0)
    private var held = false
    private var diagnosing = false
    private var enteredBackgroundFromPrompt = false
    private var itmsURL: URL?
    /// The install link again with a new nonce, so each Show Apple's Prompt Again is a fresh request to iOS
    /// rather than a repeat of the link it already answered.
    private var freshItmsURL: (() -> URL)?
    private var promptResigned = false   // the alert made us inactive (pre-27 behaviour)
    private var cancelNoted = false

    // Completion
    private var bundleID = ""
    private var buildVersion = ""
    private var checkScheme: String?
    private var signedProfile: ProvisioningProfile?
    private var before: Workspace.Installed?
    /// A copy was on the iPhone before this install, from the ledger and the proxy.
    private var replacing = false
    private var installedTeam: String?
    /// The App Groups handed out with this app's, when it was given any. Saved once iOS has the app, so installs that
    /// never happen don't use them up.
    private var groupLedger: AppGroupLedger?
    private var notes: [String] = []      // SignPipeline.Output.notes, said on the done screen
    private var signedBytes: Int64 = 0
    private var riskyEntitlements: [String] = []
    private var certificate: Certificate?
    private var certPaths: CertificateStore.Paths?
    private var downloadSpaceChecked = false
    /// Whether this run signs with the profile's explicit ID, for the failure diagnosis only.
    private var usesCertificateID = false
    /// Whether the profile ID was authorised to replace the user's own same-team copy.
    private var replacingCertificateApp = false

    // Self-update
    private var selfUpdate: SelfUpdate.Target?
    private var handOff = SelfUpdate.HandOff()
    private var updateVersion: SelfUpdate.Version?
    private var pending: SelfUpdate.Pending?
    private var handedOff = false
    private var suspendedForStall = false
    private var installdProgress: Double?
    private var installdSeenAt: Date?

    /// Told what this install puts on the phone, once it is signed.
    var onSigned: ((InstallReceipt) -> Void)?
    /// Told how the signing goes (SigningNews).
    var onSigning: ((SigningNews) -> Void)?
    /// Called once the run has ended, however it ended.
    var onFinished: (() -> Void)?

    init(cont: AsyncStream<InstallStage>.Continuation) { self.cont = cont }

    // MARK: - Plumbing

    private func emit(_ stage: InstallStage) {
        guard phase != .finished else { return }
        cont.yield(stage)
        reach(stage)
    }

    // MARK: - The attempt on disk

    /// Before anything can fail: what is being installed and with what.
    func describe(title: String, source: AppSource, options: SignOptions, cert: Certificate?, selfUpdate: Bool) {
        attempt.name = options.displayName ?? title
        attempt.bundleID = options.bundleID ?? ""
        switch source {
        case .local: attempt.source = "imported"
        case .remote(let url): attempt.source = url.host ?? "link"
        }
        attempt.customised = options.isCustomised
        attempt.model = AttemptLog.model
        attempt.iOS = UIDevice.current.systemVersion
        attempt.fastSign = "\(SelfUpdateLive.runningVersion)"
        attempt.freeBytes = LiveEngine.freeSpace()
        // FastSign's own update has its own record for the next launch, and always ends by closing FastSign.
        keepsAttempt = !selfUpdate
        if let cert {
            scrubber.ids = [cert.teamID, cert.applicationIdentifier, cert.leafID, cert.profileUUID ?? ""]
            scrubber.names = AttemptLog.names(cert)
            attempt.new.teamID = cert.teamID
            attempt.new.certificateID = cert.leafID
            attempt.new.profileID = cert.profileUUID
            attempt.new.kind = cert.kind.rawValue
            attempt.new.expires = cert.expires
            attempt.new.revoked = cert.revoked
            attempt.new.deviceIncluded = cert.includesThisDevice
        }
        saveAttempt(now: true)
        if keepsAttempt { AttemptLog.store.prune() }
    }
    private var keepsAttempt = true

    /// `now` for the moments a report turns on; anything else at most once a second.
    private func saveAttempt(now: Bool = false) {
        guard keepsAttempt else { return }
        let date = Date()
        guard now || date.timeIntervalSince(attemptSavedAt) >= 1 else { return }
        attemptSavedAt = date
        attempt.lastAliveAt = date
        AttemptLog.store.save(attempt)
    }

    /// Stages only go forward: the report says how far it got.
    private func reach(_ stage: InstallStage) {
        let reached: InstallAttempt.Stage
        switch stage {
        case .queued: reached = .starting
        case .downloading: reached = .downloading
        case .preparing: reached = .preparing
        case .signing: reached = .signing
        case .verifying: reached = .checking
        case .openingPrompt: reached = .openingPrompt
        case .waitingForApproval: reached = .prompt
        case .installing: reached = phase == .installing ? .installing : .copying
        case .waitingForIOS: reached = .copying
        case .waitingForClose: reached = .installing
        case .done, .failed: return
        }
        guard attempt.outcome == .running, reached > attempt.stage else { return }
        attempt.stage = reached
        saveAttempt(now: true)
    }

    private func endAttempt(_ stage: InstallStage) {
        switch stage {
        case .done:
            attempt.outcome = .installed
            attempt.landedAt = Date()
        case .failed(let failure):
            attempt.outcome = failure.isCancellation ? .cancelled : .failed
            attempt.message = [failure.title + ".", failure.reason, failure.action].compactMap { $0 }.joined(separator: " ")
        default: return
        }
        attempt.endedAt = Date()
        saveAttempt(now: true)
    }

    func finish(_ stage: InstallStage) {
        guard phase != .finished else { return }
        cont.yield(stage)
        endAttempt(stage)
        phase = .finished
        cont.finish()
        // A self-update that failed or was cancelled leaves nothing for the next launch to report.
        if selfUpdate != nil, case .failed = stage { SelfUpdateLive.store.clear() }
        // Apple's prompt can't open in the background, so a failure there is the user's only news.
        if case .failed(let failure) = stage, !failure.isCancellation, UIApplication.shared.applicationState == .background {
            Notify.post(appTitle.isEmpty ? failure.title : "\(appTitle) didn't install", failure.reason)
        }
        teardown()
        onFinished?()
        onFinished = nil
    }

    private func note(_ line: String) {
        let elapsed = String(format: "%6.1f", Date().timeIntervalSince(started))
        let line = "[\(elapsed)] \(scrubber.scrub(line))"
        log.append(line)
        attempt.add(line)
        saveAttempt()
    }

    private func fail(_ title: String, _ reason: String, _ action: String? = "Try Again", detail: String = "",
                      cancellation: Bool = false) {
        if !detail.isEmpty { note(detail) }
        note("Failed: \(title). \(reason)")
        finish(.failed(InstallFailure(title: title, reason: reason, action: action, log: log.joined(separator: "\n"),
                                      isCancellation: cancellation)))
    }

    func cancel() {
        guard phase != .finished else { return }
        downloader?.cancel()
        task?.cancel()
        fail("Install cancelled", "You cancelled the install.", nil, cancellation: true)
    }

    private func teardown() {
        ticker?.cancel()
        ticker = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        server?.stop()
        server = nil
        flash = nil
        if let downloaded { FlashDesk.shared.close(downloaded) }
        keepAlive.stop()
        if let work { DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: work) } }
        work = nil
    }

    // MARK: - Pipeline

    func perform(source: AppSource, title: String, options: SignOptions, cert: Certificate,
                 paths: CertificateStore.Paths, password: String, selfUpdate: SelfUpdate.Target? = nil) async {
        appTitle = title
        self.selfUpdate = selfUpdate
        certificate = cert
        certPaths = paths
        usesCertificateID = options.certificateApp != nil
        replacingCertificateApp = options.replacingCertificateApp
        emit(.queued)
        // Keep FastSign alive from the tap so a download and sign survive leaving the app without a Live Activity.
        keepAlive.start()
        // Notification permission ("ready to install" while away) once the Get is visibly underway, not on the
        // tap itself, so the system prompt never lands mid-animation. Asked once per install of FastSign.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            var ask = true
            #if DEBUG
            // Unattended lens runs never raise a system prompt unless asked (-FSLensNotify YES).
            let defaults = UserDefaults.standard
            ask = defaults.string(forKey: "FSLens") == nil || defaults.bool(forKey: "FSLensNotify")
            #endif
            if ask { Notify.askOnce() }
        }
        note("FastSign engine \(SelfUpdateLive.runningVersion), iOS \(UIDevice.current.systemVersion)")
        note("Certificate: \(cert.kind.rawValue), team \(cert.teamID), \(cert.applicationIdentifier)")
        if let target = selfUpdate {
            handOff = SelfUpdateLive.handOff()
            scrubber.ids += [target.teamID ?? "", target.applicationIdentifier ?? ""]
            note("Self-update over FastSign \(target.running) (\(target.bundleID), team \(target.teamID ?? "?")); hand-off \(handOff.action.rawValue), settle \(handOff.settle) s, exit after \(handOff.exitDelay) s")
        }

        guard let profileData = try? Data(contentsOf: paths.profile),
              let profile = try? ProvisioningProfile(data: profileData),
              FileManager.default.fileExists(atPath: paths.p12.path) else {
            fail("Certificate missing", "The certificate's files can't be read.", "Add the certificate again")
            return
        }
        signedProfile = profile
        // An explicit profile names another app of the certificate's owner.
        if let id = profile.explicitBundleID, id != options.bundleID { scrubber.ids.append(id) }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("install-\(UUID().uuidString)", isDirectory: true)
        self.work = work
        do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) } catch {
            fail("Not enough space", "FastSign couldn't create its work folder.", "Free up space")
            return
        }

        // 1. Source
        let ipa: URL
        var deleteAfterUnzip = false
        switch source {
        case .local(let url):
            ipa = url
            ready = started
            onSigning?(.began)
        case .remote(let url):
            emit(.downloading(received: 0, total: nil))
            let cont = self.cont
            let throttle = Throttle(interval: 0.15)
            let download = Downloader(destination: work.appendingPathComponent("download.ipa"), title: title) { [weak self] received, total in
                guard throttle.ready() else { return }
                if let total, total > 0 { Task { @MainActor in self?.checkDownloadSpace(total: total) } }
                cont.yield(.downloading(received: received, total: total))
            }
            downloader = download
            do {
                ipa = try await download.run(url)
                deleteAfterUnzip = true
                downloaded = ipa
                ready = Date()
                onSigning?(.began)
                note("Downloaded \(ByteCountFormatter.string(fromByteCount: Self.size(ipa), countStyle: .file))")
            } catch {
                if phase == .finished { return }
                switch error {
                case Downloader.DownloadError.http(let code):
                    let copy = DownloadCopy.http(code)
                    fail("Download failed", copy.reason, copy.action, detail: "HTTP \(code) from \(url.host ?? "")")
                case let error as URLError where error.code == .notConnectedToInternet:
                    fail("Download failed", "You're offline.", "Try Again when you're connected")
                default:
                    let ns = error as NSError
                    fail("Download failed", "The download stopped before it finished.",
                         detail: "\(error.localizedDescription) (\(ns.domain) \(ns.code))")
                }
                return
            }
            downloader = nil
            if UIApplication.shared.applicationState == .background {
                note("Downloaded in the background")
            }
            // The signer can hash the app while its download is still being checked.
            if FlashSigner.enabled { Task.detached(priority: .userInitiated) { _ = try? FlashDesk.shared.open(ipa) } }
            // The feed's hash, when it gave one: never sign a file that isn't the one the catalogue lists.
            if let expected = options.expectedSHA256?.lowercased(), !expected.isEmpty {
                let actual = await Task.detached(priority: .userInitiated) { Self.sha256Hex(of: ipa) }.value
                if Task.isCancelled || phase == .finished { return }
                guard let actual else {
                    fail("Download failed", "FastSign couldn't read the downloaded app.", detail: "sha256: file unreadable")
                    return
                }
                guard actual == expected else {
                    fail("Download didn't check out", "The file isn't the one the catalogue lists, so it wasn't signed.",
                         detail: "sha256 expected \(expected), got \(actual)")
                    return
                }
                note("sha256 verified")
            }
            // Source apps come with no hash: at least make sure the link gave an app, not a web page.
            guard Self.looksLikeIPA(ipa) else {
                fail("That link didn't give an app", "The download isn't an app file, so it wasn't signed.",
                     "Try another build", detail: "not a zip: \(Self.size(ipa)) bytes from \(url.host ?? "")")
                return
            }
        }
        if Task.isCancelled || phase == .finished { return }

        // The download may have taken minutes. Recheck the target before handing anything to the signer.
        if options.certificateApp != nil {
            guard let id = options.bundleID, id == profile.explicitBundleID,
                  id.lowercased() != Bundle.main.bundleIdentifier?.lowercased() else {
                fail("Certificate ID unavailable", "Check the selected signing profile.", nil)
                return
            }
            let existing = Workspace.copy(id)
            if existing.installed == true && (!options.replacingCertificateApp || (existing.teamID != nil && existing.teamID != cert.teamID)) {
                fail("Certificate ID already in use", "Turn off Use certificate ID to install alongside the other app.", nil)
                return
            }
        }

        // 2. Completion scheme: one from our pool that no installed app answers yet.
        // Never for FastSign itself: it would answer its own check scheme and hold one of the 20 for good.
        // Nor one an unfinished install could still land with.
        checkScheme = selfUpdate != nil ? nil : Self.freeCheckScheme()
        attempt.checkScheme = checkScheme

        // 3. Unzip, plan, sign, verify, zip (off the main actor).
        var input = Self.signInput(ipa: ipa, deleteAfterUnzip: deleteAfterUnzip, work: work, cert: cert, paths: paths,
                                   password: password, profile: profile, options: options, checkScheme: checkScheme)
        input.selfUpdate = selfUpdate
        let result = await sign(input)
        if phase == .finished { return }
        let out: SignPipeline.Output
        switch result {
        case .success(let output): out = output
        case .failure(let failure):
            fail(failure.title, failure.reason, failure.action, detail: failure.log)
            return
        }
        if out.groupLedger != input.groupLedger, selfUpdate == nil { groupLedger = out.groupLedger }
        note("Signed \(out.name) \(out.version) (\(out.build)) as \(out.bundleID), \(ByteCountFormatter.string(fromByteCount: out.sizeBytes, countStyle: .file))")
        if let target = selfUpdate {
            guard out.bundleID == target.bundleID else {
                fail("Signing failed", "The update wasn't signed as this FastSign.", detail: "signed \(out.bundleID), running \(target.bundleID)")
                return
            }
            updateVersion = SelfUpdate.Version(short: out.version, build: out.build)
        } else if out.bundleID.caseInsensitiveCompare(Bundle.main.bundleIdentifier ?? "") == .orderedSame {
            fail("Can't install this", "It would replace FastSign itself: this certificate only covers FastSign's app ID.",
                 detail: "signed bundle ID \(out.bundleID) equals FastSign's")
            return
        }
        bundleID = out.bundleID
        buildVersion = out.build
        notes = out.notes
        signedBytes = out.sizeBytes
        riskyEntitlements = out.riskyEntitlements
        if !out.riskyEntitlements.isEmpty { note("Kept because the profile grants them: " + out.riskyEntitlements.joined(separator: ", ")) }
        // Apple's prompt with an empty title fails; the signed app's names back up the catalogue's.
        appTitle = InstallTitle.pick([title, out.name], bundleID: out.bundleID)
        before = Workspace.installed(out.bundleID)
        let copy = Workspace.copy(out.bundleID)
        replacing = copy.installed == true || (before != nil && before?.isPlaceholder == false)
        installedTeam = copy.teamID ?? before?.teamID
        scrubber.ids.append(installedTeam ?? "")
        note("Before: \(replacing ? "a copy is installed" : "no copy seen")\(installedTeam.map { ", team \($0)" } ?? ""); proxy \(Workspace.proxyReliable ? "works" : "unreliable on this iOS")")
        watch = InstallWatch(hasScheme: checkScheme != nil, proxyReliable: Workspace.proxyReliable && Workspace.available,
                             limit: InstallWatch.limit(bytes: out.sizeBytes),
                             workingLimit: InstallWatch.workingLimit(bytes: out.sizeBytes))
        if selfUpdate == nil,
           HoldWatch.possible(replacing: replacing, installedTeam: installedTeam, signingTeam: profile.teamID,
                              iOS: UIDevice.current.systemVersion) {
            hold = HoldWatch(possible: true, bytes: out.sizeBytes)
            watch.limit = InstallWatch.updateLimit(bytes: out.sizeBytes)
        }
        recordCopies(out, profile: profile, copy: copy)
        onSigned?(InstallReceipt(bundleID: bundleID, checkScheme: checkScheme, notes: notes, inside: out.inside))

        // Signed. Apple's prompt only opens with FastSign in the foreground, so if the user is away, stop keeping
        // FastSign awake, ask them back with a notification, and wait (suspended) until they open FastSign.
        if UIApplication.shared.applicationState != .active {
            keepAlive.stop()
            if UIApplication.shared.applicationState == .background {
                note("Signed in the background; waiting for FastSign to open")
                Notify.post("\(title) is ready to install", "Open FastSign to finish.")
            }
            while UIApplication.shared.applicationState != .active {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if Task.isCancelled || phase == .finished { return }
            }
            note("Back in FastSign")
            // Let the scene settle before Apple's prompt.
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled || phase == .finished { return }
        }
        Notify.clear()
        // Signed; from here until Apple's prompt is up the screen says so instead of sitting on "Checking".
        emit(.openingPrompt)

        // 4. Serve on loopback and check it answers.
        do {
            let body: ServedBody
            switch out.signed {
            case .zip(let ipa):
                body = try FileBody(ipa)
            case .folder(let folder):
                // Virtual zip (off by default): CRC pass and layout over the signed folder, no zip on disk.
                body = try await Task.detached(priority: .userInitiated) { try VirtualZipBody(folder: folder) }.value
                note("Virtual zip: \(body.size) bytes")
            case .flash(let app):
                body = app
                flash = app
            }
            let localServer = LocalServer(body: body, name: "app.ipa") { [weak self] event in
                Task { @MainActor in self?.serverEvent(event) }
            }
            try await localServer.start()
            server = localServer
        } catch {
            fail("Install didn't start", "FastSign couldn't start its local server.", detail: "\(error)")
            return
        }
        guard let server, await Self.selfCheck(server.url) else {
            fail("Install didn't start", "FastSign's local server didn't answer.")
            return
        }
        note("Serving on 127.0.0.1:\(server.port)")

        // 5. Stay alive, watch the app state, open Apple's prompt.
        keepAlive.start()
        watchAppState()
        let nonce = Self.newNonce()
        let probe = await ManifestEndpoint.reachableItmsURL(ipa: server.url, bundleID: out.bundleID,
                                                            version: out.version, title: appTitle, nonce: nonce)
        let itms: URL
        let host: String
        let base: URL
        switch probe {
        case .reachable(let url, let name, let origin):
            itms = url; host = name; base = origin
        case .unchecked(let url, let name, let origin):
            itms = url; host = name; base = origin
        case .rejected(let status):
            note("Manifest rejected by every host (HTTP \(status))")
            fail("Install didn't start", "The manifest service refused this app's details, so iOS can't install it.",
                 "Try Again; if it happens twice, change the app's name or version in Customise",
                 detail: "HTTP \(status) from every manifest host")
            return
        }
        note("Manifest host: \(host)")
        itmsURL = itms
        freshItmsURL = { [ipa = server.url, bundleID = out.bundleID, version = out.version, title = appTitle] in
            ManifestEndpoint.itmsURL(ipa: ipa, bundleID: bundleID, version: version, title: title, nonce: Self.newNonce(), base: base)
        }
        // The flash signer's app is checked while the prompt is prepared. One that has failed by now is signed again the
        // classic way, and nobody notices; a later failure stops the transfer before iOS has the whole app.
        var again: String?
        switch flash?.checked {
        case .failed(let why): again = why; FlashDesk.shared.distrust()
        case .damaged(let why): again = why       // which the classic path words
        case .running, .passed, nil: break
        }
        if let again {
            note("Signing again the classic way: \(again)")
            // Nothing may hold on to the IPA, or deleting it once it's unpacked frees no space.
            flash = nil
            server.replace(NoBody())
            FlashDesk.shared.close(input.ipa)
            input.flash = false
            let result = await sign(input)
            if phase == .finished { return }
            switch result {
            case .failure(let failure):
                fail(failure.title, failure.reason, failure.action, detail: failure.log)
                return
            case .success(let output):
                do {
                    let body: ServedBody
                    switch output.signed {
                    case .zip(let ipa): body = try FileBody(ipa)
                    case .folder(let folder): body = try await Task.detached(priority: .userInitiated) { try VirtualZipBody(folder: folder) }.value
                    case .flash(let app): body = app
                    }
                    server.replace(body)
                    signedBytes = output.sizeBytes
                } catch {
                    fail("Install didn't start", "FastSign couldn't start its local server.", detail: "\(error)")
                    return
                }
            }
        }
        // From here FastSign may be closed by iOS at any moment, so the next launch must know what to check.
        if selfUpdate != nil { savePending(.prompt) }
        attempt.linkOpenedAt = Date()
        saveAttempt(now: true)
        setPhase(.opened)
        let opened = await UIApplication.shared.open(itms)
        if !opened {
            failNotFetched(title: "Install didn't start", reason: "iOS didn't open the install link.",
                           action: "Try Again; if it happens twice, restart this \(Device.name)")
            return
        }
        note("Opened the install link")
        // iOS 27 shows Apple's alert over FastSign without making it inactive, so resign can't be the signal.
        // Opening succeeded: treat the prompt as up (or about to be) and wait for iOS to ask for the app.
        activeAgainAt = nil
        if phase == .opened { setPhase(.prompt) }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.tick()
            }
        }
    }

    /// What a Get signs with. The sign-ahead for an app on screen builds the same, or it would be for nothing.
    static func signInput(ipa: URL, deleteAfterUnzip: Bool, work: URL, cert: Certificate, paths: CertificateStore.Paths,
                          password: String, profile: ProvisioningProfile, options: SignOptions, checkScheme: String?) -> SignPipeline.Input {
        var input = SignPipeline.Input(ipa: ipa, deleteIPAAfterUnzip: deleteAfterUnzip, work: work, certificate: cert,
                                       p12: paths.p12, password: password, profileURL: paths.profile, profile: profile,
                                       options: options, checkScheme: checkScheme)
        input.icon = options.iconID.map(CustomIcon.folder)
        input.groupLedger = AppGroupLedger.load()
        return input
    }

    /// One from our pool that no installed app answers yet, nor an unfinished install could still land with.
    static func freeCheckScheme() -> String? {
        AttemptStore.freeScheme(SelfUpdate.checkSchemes, reserved: AttemptLog.store.reservedSchemes(),
                                answers: { UIApplication.shared.canOpenURL(URL(string: "\($0)://")!) })
    }

    private func sign(_ input: SignPipeline.Input) async -> Result<SignPipeline.Output, InstallFailure> {
        var input = input
        input.onClassic = { [weak self] in Task { @MainActor in self?.onSigning?(.classic) } }
        let report: @Sendable (InstallStage) -> Void = { [cont = self.cont, weak self] stage in
            cont.yield(stage)
            Task { @MainActor in self?.reach(stage) }
        }
        let lines = LineBuffer()
        let result: Result<SignPipeline.Output, InstallFailure> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try SignPipeline.run(input, report: report, log: { lines.append($0) }))
            } catch let failure as InstallFailure {
                return .failure(failure)
            } catch {
                return .failure(InstallFailure(title: "Signing failed", reason: "Something unexpected went wrong.", action: "Try Again", log: "\(error)"))
            }
        }.value
        lines.drain().forEach(note)
        if case .success(let output) = result {
            if case .flash(let app) = output.signed {
                app.whenSigned(since: ready) { [weak self, files = app.files] seconds in
                    Task { @MainActor in self?.signed(files, in: seconds) }
                }
            } else { signed(output.files, in: Date().timeIntervalSince(ready)) }
        }
        return result
    }

    private func signed(_ files: Int, in seconds: Double) {
        note("\(files) files signed in \(String(format: "%.3f", seconds)) s")
        onSigning?(.signed(files: files, seconds: seconds))
    }

    /// What was on the phone and what is about to replace it.
    private func recordCopies(_ out: SignPipeline.Output, profile: ProvisioningProfile,
                              copy: (installed: Bool?, teamID: String?, version: String?)) {
        attempt.bundleID = out.bundleID
        attempt.signedBytes = out.sizeBytes
        attempt.freeBytes = LiveEngine.freeSpace()
        attempt.proxyWorks = Workspace.proxyReliable
        attempt.developerModeOn = ProvisioningProfile.own?.needsDeveloperMode == true ? true : nil
        attempt.replacing = replacing
        attempt.new.version = out.version
        attempt.new.build = out.build
        attempt.new.teamID = profile.teamID
        attempt.new.appID = InstallAttempt.appID(profile: profile.applicationIdentifier, team: profile.teamID, bundleID: out.bundleID)
        attempt.new.profileID = profile.uuid
        attempt.new.deviceIncluded = profile.includesThisDevice()
        attempt.old.present = replacing ? true : copy.installed
        if replacing {
            attempt.old.teamID = installedTeam
            attempt.old.version = copy.version ?? before?.shortVersion
            attempt.old.build = before?.version
            // The ledger only speaks for the copy FastSign installed, which is there while its scheme answers.
            if InstallLedger.answers(out.bundleID) == true, let entry = InstallLedger.entry(out.bundleID) {
                attempt.old.appID = InstallAttempt.appID(profile: entry.appID, team: entry.teamID, bundleID: out.bundleID)
                attempt.old.version = attempt.old.version ?? entry.version
                attempt.old.build = attempt.old.build ?? entry.build
                attempt.old.certificateID = entry.certificateID
                attempt.old.profileID = entry.profileID
                attempt.old.installedAt = entry.at
            }
        }
        saveAttempt(now: true)
    }

    // MARK: - Watchdog

    /// The user dismissed or missed Apple's alert: show it again. Only before iOS starts fetching.
    func reopenPrompt() {
        guard phase == .prompt || phase == .opened, !requested, let link = freshItmsURL?() ?? itmsURL else { return }
        note("Showing Apple's prompt again")
        itmsURL = link
        activeAgainAt = nil
        promptResigned = false
        enteredBackgroundFromPrompt = false
        cancelNoted = false
        setPhase(.prompt)
        Task { [weak self] in
            let opened = await UIApplication.shared.open(link)
            if !opened { self?.note("iOS didn't open the install link again") }
        }
    }

    nonisolated private static func newNonce() -> String {
        (0..<8).map { _ in UInt8.random(in: 0...255) }.hexString
    }

    private func setPhase(_ newPhase: Phase) {
        guard phase != .finished else { return }
        phase = newPhase
        phaseSince = Date()
        switch newPhase {
        case .prompt: emit(.waitingForApproval)
        case .transfer: emit(.installing(fraction: 0))
        case .installing: emit(.installing(fraction: 0.5))
        default: break
        }
    }

    private func watchAppState() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resigned() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enteredBackground() }
        })
    }

    private func resigned() {
        switch phase {
        case .opened, .prompt:
            if !requested {
                if phase == .opened { note("Apple's prompt is up") }
                promptResigned = true
                setPhase(.prompt)
            }
        case .installing:
            // Usually the user leaving FastSign; sometimes iOS's "Unable to Install" alert.
            resignedDuringInstall = true
        default: break
        }
    }

    /// Before iOS 27, tapping Install can send FastSign to the Home Screen before the first request arrives
    /// (as the ForgeSign README notes). That's Install, not Cancel, so the cancel rule below must not fire.
    private func enteredBackground() {
        attempt.timesAway += 1
        if selfUpdate == nil { note("Left FastSign") }
        saveAttempt(now: true)
        if selfUpdate != nil, phase == .transfer || phase == .installing { note("FastSign is in the background") }
        if phase == .prompt && promptResigned { enteredBackgroundFromPrompt = true; note("Left for the Home Screen from the prompt") }
    }

    private func becameActive() {
        activeAgainAt = Date()
        saveAttempt(now: true)
        if phase == .prompt { note(requested ? "Back from the prompt (Install)" : "Back from the prompt") }
    }

    private func serverEvent(_ event: LocalServer.Event) {
        guard phase != .finished else { return }
        switch event {
        case .request(let range, let head):
            if !requested { note("iOS asked for the app (\(head ? "HEAD" : "GET")\(range.map { " " + $0 } ?? ""))") }
            requested = true
            lastByte = Date()
            if !head { fetchBegan() }
            if attempt.firstRequestAt == nil { attempt.firstRequestAt = lastByte; saveAttempt(now: true) }
            if phase == .opened || phase == .prompt { setPhase(.transfer) }
        case .bytes(let sent, let total):
            lastByte = Date()
            if phase == .opened || phase == .prompt { setPhase(.transfer) }
            if total > 0 { attempt.sentPercent = max(attempt.sentPercent, Int(100 * Double(sent) / Double(total))) }
            attempt.lastByteAt = lastByte
            if phase == .transfer, total > 0 {
                let fraction = 0.5 * Double(sent) / Double(total)
                if fraction - transferFraction >= 0.005 || fraction >= 0.5 {
                    transferFraction = fraction
                    emit(.installing(fraction: fraction))
                }
            }
        case .finished:
            note("iOS has the whole app")
            if let line = flash?.checkNote { note(line) }
            attempt.sentPercent = 100
            attempt.lastByteAt = Date()
            saveAttempt(now: true)
            if phase != .installing { setPhase(.installing) }
            // The groups this app was given stay its own on the next sign (update, reinstall).
            groupLedger?.save()
            if selfUpdate != nil {
                savePending(.sent)
                scheduleHandOff("iOS has every byte")
            }
        case .failed(let why):
            switch flash?.checked {
            case .failed(let reason):
                // Try Again signs it the classic way.
                FlashDesk.shared.distrust()
                fail("Signature check failed", "The signed app didn't pass its check, so iOS didn't get it.", detail: reason)
                return
            case .damaged(let reason):
                fail("Couldn't open the app", "The IPA is damaged or incomplete.", "Download it again", detail: reason)
                return
            case .running, .passed, nil: break
            }
            fail("Install failed", "A file in the signed app couldn't be read while iOS was copying it.", detail: why)
        }
    }

    private func fetchBegan() {
        guard !fetching else { return }
        fetching = true
        guard queued else { return }
        queued = false
        note("iOS started fetching the app")
        if phase == .transfer { emit(.installing(fraction: 0)) }
    }

    private func tick() {
        guard phase != .finished else { ticker?.cancel(); return }
        if Date().timeIntervalSince(attemptSavedAt) >= 15 { saveAttempt(now: true) }
        guard !diagnosing else { return }
        let inPhase = Date().timeIntervalSince(phaseSince)
        switch phase {
        case .opened:
            // open() hasn't returned. Since iOS 27 the alert doesn't resign FastSign, so the prompt phase starts as
            // soon as open() succeeds; this only fires when iOS never answers the open call.
            if inPhase > 20 {
                fail("Install didn't start", "iOS didn't show Apple's install prompt.",
                     "Check your connection, VPN or DNS filter, then Try Again", detail: "open() never returned")
            }
        case .prompt:
            // iOS working on FastSign with no request yet is Install, not Cancel (it may wait for FastSign to leave).
            if selfUpdate != nil, selfUpdatePromptTick(inPhase: inPhase) { break }
            // Before iOS 27 the alert makes FastSign inactive; back with no request and no trip to the Home Screen
            // is most likely Cancel. The sheet stays open so Show Apple's Prompt Again is still there for a Cancel
            // tapped by mistake; it closes when they close it, or below after five minutes. Only noted for the log.
            if promptResigned, !enteredBackgroundFromPrompt, !cancelNoted, let back = activeAgainAt,
               Date().timeIntervalSince(back) > 15, !requested {
                cancelNoted = true
                note("Back from Apple's prompt with no request: probably Cancel")
            }
            if inPhase > 300 {
                failNotFetched(title: "Install didn't start", reason: "Apple's prompt wasn't answered.", action: "Try Again and tap Install")
            }
        case .transfer:
            // The end of the app waits for its check, which isn't iOS standing still.
            if let flash, case .running = flash.checked { lastByte = Date() }
            if selfUpdate != nil { selfUpdateTransferTick() }
            if selfUpdate == nil, !fetching {
                let facts = InstallDiagnosis.Facts(moment: .refused, freeBytes: LiveEngine.freeSpace(), appBytes: signedBytes)
                if inPhase > 60, let free = facts.freeBytes, Double(free) < facts.spaceNeeded {
                    let (title, reason, action) = InstallDiagnosis.copy(.storage, facts)
                    fail(title, reason, action, detail: "iOS never started, \(SpacePlan.format(free)) free")
                    break
                }
                switch QueueWatch.judge(elapsed: inPhase) {
                case .starting: break
                case .queued where !queued:
                    queued = true
                    note("iOS only asked for the size: waiting for its turn")
                    emit(.waitingForIOS)
                case .queued: break
                case .gaveUp:
                    fail("Install didn't start", "iOS was still busy with other apps.", "Wait for their updates to finish, then Try Again",
                         detail: "Asked for the size, never fetched the app")
                }
                break
            }
            // A self-update may have gone to the Home Screen for iOS to carry on: give it longer.
            if Date().timeIntervalSince(lastByte) > (selfUpdate != nil ? 120 : 60) {
                let facts = InstallDiagnosis.Facts(moment: .refused, freeBytes: LiveEngine.freeSpace(), appBytes: signedBytes)
                if let free = facts.freeBytes, Double(free) < facts.spaceNeeded {
                    let (title, reason, action) = InstallDiagnosis.copy(.storage, facts)
                    fail(title, reason, action, detail: "Stalled at \(Int(transferFraction * 200))%, \(SpacePlan.format(free)) free")
                } else {
                    fail("Install stalled", "iOS stopped fetching the app.", "Keep FastSign open and Try Again",
                         detail: "Sent \(Int(transferFraction * 200))%")
                }
            }
        case .installing:
            if selfUpdate != nil { selfUpdateInstallingTick(elapsed: inPhase) } else { checkInstalled(elapsed: inPhase) }
        default: break
        }
    }

    // MARK: - Self-update

    /// The record the next launch reads. Saved at each stage with the log so far (Copy Log after the relaunch).
    private func savePending(_ stage: SelfUpdate.Pending.Stage?) {
        guard let target = selfUpdate else { return }
        if pending == nil, let to = updateVersion {
            pending = SelfUpdate.Pending(bundleID: target.bundleID, from: target.running, to: to, startedAt: Date())
        }
        guard var record = pending else { return }
        if let stage { record.stage = stage }
        record.log = log
        pending = record
        do { try SelfUpdateLive.store.save(record) } catch { note("Couldn't save the update record: \(error)") }
    }

    /// iOS's own progress for FastSign (private API, best effort), logged to explain how the hand-off went.
    private func noteInstalldProgress() {
        guard let progress = Workspace.installProgress(bundleID) else { return }
        if installdSeenAt == nil { installdSeenAt = Date() }
        if attempt.progressFirst == nil { attempt.progressFirst = progress }
        attempt.progressLast = progress
        attempt.progressGoneAt = nil
        let last = installdProgress ?? 0
        if installdProgress == nil || abs(progress - last) >= 0.1 || (progress >= 1 && last < 1) {
            note("iOS install progress \(Int((progress * 100).rounded()))%")
            installdProgress = progress
        }
    }

    /// Bytes still missing and none for a while: iOS may be holding the download until FastSign leaves. Go to the
    /// Home Screen (never exit: the server has to keep serving) and keep watching; `.finished` hands off as usual.
    private func selfUpdateTransferTick() {
        noteInstalldProgress()
        guard !suspendedForStall, requested, handOff.action != .stay,
              Date().timeIntervalSince(lastByte) > handOff.stallBeforeSuspend,
              UIApplication.shared.applicationState == .active else { return }
        suspendedForStall = true
        note("No bytes for \(Int(handOff.stallBeforeSuspend)) s at \(Int(transferFraction * 200))%: going to the Home Screen and still serving")
        savePending(nil)
        SelfUpdateLive.suspendToHomeScreen()
    }

    /// Apple's prompt is up or answered and iOS hasn't asked for the file. If iOS shows progress for FastSign, Install
    /// was tapped: hold off the Cancel rule and, after a while, go to the Home Screen (still serving) in case iOS waits
    /// for FastSign to leave before it fetches. True = handled, skip the normal prompt rules.
    private func selfUpdatePromptTick(inPhase: TimeInterval) -> Bool {
        noteInstalldProgress()
        guard !requested, let seen = installdSeenAt, inPhase < 300 else { return false }
        if !suspendedForStall, handOff.action != .stay, Date().timeIntervalSince(seen) > handOff.stallBeforeSuspend,
           UIApplication.shared.applicationState == .active {
            suspendedForStall = true
            note("iOS shows progress for FastSign but hasn't asked for the file: going to the Home Screen and still serving")
            savePending(nil)
            SelfUpdateLive.suspendToHomeScreen()
        }
        return true
    }

    private func selfUpdateInstallingTick(elapsed: TimeInterval) {
        noteInstalldProgress()
        if elapsed > 600 {
            fail("FastSign didn't update", "iOS has the update but didn't finish it.",
                 "Close FastSign from the app switcher, or Try Again", detail: "\(Int(elapsed)) s after the last byte, hand-off \(handOff.action.rawValue)")
        }
    }

    /// FastSign gets out of the way so iOS applies the update (it holds an update to a running app on iOS 26+).
    /// What happens is SelfUpdate.HandOff's to decide; change it there, or with the DEBUG launch arguments.
    private func scheduleHandOff(_ why: String) {
        guard selfUpdate != nil, !handedOff, phase != .finished else { return }
        handedOff = true
        let plan = handOff
        note("Hand-off: \(plan.action.rawValue) in \(plan.settle) s (\(why))")
        savePending(.handedOff)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(plan.settle))
            guard let self, self.phase != .finished else { return }
            switch plan.action {
            case .stay:
                self.note("Hand-off: staying open; close FastSign to finish")
                self.savePending(nil)
            case .suspend:
                self.goHome()
            case .exit:
                self.exitForUpdate()
            case .suspendThenExit:
                self.goHome()
                try? await Task.sleep(for: .seconds(plan.exitDelay))
                self.exitForUpdate()
            }
        }
    }

    private func goHome() {
        note("Going to the Home Screen")
        savePending(nil)
        SelfUpdateLive.suspendToHomeScreen()
    }

    private func exitForUpdate() {
        guard phase != .finished else { return }
        note("Closing FastSign so iOS can finish the update")
        savePending(nil)
        UserDefaults.standard.synchronize()
        // Not exit(): it tears down OpenSSL and C++ statics under threads that may still be hashing or checking an app.
        _exit(0)
    }

    /// A confirmed install proves this iPhone is in the profile. Never called on the assumed path.
    private func learnDevice() {
        guard let profile = signedProfile else { return }
        DeviceContext.recordInstall(with: profile)
        // Remember this build's check scheme, so "is it installed, and whose" works where the proxy doesn't.
        if let scheme = checkScheme {
            InstallLedger.record(bundleID: bundleID, scheme: scheme, teamID: profile.teamID, appID: profile.applicationIdentifier,
                                 version: attempt.new.version, build: attempt.new.build,
                                 certificateID: certificate?.leafID, profileID: profile.uuid)
        }
    }

    private func checkInstalled(elapsed: TimeInterval) {
        let schemeAnswers = checkScheme.map { UIApplication.shared.canOpenURL(URL(string: "\($0)://")!) } ?? false
        let progress = Workspace.installProgress(bundleID)
        noteInstalldProgress()
        if progress == nil, attempt.progressLast != nil, attempt.progressGoneAt == nil {
            attempt.progressGoneAt = Date()
            note("iOS install progress gone")
        }
        let nowHeld = hold.isHeld(elapsed: elapsed, progress: progress)
        if let progress {
            let fraction = 0.5 + 0.5 * min(max(progress, 0), 1)
            if fraction > (installFraction ?? 0) + 0.005 { installFraction = fraction; if !nowHeld { emit(.installing(fraction: fraction)) } }
        }
        if nowHeld != held {
            held = nowHeld
            if held {
                if attempt.askedToCloseAt == nil { attempt.askedToCloseAt = Date() }
                note("No movement for \(Int(hold.quiet)) s: asked to close the old copy")
                emit(.waitingForClose(fraction: installFraction ?? 0.5))
            } else {
                note("iOS is moving again")
                emit(.installing(fraction: installFraction ?? 0.5))
            }
            saveAttempt(now: true)
        }
        var proxyNew = false
        if watch.proxyReliable, let now = Workspace.installed(bundleID), !now.isPlaceholder {
            let changed = before == nil || before?.isPlaceholder == true || now.version != before?.version
            proxyNew = changed && now.version == buildVersion
        }
        let back = resignedDuringInstall ? activeAgainAt.map { Date().timeIntervalSince($0) } : nil
        switch watch.step(.init(elapsed: elapsed, schemeAnswers: schemeAnswers, proxyShowsNewBuild: proxyNew,
                                progress: progress, sinceActiveAgain: back)) {
        case .waiting:
            break
        case .installed(let why):
            note("Installed (\(why))")
            learnDevice()
            done()
        case .assumed:
            note("Can't confirm the install on this iOS; assuming it worked")
            done()
        case .refused(let why):
            note("Looks refused: \(why)")
            diagnoseAndFail(.refused)
        case .timedOut:
            note("No sign of the app after \(Int(elapsed)) s")
            diagnoseAndFail(.tooLong)
        }
    }

    /// Works out the most likely reason, asking Apple about the certificate again first (revocations land
    /// between pre-flight and install), then end on one plain sentence and what to do.
    private func diagnoseAndFail(_ moment: InstallDiagnosis.Moment) {
        guard !diagnosing, phase != .finished else { return }
        diagnosing = true
        Task { @MainActor in
            var revoked = certificate?.revoked
            if let paths = certPaths, let leaf = try? Data(contentsOf: paths.leaf) {
                let result = await RevocationCheck.check(leaf: leaf, issuer: try? Data(contentsOf: paths.issuer), timeout: 5)
                if let answer = result.revoked { attempt.new.revoked = answer; revoked = answer; note("Revocation re-checked: \(answer ? "revoked" : "valid")") }
            }
            if phase == .finished { return }
            let stillInstalling = Workspace.installProgress(bundleID) != nil
            // Late landing while we asked Apple: still a success.
            if let scheme = checkScheme, UIApplication.shared.canOpenURL(URL(string: "\(scheme)://")!) {
                note("Installed (check scheme answered late)")
                learnDevice()
                return done()
            }
            let facts = InstallDiagnosis.Facts(
                moment: moment,
                revoked: revoked,
                expired: (certificate?.expires ?? .distantFuture) < Date() || (signedProfile?.expiration ?? .distantFuture) < Date(),
                deviceIncluded: signedProfile?.includesThisDevice(),
                signingTeam: signedProfile?.teamID ?? certificate?.teamID ?? "",
                installedTeam: installedTeam,
                replacing: replacing,
                copyMayBeHidden: !replacing && !Workspace.proxyReliable,
                kind: certificate?.kind ?? .unknown,
                developerModeOn: ProvisioningProfile.own?.needsDeveloperMode ?? false,
                freeBytes: LiveEngine.freeSpace(),
                appBytes: signedBytes,
                riskyEntitlements: riskyEntitlements,
                iOS: UIDevice.current.systemVersion,
                usesCertificateID: usesCertificateID,
                replacingCertificateApp: replacingCertificateApp,
                installedAppID: attempt.old.appID,
                signingAppID: attempt.new.appID,
                held: attempt.askedToCloseAt != nil,
                stillInstalling: stillInstalling,
                appName: attempt.name)
            let verdict = InstallDiagnosis.verdict(facts)
            diagnosing = false
            fail(verdict.title, verdict.reason, verdict.action, detail: InstallDiagnosis.logLines(verdict).joined(separator: "\n"))
        }
    }

    /// iOS never asked for the app: InstallDiagnosis's reason when it has one, else the given copy.
    private func failNotFetched(title: String, reason: String, action: String) {
        let verdict = InstallDiagnosis.verdict(.init(moment: .notFetched, iOS: UIDevice.current.systemVersion))
        if verdict.cause == .unexplained {
            fail(title, reason, action)
        } else {
            fail(verdict.title, verdict.reason, verdict.action, detail: InstallDiagnosis.logLines(verdict).joined(separator: "\n"))
        }
    }

    /// The download's size is known from its first bytes; stop early if the whole job can't fit, rather
    /// than after minutes of downloading.
    private func checkDownloadSpace(total: Int64) {
        guard !downloadSpaceChecked, phase == .preparing else { return }
        downloadSpaceChecked = true
        guard let plan = SpacePlan.estimate(ipaBytes: total, unpackedBytes: nil, keepsIPA: false),
              let free = LiveEngine.freeSpace() else { return }
        let need = plan.needFree(onDisk: 0)
        note("Space before download: need about \(SpacePlan.format(need)), \(SpacePlan.format(free)) free")
        if free < need {
            downloader?.cancel()
            task?.cancel()
            fail("Not enough space", plan.shortfallMessage(free: free), "Free up space")
        }
    }

    private func done() {
        let seconds = Date().timeIntervalSince(started)
        note(String(format: "Done in %.1f s", seconds))
        finish(.done(seconds: seconds, notes: notes))
    }

    // MARK: - Helpers

    nonisolated private static func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// An IPA is a zip: at least 1 KB, starting with a local file header (PK\u{3}\u{4}).
    nonisolated static func looksLikeIPA(_ url: URL) -> Bool {
        guard size(url) >= 1024, let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data([0x50, 0x4B, 0x03, 0x04])
    }

    private static func selfCheck(_ url: URL) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "HEAD"
        request.setValue("1", forHTTPHeaderField: LocalServer.selfCheckHeader)
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
}

extension InstallRun {
    /// Streams the file through SHA-256 in 1 MB reads (IPAs can be several GB). nil if it can't be read.
    nonisolated static func sha256Hex(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data?
            do { chunk = try autoreleasepool { try handle.read(upToCount: 1 << 20) } } catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().hexString
    }
}

/// Lets a callback fire at most every `interval` seconds (thread-safe).
final class Throttle: @unchecked Sendable {
    private let interval: TimeInterval
    private var last = Date.distantPast
    private let lock = NSLock()
    init(interval: TimeInterval) { self.interval = interval }
    func ready() -> Bool {
        lock.withLock {
            let now = Date()
            guard now.timeIntervalSince(last) >= interval else { return false }
            last = now
            return true
        }
    }
}

/// Collects log lines from a background task.
final class LineBuffer: @unchecked Sendable {
    private var lines: [String] = []
    private let lock = NSLock()
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    func drain() -> [String] { lock.withLock { defer { lines = [] }; return lines } }
}
