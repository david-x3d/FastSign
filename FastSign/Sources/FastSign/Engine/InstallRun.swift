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
    /// What to install, and with what.
    struct Job {
        let source: AppSource
        let title: String
        let options: SignOptions
        let cert: Certificate
        let paths: CertificateStore.Paths
        let password: String
        /// FastSign itself, when a newer one is being signed over it.
        var selfUpdate: SelfUpdate.Target?
    }

    enum Phase { case preparing, opened, prompt, transfer, installing, finished }

    private let cont: AsyncStream<InstallStage>.Continuation
    var task: Task<Void, Never>?
    private var phase: Phase = .preparing
    private var job: Job?
    private let started: Date
    private let recorder: AttemptRecorder
    /// When signing had everything it needs: the download, or the tap for an imported app.
    private var ready = Date()

    private var server: LocalServer?
    private var burrow: BurrowApp?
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
    private var downloadSpaceChecked = false

    // Self-update
    private var selfUpdate: SelfUpdate.Target? { job?.selfUpdate }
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

    init(cont: AsyncStream<InstallStage>.Continuation) {
        self.cont = cont
        started = Date()
        recorder = AttemptRecorder(started: started)
    }

    // MARK: - Plumbing

    private(set) var attempt: InstallAttempt {
        get { recorder.attempt }
        set { recorder.attempt = newValue }
    }

    func describe(title: String, source: AppSource, options: SignOptions, cert: Certificate?, selfUpdate: Bool) {
        recorder.describe(title: title, source: source, options: options, cert: cert, selfUpdate: selfUpdate)
    }

    private func note(_ line: String) { recorder.note(line) }

    private func emit(_ stage: InstallStage) {
        guard phase != .finished else { return }
        cont.yield(stage)
        reach(stage)
    }

    private func reach(_ stage: InstallStage) { recorder.reach(stage, sent: phase == .installing) }

    /// After every wait: throws when the run has ended meanwhile, by Cancel or a failure that has already been said.
    private func stillRunning() throws {
        if Task.isCancelled || phase == .finished { throw CancellationError() }
    }

    func finish(_ stage: InstallStage) {
        guard phase != .finished else { return }
        cont.yield(stage)
        recorder.end(stage)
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

    private func fail(_ title: String, _ reason: String, _ action: String? = "Try Again", detail: String = "",
                      cancellation: Bool = false) {
        if !detail.isEmpty { note(detail) }
        note("Failed: \(title). \(reason)")
        finish(.failed(InstallFailure(title: title, reason: reason, action: action, log: recorder.log,
                                      isCancellation: cancellation)))
    }

    private func fail(_ failure: InstallFailure) {
        fail(failure.title, failure.reason, failure.action, detail: failure.log)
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
        burrow = nil
        if let downloaded { BurrowDesk.shared.close(downloaded) }
        keepAlive.stop()
        if let work { DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: work) } }
        work = nil
    }

    // MARK: - From the tap to Apple's prompt

    /// Returns once Apple's prompt is open; the run goes on until iOS has the app or something stops it.
    func perform(_ job: Job) async {
        self.job = job
        appTitle = job.title
        begin(job)
        do {
            let profile = try loadProfile(job)
            let work = try makeWorkFolder()
            let ipa = try await fetch(job, into: work)
            try checkCertificateID(job, profile)
            // Never for FastSign itself: it would answer its own check scheme and hold one of the 20 for good.
            checkScheme = job.selfUpdate != nil ? nil : Self.freeCheckScheme()
            attempt.checkScheme = checkScheme

            var input = Self.signInput(ipa: ipa.url, deleteAfterUnzip: ipa.isOurs, work: work, cert: job.cert, paths: job.paths,
                                       password: job.password, profile: profile, options: job.options, checkScheme: checkScheme)
            input.selfUpdate = job.selfUpdate
            let app = try await sign(input)
            if app.groupLedger != input.groupLedger, job.selfUpdate == nil { groupLedger = app.groupLedger }
            try checkIdentity(app)
            prepareWatch(app, title: job.title, profile: profile)
            try await waitUntilActive(title: job.title)

            emit(.openingPrompt)
            let server = try await serve(app.signed)
            keepAlive.start()
            watchAppState()
            let link = try await installLink(app, server: server)
            try await signAgainIfNeeded(input, server: server)
            try stillRunning()
            await openPrompt(link)
        } catch let failure as InstallFailure {
            fail(failure)
        } catch is CancellationError {
            // Ended already, and said so.
        } catch {
            fail(.unexpected(error))
        }
    }

    private func begin(_ job: Job) {
        emit(.queued)
        // Keep FastSign alive from the tap so a download and sign survive leaving the app without a Live Activity.
        keepAlive.start()
        askForNotifications()
        note("FastSign engine \(SelfUpdateLive.runningVersion), iOS \(UIDevice.current.systemVersion)")
        note("Certificate: \(job.cert.kind.rawValue), team \(job.cert.teamID), \(job.cert.applicationIdentifier)")
        if let target = job.selfUpdate {
            handOff = SelfUpdateLive.handOff()
            recorder.hide(target.teamID, target.applicationIdentifier)
            note("Self-update over FastSign \(target.running) (\(target.bundleID), team \(target.teamID ?? "?")); hand-off \(handOff.action.rawValue), settle \(handOff.settle) s, exit after \(handOff.exitDelay) s")
        }
    }

    /// Notification permission ("ready to install" while away) once the Get is visibly underway, not on the tap
    /// itself, so the system prompt never lands mid-animation. Asked once per install of FastSign.
    private func askForNotifications() {
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            #if DEBUG
            // Unattended lens runs never raise a system prompt unless asked (-FSLensNotify YES).
            let defaults = UserDefaults.standard
            guard defaults.string(forKey: "FSLens") == nil || defaults.bool(forKey: "FSLensNotify") else { return }
            #endif
            Notify.askOnce()
        }
    }

    private func loadProfile(_ job: Job) throws -> ProvisioningProfile {
        guard let data = try? Data(contentsOf: job.paths.profile),
              let profile = try? ProvisioningProfile(data: data),
              FileManager.default.fileExists(atPath: job.paths.p12.path) else {
            throw InstallFailure("Certificate missing", "The certificate's files can't be read.", "Add the certificate again")
        }
        signedProfile = profile
        // An explicit profile names another app of the certificate's owner.
        if let id = profile.explicitBundleID, id != job.options.bundleID { recorder.hide(id) }
        return profile
    }

    private func makeWorkFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("install-\(UUID().uuidString)", isDirectory: true)
        work = folder
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            throw InstallFailure("Not enough space", "FastSign couldn't create its work folder.", "Free up space")
        }
        return folder
    }

    /// The IPA to sign. `isOurs`: a download, which may be deleted once it's unpacked.
    private func fetch(_ job: Job, into work: URL) async throws -> (url: URL, isOurs: Bool) {
        switch job.source {
        case .local(let url):
            ready = started
            onSigning?(.began)
            return (url, false)
        case .remote(let url):
            let ipa = try await download(url, title: job.title, into: work)
            // The signer can hash the app while its download is still being checked.
            if BurrowSigner.enabled { Task.detached(priority: .userInitiated) { _ = try? BurrowDesk.shared.open(ipa) } }
            try await checkDownload(ipa, from: url, expected: job.options.expectedSHA256?.lowercased() ?? "")
            return (ipa, true)
        }
    }

    private func download(_ url: URL, title: String, into work: URL) async throws -> URL {
        emit(.downloading(received: 0, total: nil))
        let throttle = Throttle(interval: 0.15)
        let download = Downloader(destination: work.appendingPathComponent("download.ipa"), title: title) { [weak self, cont] received, total in
            guard throttle.ready() else { return }
            if let total, total > 0 { Task { @MainActor in self?.checkDownloadSpace(total: total) } }
            cont.yield(.downloading(received: received, total: total))
        }
        downloader = download
        let ipa: URL
        do { ipa = try await download.run(url) } catch {
            try stillRunning()
            throw Self.downloadFailure(error, from: url)
        }
        downloader = nil
        downloaded = ipa
        ready = Date()
        onSigning?(.began)
        note("Downloaded \(ByteCountFormatter.string(fromByteCount: IPAFile.size(ipa), countStyle: .file))")
        if UIApplication.shared.applicationState == .background { note("Downloaded in the background") }
        return ipa
    }

    private static func downloadFailure(_ error: any Error, from url: URL) -> InstallFailure {
        switch error {
        case Downloader.DownloadError.http(let code):
            let copy = DownloadCopy.http(code)
            return InstallFailure("Download failed", copy.reason, copy.action, detail: "HTTP \(code) from \(url.host ?? "")")
        case let error as URLError where error.code == .notConnectedToInternet:
            return InstallFailure("Download failed", "You're offline.", "Try Again when you're connected")
        default:
            let ns = error as NSError
            return InstallFailure("Download failed", "The download stopped before it finished.",
                                  detail: "\(error.localizedDescription) (\(ns.domain) \(ns.code))")
        }
    }

    /// `expected`: the catalogue's hash, when it gave one. A file that isn't the one it lists is never signed.
    private func checkDownload(_ ipa: URL, from url: URL, expected: String) async throws {
        if !expected.isEmpty {
            let actual = await Task.detached(priority: .userInitiated) { IPAFile.sha256(ipa) }.value
            try stillRunning()
            guard let actual else {
                throw InstallFailure("Download failed", "FastSign couldn't read the downloaded app.", detail: "sha256: file unreadable")
            }
            guard actual == expected else {
                throw InstallFailure("Download didn't check out", "The file isn't the one the catalogue lists, so it wasn't signed.",
                                     detail: "sha256 expected \(expected), got \(actual)")
            }
            note("sha256 verified")
        }
        // Source apps come with no hash: at least make sure the link gave an app, not a web page.
        guard IPAFile.looksRight(ipa) else {
            throw InstallFailure("That link didn't give an app", "The download isn't an app file, so it wasn't signed.",
                                 "Try another build", detail: "not a zip: \(IPAFile.size(ipa)) bytes from \(url.host ?? "")")
        }
    }

    /// Signing as the certificate's own app ID is agreed before the download, which may have taken minutes.
    private func checkCertificateID(_ job: Job, _ profile: ProvisioningProfile) throws {
        try stillRunning()
        guard job.options.certificateApp != nil else { return }
        guard let id = job.options.bundleID, id == profile.explicitBundleID,
              id.lowercased() != Bundle.main.bundleIdentifier?.lowercased() else {
            throw InstallFailure("Certificate ID unavailable", "Check the selected signing profile.", nil)
        }
        let existing = Workspace.copy(id)
        let someoneElses = existing.teamID != nil && existing.teamID != job.cert.teamID
        if existing.installed == true, !job.options.replacingCertificateApp || someoneElses {
            throw InstallFailure("Certificate ID already in use", "Turn off Use certificate ID to install alongside the other app.", nil)
        }
    }

    /// An update has to be signed as this FastSign, and nothing else may be.
    private func checkIdentity(_ app: SignPipeline.Output) throws {
        note("Signed \(app.name) \(app.version) (\(app.build)) as \(app.bundleID), \(ByteCountFormatter.string(fromByteCount: app.sizeBytes, countStyle: .file))")
        if let target = selfUpdate {
            guard app.bundleID == target.bundleID else {
                throw InstallFailure("Signing failed", "The update wasn't signed as this FastSign.",
                                     detail: "signed \(app.bundleID), running \(target.bundleID)")
            }
            updateVersion = SelfUpdate.Version(short: app.version, build: app.build)
        } else if app.bundleID.caseInsensitiveCompare(Bundle.main.bundleIdentifier ?? "") == .orderedSame {
            throw InstallFailure("Can't install this", "It would replace FastSign itself: this certificate only covers FastSign's app ID.",
                                 detail: "signed bundle ID \(app.bundleID) equals FastSign's")
        }
    }

    /// Everything the watchdog and a failure's diagnosis need to know about the signed app and the copy it replaces.
    private func prepareWatch(_ app: SignPipeline.Output, title: String, profile: ProvisioningProfile) {
        bundleID = app.bundleID
        buildVersion = app.build
        notes = app.notes
        signedBytes = app.sizeBytes
        riskyEntitlements = app.riskyEntitlements
        if !app.riskyEntitlements.isEmpty { note("Kept because the profile grants them: " + app.riskyEntitlements.joined(separator: ", ")) }
        // Apple's prompt with an empty title fails; the signed app's names back up the catalogue's.
        appTitle = InstallTitle.pick([title, app.name], bundleID: app.bundleID)
        before = Workspace.installed(app.bundleID)
        let copy = Workspace.copy(app.bundleID)
        replacing = copy.installed == true || (before != nil && before?.isPlaceholder == false)
        installedTeam = copy.teamID ?? before?.teamID
        recorder.hide(installedTeam)
        note("Before: \(replacing ? "a copy is installed" : "no copy seen")\(installedTeam.map { ", team \($0)" } ?? ""); proxy \(Workspace.proxyReliable ? "works" : "unreliable on this iOS")")
        watch = InstallWatch(hasScheme: checkScheme != nil, proxyReliable: Workspace.proxyReliable && Workspace.available,
                             limit: InstallWatch.limit(bytes: app.sizeBytes),
                             workingLimit: InstallWatch.workingLimit(bytes: app.sizeBytes))
        if selfUpdate == nil,
           HoldWatch.possible(replacing: replacing, installedTeam: installedTeam, signingTeam: profile.teamID,
                              iOS: UIDevice.current.systemVersion) {
            hold = HoldWatch(possible: true, bytes: app.sizeBytes)
            watch.limit = InstallWatch.updateLimit(bytes: app.sizeBytes)
        }
        recordCopies(app, profile: profile, copy: copy)
        onSigned?(InstallReceipt(bundleID: bundleID, checkScheme: checkScheme, notes: notes, inside: app.inside))
    }

    /// Apple's prompt only opens with FastSign in the foreground, so if the user is away, stop keeping FastSign awake,
    /// ask them back with a notification, and wait (suspended) until they open it.
    private func waitUntilActive(title: String) async throws {
        if UIApplication.shared.applicationState != .active {
            keepAlive.stop()
            if UIApplication.shared.applicationState == .background {
                note("Signed in the background; waiting for FastSign to open")
                Notify.post("\(title) is ready to install", "Open FastSign to finish.")
            }
            while UIApplication.shared.applicationState != .active {
                try? await Task.sleep(for: .seconds(0.3))
                try stillRunning()
            }
            note("Back in FastSign")
            // Let the scene settle before Apple's prompt.
            try? await Task.sleep(for: .seconds(0.6))
            try stillRunning()
        }
        Notify.clear()
    }

    /// Serves the signed app on loopback and checks that it answers.
    private func serve(_ signed: SignPipeline.Signed) async throws -> LocalServer {
        let server: LocalServer
        do {
            server = LocalServer(body: try await body(of: signed), name: "app.ipa") { [weak self] event in
                Task { @MainActor in self?.serverEvent(event) }
            }
            try await server.start()
        } catch {
            throw InstallFailure("Install didn't start", "FastSign couldn't start its local server.", detail: "\(error)")
        }
        guard phase != .finished else {
            server.stop()
            throw CancellationError()
        }
        self.server = server
        guard await Self.selfCheck(server.url) else {
            throw InstallFailure("Install didn't start", "FastSign's local server didn't answer.")
        }
        note("Serving on 127.0.0.1:\(server.port)")
        return server
    }

    private func body(of signed: SignPipeline.Signed) async throws -> any ServedBody {
        switch signed {
        case .zip(let ipa):
            return try FileBody(ipa)
        case .folder(let folder):
            // Virtual zip (off by default): CRC pass and layout over the signed folder, no zip on disk.
            let body = try await Task.detached(priority: .userInitiated) { try VirtualZipBody(folder: folder) }.value
            note("Virtual zip: \(body.size) bytes")
            return body
        case .burrow(let app):
            burrow = app
            return app
        }
    }

    private func installLink(_ app: SignPipeline.Output, server: LocalServer) async throws -> URL {
        let (ipa, title) = (server.url, appTitle)
        let link: URL, host: String, base: URL
        switch await ManifestEndpoint.reachableItmsURL(ipa: ipa, bundleID: app.bundleID, version: app.version, title: title,
                                                       nonce: Self.newNonce()) {
        case .reachable(let url, let name, let origin), .unchecked(let url, let name, let origin):
            (link, host, base) = (url, name, origin)
        case .rejected(let status):
            note("Manifest rejected by every host (HTTP \(status))")
            throw InstallFailure("Install didn't start", "The manifest service refused this app's details, so iOS can't install it.",
                                 "Try Again; if it happens twice, change the app's name or version in Customise",
                                 detail: "HTTP \(status) from every manifest host")
        }
        note("Manifest host: \(host)")
        itmsURL = link
        freshItmsURL = { [bundleID = app.bundleID, version = app.version] in
            ManifestEndpoint.itmsURL(ipa: ipa, bundleID: bundleID, version: version, title: title, nonce: Self.newNonce(), base: base)
        }
        return link
    }

    /// Burrow's app is checked while the prompt is prepared. One that has failed by now is signed again the classic
    /// way, and nobody notices; a later failure stops the transfer before iOS has the whole app.
    private func signAgainIfNeeded(_ input: SignPipeline.Input, server: LocalServer) async throws {
        let why: String
        switch burrow?.checked {
        case .failed(let reason): why = reason; BurrowDesk.shared.distrust()
        case .damaged(let reason): why = reason       // which the classic path words
        case .running, .passed, nil: return
        }
        note("Signing again the classic way: \(why)")
        // Nothing may hold on to the IPA, or deleting it once it's unpacked frees no space.
        burrow = nil
        server.replace(NoBody())
        BurrowDesk.shared.close(input.ipa)
        var input = input
        input.burrow = false
        let app = try await sign(input)
        do { server.replace(try await body(of: app.signed)) } catch {
            throw InstallFailure("Install didn't start", "FastSign couldn't start its local server.", detail: "\(error)")
        }
        signedBytes = app.sizeBytes
    }

    private func openPrompt(_ link: URL) async {
        // From here FastSign may be closed by iOS at any moment, so the next launch must know what to check.
        if selfUpdate != nil { savePending(.prompt) }
        attempt.linkOpenedAt = Date()
        recorder.save(now: true)
        setPhase(.opened)
        guard await UIApplication.shared.open(link) else {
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
                try? await Task.sleep(for: .seconds(1))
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

    private func sign(_ input: SignPipeline.Input) async throws -> SignPipeline.Output {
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
                return .failure(.unexpected(error))
            }
        }.value
        lines.drain().forEach(note)
        try stillRunning()
        let output = try result.get()
        if case .burrow(let app) = output.signed {
            app.whenSigned(since: ready) { [weak self, files = app.files] seconds in
                Task { @MainActor in self?.signed(files, in: seconds) }
            }
        } else {
            signed(output.files, in: Date().timeIntervalSince(ready))
        }
        return output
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
        recorder.save(now: true)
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
        recorder.save(now: true)
        if selfUpdate != nil, phase == .transfer || phase == .installing { note("FastSign is in the background") }
        if phase == .prompt && promptResigned { enteredBackgroundFromPrompt = true; note("Left for the Home Screen from the prompt") }
    }

    private func becameActive() {
        activeAgainAt = Date()
        recorder.save(now: true)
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
            if attempt.firstRequestAt == nil { attempt.firstRequestAt = lastByte; recorder.save(now: true) }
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
            if let line = burrow?.checkNote { note(line) }
            attempt.sentPercent = 100
            attempt.lastByteAt = Date()
            recorder.save(now: true)
            if phase != .installing { setPhase(.installing) }
            // The groups this app was given stay its own on the next sign (update, reinstall).
            groupLedger?.save()
            if selfUpdate != nil {
                savePending(.sent)
                scheduleHandOff("iOS has every byte")
            }
        case .failed(let why):
            switch burrow?.checked {
            case .failed(let reason):
                // Try Again signs it the classic way.
                BurrowDesk.shared.distrust()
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
        recorder.keepFresh()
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
            if selfUpdate == nil || !selfUpdatePromptTick(inPhase: inPhase) { promptTick(inPhase: inPhase) }
        case .transfer:
            // The end of the app waits for its check, which isn't iOS standing still.
            if let burrow, case .running = burrow.checked { lastByte = Date() }
            if selfUpdate != nil { selfUpdateTransferTick() }
            if selfUpdate == nil, !fetching { queueTick(inPhase: inPhase) } else { stallTick() }
        case .installing:
            if selfUpdate != nil { selfUpdateInstallingTick(elapsed: inPhase) } else { checkInstalled(elapsed: inPhase) }
        case .preparing, .finished: break
        }
    }

    /// Before iOS 27 the alert makes FastSign inactive; back with no request and no trip to the Home Screen is most
    /// likely Cancel. The sheet stays open so Show Apple's Prompt Again is still there for a Cancel tapped by mistake;
    /// it closes when they close it, or here after five minutes. Only noted for the log.
    private func promptTick(inPhase: TimeInterval) {
        if promptResigned, !enteredBackgroundFromPrompt, !cancelNoted, let back = activeAgainAt,
           Date().timeIntervalSince(back) > 15, !requested {
            cancelNoted = true
            note("Back from Apple's prompt with no request: probably Cancel")
        }
        if inPhase > 300 {
            failNotFetched(title: "Install didn't start", reason: "Apple's prompt wasn't answered.", action: "Try Again and tap Install")
        }
    }

    /// iOS has asked for the app's size and not begun to fetch it.
    private func queueTick(inPhase: TimeInterval) {
        if inPhase > 60, failForSpace("iOS never started") { return }
        switch QueueWatch.judge(elapsed: inPhase) {
        case .starting: break
        case .queued:
            guard !queued else { return }
            queued = true
            note("iOS only asked for the size: waiting for its turn")
            emit(.waitingForIOS)
        case .gaveUp:
            fail("Install didn't start", "iOS was still busy with other apps.", "Wait for their updates to finish, then Try Again",
                 detail: "Asked for the size, never fetched the app")
        }
    }

    private func stallTick() {
        // A self-update may have gone to the Home Screen for iOS to carry on: give it longer.
        guard Date().timeIntervalSince(lastByte) > (selfUpdate != nil ? 120 : 60) else { return }
        let sent = "\(Int(transferFraction * 200))%"
        if failForSpace("Stalled at \(sent)") { return }
        fail("Install stalled", "iOS stopped fetching the app.", "Keep FastSign open and Try Again", detail: "Sent \(sent)")
    }

    /// iOS says nothing when it runs out of space, it just stops. Ends the run when that's why; false when there's room.
    private func failForSpace(_ what: String) -> Bool {
        let facts = InstallDiagnosis.Facts(moment: .refused, freeBytes: LiveEngine.freeSpace(), appBytes: signedBytes)
        guard let free = facts.freeBytes, Double(free) < facts.spaceNeeded else { return false }
        let (title, reason, action) = InstallDiagnosis.copy(.storage, facts)
        fail(title, reason, action, detail: "\(what), \(SpacePlan.format(free)) free")
        return true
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
        record.log = recorder.lines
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
                                 certificateID: job?.cert.leafID, profileID: profile.uuid)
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
            recorder.save(now: true)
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
            let certificate = job?.cert
            var revoked = certificate?.revoked
            if let paths = job?.paths, let leaf = try? Data(contentsOf: paths.leaf) {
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
                usesCertificateID: job?.options.certificateApp != nil,
                replacingCertificateApp: job?.options.replacingCertificateApp ?? false,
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

private extension InstallFailure {
    /// `detail` goes into the log, before the failure itself.
    init(_ title: String, _ reason: String, _ action: String? = "Try Again", detail: String = "") {
        self.init(title: title, reason: reason, action: action, log: detail)
    }

    static func unexpected(_ error: any Error) -> InstallFailure {
        InstallFailure("Signing failed", "Something unexpected went wrong.", detail: "\(error)")
    }
}
