import CryptoKit
import Foundation
import UIKit

/// One Get, from the tap to .done / .failed.
///
/// Watchdog, after iOS has been asked to open the itms-services link:
///   opened      -> no resign-active and no request in 20 s: the prompt never appeared (DNS, VPN, endpoint down)
///   prompt      -> back to active with no request within 5 s: the user tapped Cancel; 180 s with no answer: timed out
///   transfer    -> no bytes for 60 s: stalled
///   installing  -> InstallWatch decides: the check scheme answering is done; progress that vanished or a
///                  return from iOS's alert with nothing landing is a refusal, explained by InstallDiagnosis;
///                  60 s + 60 s per GB after the last byte: didn't finish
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
    private let started = Date()
    private let logLock = NSLock()

    private var server: LocalServer?
    private var downloader: Downloader?
    /// Keeps download and signing going in the background: continued processing on iOS 26+, else a grace period.
    var background: BackgroundWork?
    private var appTitle = ""
    private let keepAlive = KeepAlive()
    private var work: URL?
    private var observers: [NSObjectProtocol] = []
    private var ticker: Task<Void, Never>?

    // Watchdog state
    private var phaseSince = Date()
    private var requested = false
    private var lastByte = Date()
    private var resignedDuringInstall = false
    private var activeAgainAt: Date?
    private var transferFraction = 0.0
    private var installFraction: Double?
    private var watch = InstallWatch(hasScheme: false, proxyReliable: false, limit: 60)
    private var diagnosing = false
    private var enteredBackgroundFromPrompt = false
    private var itmsURL: URL?
    private var promptResigned = false   // the alert made us inactive (pre-27 behaviour)

    // Completion
    private var bundleID = ""
    private var buildVersion = ""
    private var checkScheme: String?
    private var signedProfile: ProvisioningProfile?
    private var before: Workspace.Installed?
    /// The copy on the iPhone before this install, from the ledger and the proxy.
    private var replacing = false
    private var installedTeam: String?
    private var notes: [String] = []      // SignPipeline.Output.notes, said on the done screen
    private var signedBytes: Int64 = 0
    private var riskyEntitlements: [String] = []
    private var certificate: Certificate?
    private var certPaths: CertificateStore.Paths?
    private var downloadSpaceChecked = false

    // Self-update
    private var selfUpdate: SelfUpdate.Target?
    private var handOff = SelfUpdate.HandOff()
    private var updateVersion: SelfUpdate.Version?
    private var pending: SelfUpdate.Pending?
    private var handedOff = false
    private var suspendedForStall = false
    private var installdProgress: Double?
    private var installdSeenAt: Date?

    /// Told what landed (bundle ID and check scheme) just before `.done` goes out.
    var onDone: ((InstallReceipt) -> Void)?

    init(cont: AsyncStream<InstallStage>.Continuation) { self.cont = cont }

    // MARK: Plumbing

    private func emit(_ s: InstallStage) {
        guard phase != .finished else { return }
        cont.yield(s)
        background?.update(s)
    }

    func finish(_ s: InstallStage) {
        guard phase != .finished else { return }
        cont.yield(s)
        phase = .finished
        cont.finish()
        // A self-update that failed or was cancelled leaves nothing for the next launch to report.
        if selfUpdate != nil, case .failed = s { SelfUpdateLive.store.clear() }
        // Apple's prompt can't open in the background, so a failure there is the user's only news.
        if case .failed(let f) = s, !f.isCancellation, UIApplication.shared.applicationState == .background {
            Notify.post(appTitle.isEmpty ? f.title : "\(appTitle) didn't install", f.reason)
        }
        teardown()
    }

    /// A line in the install log (BackgroundWork reports here).
    func log(_ s: String) { note(s) }

    /// iOS took the continued processing task back (the user tapped Stop in its Live Activity, or iOS needed the
    /// resources). In the background that stops the Get; in the foreground the Get just carries on.
    func backgroundExpired() {
        guard phase == .preparing else { return }
        if UIApplication.shared.applicationState == .active {
            note("Carrying on in FastSign")
            return
        }
        downloader?.cancel()
        task?.cancel()
        fail("Install stopped", "iOS stopped the signing while FastSign was in the background.",
             "Try Again and keep FastSign open until it's signed")
    }

    /// The short grace period ran out with no continued task (iOS 17-25, or iOS refused it): iOS is about to
    /// suspend FastSign. A download carries on by itself (background URLSession); unzipping and signing pause until
    /// FastSign is opened again, so say that rather than leave the user guessing.
    func gracePeriodEnded() {
        guard phase == .preparing, downloader == nil, UIApplication.shared.applicationState == .background else { return }
        note("Background time ran out; paused until FastSign is opened")
        Notify.post("\(appTitle.isEmpty ? "The install" : appTitle) is paused", "Open FastSign to finish signing it.")
        pausedInBackground = true
    }
    private var pausedInBackground = false

    private func note(_ s: String) {
        let t = String(format: "%6.1f", Date().timeIntervalSince(started))
        log.append("[\(t)] \(s)")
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
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        server?.stop()
        server = nil
        keepAlive.stop()
        background?.end(success: false)
        if let work { DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: work) } }
        work = nil
    }

    // MARK: Pipeline

    func perform(source: AppSource, title: String, options: SignOptions, cert: Certificate,
                 paths: CertificateStore.Paths, password: String, selfUpdate: SelfUpdate.Target? = nil) async {
        appTitle = title
        self.selfUpdate = selfUpdate
        certificate = cert
        certPaths = paths
        emit(.queued)
        // Before iOS 26 there's no continued processing task: keep FastSign alive from the tap, not just from
        // Apple's prompt, so a big download or sign survives leaving the app.
        if #unavailable(iOS 26) { keepAlive.start() }
        // Notification permission ("ready to install" while away) once the Get is visibly underway, not on the
        // tap itself, so the system prompt never lands mid-animation. Asked once per install of FastSign.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            // Unattended lens runs never raise a system prompt unless asked (-FSLensNotify YES).
            let d = UserDefaults.standard
            if d.string(forKey: "FSLens") == nil || d.bool(forKey: "FSLensNotify") { Notify.askOnce() }
        }
        note("FastSign engine \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"), iOS \(UIDevice.current.systemVersion)")
        note("Certificate: \(cert.kind.rawValue), team \(cert.teamID), \(cert.applicationIdentifier)")
        if let su = selfUpdate {
            handOff = SelfUpdateLive.handOff()
            note("Self-update over FastSign \(su.running) (\(su.bundleID), team \(su.teamID ?? "?")); hand-off \(handOff.action.rawValue), settle \(handOff.settle) s, exit after \(handOff.exitDelay) s")
        }

        guard let profileData = try? Data(contentsOf: paths.profile),
              let profile = try? ProvisioningProfile(data: profileData),
              FileManager.default.fileExists(atPath: paths.p12.path) else {
            fail("Certificate missing", "The certificate's files can't be read.", "Add the certificate again")
            return
        }
        signedProfile = profile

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
        case .remote(let url):
            emit(.downloading(received: 0, total: nil))
            let cont = self.cont
            let throttle = Throttle(interval: 0.15)
            let bg = background
            let d = Downloader(destination: work.appendingPathComponent("download.ipa"), title: title) { [weak self] got, total in
                guard throttle.ready() else { return }
                if let total, total > 0 { Task { @MainActor in self?.checkDownloadSpace(total: total) } }
                let s = InstallStage.downloading(received: got, total: total)
                cont.yield(s)
                bg?.update(s)
            }
            downloader = d
            do {
                ipa = try await d.run(url)
                deleteAfterUnzip = true
                note("Downloaded \(ByteCountFormatter.string(fromByteCount: Self.size(ipa), countStyle: .file))")
            } catch {
                if phase == .finished { return }
                switch error {
                case Downloader.DownloadError.http(let code):
                    let copy = DownloadCopy.http(code)
                    fail("Download failed", copy.reason, copy.action, detail: "HTTP \(code) from \(url.host ?? "")")
                case let e as URLError where e.code == .notConnectedToInternet:
                    fail("Download failed", "You're offline.", "Try Again when you're connected")
                default:
                    fail("Download failed", "The download stopped before it finished.", detail: error.localizedDescription)
                }
                return
            }
            downloader = nil
            if UIApplication.shared.applicationState == .background, background?.isContinued != true {
                // iOS woke FastSign for the finished download: use the short grace to sign, and ask the user back
                // in case it isn't enough.
                note("Downloaded in the background")
                background?.renewGrace()
                Notify.post("\(title) downloaded", "Open FastSign to finish.")
            }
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

        // 2. Completion scheme: one from our pool that no installed app answers yet.
        // Never for FastSign itself: it would answer its own check scheme and hold one of the 20 for good.
        checkScheme = selfUpdate != nil ? nil : (0..<20).map { String(format: "fsck%02d", $0) }.first { s in
            !UIApplication.shared.canOpenURL(URL(string: "\(s)://")!)
        }

        // 3. Unzip, plan, sign, verify, zip (off the main actor).
        var signInput = SignPipeline.Input(ipa: ipa, deleteIPAAfterUnzip: deleteAfterUnzip, work: work, certificate: cert,
                                       p12: paths.p12, password: password, profileURL: paths.profile, profile: profile,
                                       options: options, checkScheme: checkScheme)
        signInput.icon = options.iconID.map(CustomIcon.folder)
        signInput.groupLedger = AppGroupLedger.load()
        signInput.selfUpdate = selfUpdate
        let input = signInput
        let cont = self.cont
        let bg = background
        let lines = LineBuffer()
        let result: Result<SignPipeline.Output, InstallFailure> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try SignPipeline.run(input, report: { cont.yield($0); bg?.update($0) }, log: { lines.append($0) }))
            } catch let f as InstallFailure {
                return .failure(f)
            } catch {
                return .failure(InstallFailure(title: "Signing failed", reason: "Something unexpected went wrong.", action: "Try Again", log: "\(error)"))
            }
        }.value
        lines.drain().forEach(note)
        if phase == .finished { return }
        let out: SignPipeline.Output
        switch result {
        case .success(let o): out = o
        case .failure(let f):
            fail(f.title, f.reason, f.action, detail: f.log)
            return
        }
        // I2: the groups this app was given stay its own on the next sign (update, reinstall).
        if out.groupLedger != input.groupLedger, selfUpdate == nil { out.groupLedger.save() }
        note("Signed \(out.name) \(out.version) (\(out.build)) as \(out.bundleID), \(ByteCountFormatter.string(fromByteCount: out.sizeBytes, countStyle: .file))")
        if let su = selfUpdate {
            guard out.bundleID == su.bundleID else {
                fail("Signing failed", "The update wasn't signed as this FastSign.", detail: "signed \(out.bundleID), running \(su.bundleID)")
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
        // A16: Apple's prompt with an empty title fails; the signed app's names back up the catalogue's.
        appTitle = InstallTitle.pick([title, out.name], bundleID: out.bundleID)
        before = Workspace.installed(out.bundleID)
        let copy = Workspace.copy(out.bundleID)
        replacing = copy.installed == true || (before != nil && before?.isPlaceholder == false)
        installedTeam = copy.teamID ?? before?.teamID
        note("Before: \(replacing ? "a copy is installed" : "no copy seen")\(installedTeam.map { ", team \($0)" } ?? ""); proxy \(Workspace.proxyReliable ? "works" : "unreliable on this iOS")")
        watch = InstallWatch(hasScheme: checkScheme != nil, proxyReliable: Workspace.proxyReliable && Workspace.available,
                             limit: InstallWatch.limit(bytes: out.sizeBytes))

        // Signed. The background work ends here: Apple's prompt only opens with FastSign in the foreground, so if
        // the user is away, a notification asks them back and the Get waits (suspended) until they come.
        background?.end(success: true)
        if UIApplication.shared.applicationState != .active {
            if UIApplication.shared.applicationState == .background {
                note("Signed in the background; waiting for FastSign to open")
                Notify.post("\(title) is ready to install", "Open FastSign to finish.")
            }
            while UIApplication.shared.applicationState != .active {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if Task.isCancelled || phase == .finished { return }
            }
            note("Back in FastSign")
            if pausedInBackground { pausedInBackground = false }
            // Let the scene settle before Apple's prompt.
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled || phase == .finished { return }
        }
        Notify.clear()
        // H8: signed; from here until Apple's prompt is up the screen says so instead of sitting on "Checking".
        emit(.openingPrompt)

        // 4. Serve on loopback and check it answers.
        do {
            let body: ServedBody
            switch out.signed {
            case .zip(let ipa):
                body = try FileBody(ipa)
            case .folder(let folder):
                // B20 (flag, off by default): CRC pass and layout over the signed folder, no zip on disk.
                body = try await Task.detached(priority: .userInitiated) { try VirtualZipBody(folder: folder) }.value
                note("Virtual zip: \(body.size) bytes")
            }
            let s = LocalServer(body: body, name: "app.ipa") { [weak self] ev in
                Task { @MainActor in self?.serverEvent(ev) }
            }
            try await s.start()
            server = s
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
        let nonce = (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let (itms, host) = await ManifestEndpoint.reachableItmsURL(ipa: server.url, bundleID: out.bundleID,
                                                                    version: out.version, title: appTitle, nonce: nonce)
        note("Manifest host: \(host)")
        itmsURL = itms
        // E11: from here FastSign may be closed by iOS at any moment, so the next launch must know what to check.
        if selfUpdate != nil { savePending(.prompt) }
        setPhase(.opened)
        let opened = await UIApplication.shared.open(itms)
        if !opened {
            let v = InstallDiagnosis.verdict(.init(moment: .notFetched, iOS: UIDevice.current.systemVersion))
            if v.cause == .unexplained {
                fail("Install didn't start", "iOS didn't open the install link.", "Try Again; if it happens twice, restart this \(Device.name)")
            } else {
                fail(v.title, v.reason, v.action, detail: InstallDiagnosis.logLines(v).joined(separator: "\n"))
            }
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

    // MARK: Watchdog

    /// The user dismissed or missed Apple's alert: show it again. Only before iOS starts fetching.
    func reopenPrompt() {
        guard phase == .prompt || phase == .opened, !requested, let itmsURL else { return }
        note("Showing Apple's prompt again")
        activeAgainAt = nil
        promptResigned = false
        enteredBackgroundFromPrompt = false
        setPhase(.prompt)
        Task { _ = await UIApplication.shared.open(itmsURL) }
    }

    private func setPhase(_ p: Phase) {
        guard phase != .finished else { return }
        phase = p
        phaseSince = Date()
        switch p {
        case .prompt: emit(.waitingForApproval)
        case .transfer: emit(.installing(fraction: 0))
        case .installing: emit(.installing(fraction: 0.5))
        default: break
        }
    }

    private func watchAppState() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resigned() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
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
    /// (ForgeSign README). That's Install, not Cancel, so the cancel rule below must not fire.
    private func enteredBackground() {
        if selfUpdate != nil, phase == .transfer || phase == .installing { note("FastSign is in the background") }
        if phase == .prompt && promptResigned { enteredBackgroundFromPrompt = true; note("Left for the Home Screen from the prompt") }
    }

    private func becameActive() {
        activeAgainAt = Date()
        if phase == .prompt { note(requested ? "Back from the prompt (Install)" : "Back from the prompt") }
    }

    private func serverEvent(_ ev: LocalServer.Event) {
        guard phase != .finished else { return }
        switch ev {
        case .request(let range, let head):
            if !requested { note("iOS asked for the app (\(head ? "HEAD" : "GET")\(range.map { " " + $0 } ?? ""))") }
            requested = true
            lastByte = Date()
            if phase == .opened || phase == .prompt { setPhase(.transfer) }
        case .bytes(let sent, let total):
            lastByte = Date()
            if phase == .opened || phase == .prompt { setPhase(.transfer) }
            if phase == .transfer, total > 0 {
                let f = 0.5 * Double(sent) / Double(total)
                if f - transferFraction >= 0.005 || f >= 0.5 {
                    transferFraction = f
                    emit(.installing(fraction: f))
                }
            }
        case .finished:
            note("iOS has the whole app")
            if phase != .installing { setPhase(.installing) }
            if selfUpdate != nil {
                savePending(.sent)
                scheduleHandOff("iOS has every byte")
            }
        case .failed(let why):
            fail("Install failed", "A file in the signed app couldn't be read while iOS was copying it.", detail: why)
        }
    }

    private func tick() {
        guard phase != .finished else { ticker?.cancel(); return }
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
            // E11: iOS working on FastSign with no request yet is Install, not Cancel (it may wait for FastSign to leave).
            if selfUpdate != nil, selfUpdatePromptTick(inPhase: inPhase) { break }
            // Before iOS 27 the alert makes FastSign inactive; back with no request and no trip to the Home Screen
            // means Cancel. 15 s, not 5, so a slow first request after Install isn't taken for Cancel.
            if promptResigned, !enteredBackgroundFromPrompt, let back = activeAgainAt, Date().timeIntervalSince(back) > 15, !requested {
                fail("Install cancelled", "Cancelled in Apple's prompt.", nil, cancellation: true)
            } else if inPhase > 300 {
                let v = InstallDiagnosis.verdict(.init(moment: .notFetched, iOS: UIDevice.current.systemVersion))
                if v.cause == .unexplained {
                    fail("Install didn't start", "Apple's prompt wasn't answered.", "Try Again and tap Install")
                } else {
                    fail(v.title, v.reason, v.action, detail: InstallDiagnosis.logLines(v).joined(separator: "\n"))
                }
            }
        case .transfer:
            if selfUpdate != nil { selfUpdateTransferTick() }
            // A self-update may have gone to the Home Screen for iOS to carry on: give it longer.
            if Date().timeIntervalSince(lastByte) > (selfUpdate != nil ? 120 : 60) {
                let free = LiveEngine.freeSpace()
                if let free, Double(free) < Double(signedBytes) * 1.1 + 200_000_000 {
                    let (title, reason, action) = InstallDiagnosis.copy(.storage, .init(moment: .refused, freeBytes: free, appBytes: signedBytes))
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

    // MARK: Self-update

    /// The record the next launch reads. Saved at each stage with the log so far (Copy Log after the relaunch).
    private func savePending(_ stage: SelfUpdate.Pending.Stage?) {
        guard let su = selfUpdate else { return }
        if pending == nil, let to = updateVersion {
            pending = SelfUpdate.Pending(bundleID: su.bundleID, from: su.running, to: to, startedAt: Date())
        }
        guard var p = pending else { return }
        if let stage { p.stage = stage }
        p.log = log
        pending = p
        do { try SelfUpdateLive.store.save(p) } catch { note("Couldn't save the update record: \(error)") }
    }

    /// iOS's own progress for FastSign (private API, best effort), logged as device evidence for the hand-off.
    private func noteInstalldProgress() {
        guard let p = Workspace.installProgress(bundleID) else { return }
        if installdSeenAt == nil { installdSeenAt = Date() }
        if installdProgress == nil || abs(p - (installdProgress ?? 0)) >= 0.1 || (p >= 1 && (installdProgress ?? 0) < 1) {
            note("iOS install progress \(Int((p * 100).rounded()))%")
            installdProgress = p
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
        let h = handOff
        note("Hand-off: \(h.action.rawValue) in \(h.settle) s (\(why))")
        savePending(.handedOff)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(h.settle))
            guard let self, self.phase != .finished else { return }
            switch h.action {
            case .stay:
                self.note("Hand-off: staying open; close FastSign to finish")
                self.savePending(nil)
            case .suspend:
                self.goHome()
            case .exit:
                self.exitForUpdate()
            case .suspendThenExit:
                self.goHome()
                try? await Task.sleep(for: .seconds(h.exitDelay))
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
        exit(0)
    }

    /// D11: a confirmed install proves this iPhone is in the profile. Never called on the assumed path.
    private func learnDevice() {
        if let p = signedProfile { DeviceContext.recordInstall(with: p) }
        // H4: remember this build's check scheme, so "is it installed, and whose" works where the proxy doesn't.
        if let scheme = checkScheme, let p = signedProfile {
            InstallLedger.record(bundleID: bundleID, scheme: scheme, teamID: p.teamID, appID: p.applicationIdentifier)
        }
    }

    private func checkInstalled(elapsed: TimeInterval) {
        let schemeAnswers = checkScheme.map { UIApplication.shared.canOpenURL(URL(string: "\($0)://")!) } ?? false
        let progress = Workspace.installProgress(bundleID)
        if let p = progress {
            let f = 0.5 + 0.5 * min(max(p, 0), 1)
            if f > (installFraction ?? 0) + 0.005 { installFraction = f; emit(.installing(fraction: f)) }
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

    /// A11: work out the most likely reason, asking Apple about the certificate again first (revocations land
    /// between pre-flight and install), then end on one plain sentence and what to do.
    private func diagnoseAndFail(_ moment: InstallDiagnosis.Moment) {
        guard !diagnosing, phase != .finished else { return }
        diagnosing = true
        Task { @MainActor in
            var revoked = certificate?.revoked
            if let paths = certPaths, let leaf = try? Data(contentsOf: paths.leaf) {
                let r = await RevocationCheck.check(leaf: leaf, issuer: try? Data(contentsOf: paths.issuer), timeout: 5)
                if let rv = r.revoked { revoked = rv; note("Revocation re-checked: \(rv ? "revoked" : "valid")") }
            }
            if phase == .finished { return }
            // Late landing while we asked Apple: still a success.
            if let scheme = checkScheme, UIApplication.shared.canOpenURL(URL(string: "\(scheme)://")!) {
                note("Installed (check scheme answered late)")
                learnDevice()
                return done()
            }
            let own = ProvisioningProfile.own
            let facts = InstallDiagnosis.Facts(
                moment: moment,
                revoked: revoked,
                expired: (certificate?.expires ?? .distantFuture) < Date() || (signedProfile?.expiration ?? .distantFuture) < Date(),
                deviceIncluded: signedProfile?.includesThisDevice(),
                signingTeam: signedProfile?.teamID ?? certificate?.teamID ?? "",
                installedTeam: installedTeam,
                replacing: replacing,
                kind: certificate?.kind ?? .unknown,
                developerModeOn: own.map { !$0.provisionsAllDevices && !$0.devices.isEmpty } ?? false,
                freeBytes: LiveEngine.freeSpace(),
                appBytes: signedBytes,
                riskyEntitlements: riskyEntitlements,
                iOS: UIDevice.current.systemVersion)
            let v = InstallDiagnosis.verdict(facts)
            diagnosing = false
            fail(v.title, v.reason, v.action, detail: InstallDiagnosis.logLines(v).joined(separator: "\n"))
        }
    }

    /// B18, B19: the download's size is known from its first bytes; stop early if the whole job can't fit, rather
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
        let s = Date().timeIntervalSince(started)
        note(String(format: "Done in %.1f s", s))
        if phase != .finished { onDone?(InstallReceipt(bundleID: bundleID, checkScheme: checkScheme)) }
        finish(.done(seconds: s, notes: notes))
    }

    // MARK: Helpers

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
        var req = URLRequest(url: url, timeoutInterval: 3)
        req.httpMethod = "HEAD"
        req.setValue("1", forHTTPHeaderField: LocalServer.selfCheckHeader)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, resp) = try? await session.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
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
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Lets a callback fire at most every `interval` seconds (thread-safe).
final class Throttle: @unchecked Sendable {
    private let interval: TimeInterval
    private var last = Date.distantPast
    private let lock = NSLock()
    init(interval: TimeInterval) { self.interval = interval }
    func ready() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        if now.timeIntervalSince(last) >= interval { last = now; return true }
        return false
    }
}

/// Collects log lines from a background task.
final class LineBuffer: @unchecked Sendable {
    private var lines: [String] = []
    private let lock = NSLock()
    func append(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
    func drain() -> [String] { lock.lock(); defer { lines = []; lock.unlock() }; return lines }
}
