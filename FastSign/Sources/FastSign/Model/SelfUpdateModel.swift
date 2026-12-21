import Foundation
import Observation
import UIKit

/// The Settings row "Update FastSign" and the note after an update. The source is pluggable
/// (SelfUpdateLive.configuredSource): none in release builds until hosting is decided, so the row stays hidden.
@MainActor
@Observable
final class SelfUpdateModel {
    enum State: Equatable {
        case unconfigured                     // no source: no row
        case checking
        case upToDate(SelfUpdate.Version)     // the source's build isn't newer
        case available(SelfUpdate.Offer)
        case unavailable(String)              // the source couldn't be read: one plain line
    }

    private(set) var state: State = .unconfigured
    /// Why this certificate can't update FastSign, shown as an alert from the row.
    var blocked: SelfUpdate.Problem?
    /// Said once at launch after a self-update: title, message and the old run's log for Copy Log.
    var notice: (title: String, message: String, showLog: Bool)?
    /// The last self-update's log (kept after the alert closes, for Copy Log).
    @ObservationIgnored private(set) var lastLog = ""
    @ObservationIgnored private var lastCheck: Date?
    /// The launch alert's offer ("FastSign 1.3 is available"): Update, Later or Skip This Version.
    var prompt: SelfUpdate.Offer?

    private static let lastPromptKey = "selfUpdate.lastPrompt"
    private static let skippedKey = "selfUpdate.skipped"

    /// At launch: ask the source quietly and raise the alert when SelfUpdate.shouldPrompt says so.
    func launchCheck() async {
        guard SelfUpdateLive.configuredSource != nil else { return }
        let defaults = UserDefaults.standard
        let last = defaults.object(forKey: Self.lastPromptKey) as? Date
        // Nothing to do inside a day of the last alert: don't even ask the server.
        if let last, Date().timeIntervalSince(last) < 86_400 { return }
        await refresh(force: true)
        guard case .available(let offer) = state,
              SelfUpdate.shouldPrompt(offer, running: running, skipped: defaults.string(forKey: Self.skippedKey),
                                      lastPrompt: last, now: Date())
        else { return }
        defaults.set(Date(), forKey: Self.lastPromptKey)
        prompt = offer
    }

    func skip(_ offer: SelfUpdate.Offer) {
        if let version = offer.version { UserDefaults.standard.set(version.description, forKey: Self.skippedKey) }
        prompt = nil
    }

    var running: SelfUpdate.Version { SelfUpdateLive.runningVersion }

    /// Reads and clears the record a self-update left. True when there was one for this copy (the in-flight
    /// "didn't finish" notice is then this one's to give).
    func readPendingAtLaunch() -> Bool {
        let store = SelfUpdateLive.store
        guard let pending = store.load() else { return false }
        store.clear()
        let outcome = SelfUpdate.outcome(pending, running: running, bundleID: Bundle.main.bundleIdentifier ?? "", now: Date())
        FSLog.engine.notice("self-update record: \(String(describing: outcome), privacy: .public) stage \(pending.stage.rawValue, privacy: .public)")
        if let said = SelfUpdate.notice(outcome) {
            let head = "FastSign self-update \(pending.from) to \(pending.to), last stage \(pending.stage.rawValue), now \(running)"
            lastLog = ([head] + pending.log).joined(separator: "\n")
            var showLog = false
            if case .notApplied = outcome { showLog = true }
            #if DEBUG
            showLog = true
            #endif
            notice = (said.title, said.message, showLog)
        }
        return true
    }

    /// Asks the source what it offers, at most once a minute unless `force`.
    func refresh(force: Bool = false) async {
        guard let source = SelfUpdateLive.configuredSource else { state = .unconfigured; return }
        if !force, let last = lastCheck, Date().timeIntervalSince(last) < 60, state != .checking { return }
        lastCheck = Date()
        state = .checking
        do {
            let offer = try await SelfUpdateLive.offer(from: source)
            if let version = offer.version, SelfUpdate.order(version, against: running) != .newer, !allowSame {
                state = .upToDate(version)
            } else {
                state = .available(offer)
            }
        } catch SelfUpdateLive.LookupError.missingFile {
            state = .unavailable("The update file isn't there.")
        } catch SelfUpdateLive.LookupError.notAnApp {
            state = .unavailable("The update file isn't an app.")
        } catch SelfUpdateLive.LookupError.badFeed {
            state = .unavailable("The update information couldn't be read.")
        } catch {
            state = .unavailable("Couldn't check for an update. Check your connection.")
        }
    }

    private var allowSame: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "FSSelfUpdateAllowSame")
        #else
        return false
        #endif
    }

    /// The row's second line.
    var line: String {
        switch state {
        case .unconfigured: return ""
        case .checking: return "Checking"
        case .upToDate: return "Up to date"
        case .available(let offer):
            if offer.version != nil { return "Available" }
            if case .remote(let url) = offer.location { return "Test build from \(url.host ?? "a link")" }
            return "Test build from a file"
        case .unavailable(let why): return why
        }
    }

    /// The Mono figure at the row's end: the offered version, or the running one when up to date.
    var figure: String? {
        switch state {
        case .available(let offer): return offer.version?.description
        case .upToDate: return running.description
        default: return nil
        }
    }
}

enum SelfUpdatePrep {
    case ready(InstallRequest)
    case blocked(SelfUpdate.Problem)
    case noCertificate
    case nothing
}

extension AppModel {
    /// The Settings row's tap, checked before the sheet closes: the request for the normal install screen, signed
    /// with the certificate FastSign is signed with when it's one of yours (else the active one), or why not.
    func prepareSelfUpdate() -> SelfUpdatePrep {
        guard case .available(let offer) = selfUpdate.state, let updater = engine as? SelfUpdating else { return .nothing }
        let ready = updater.selfUpdateReadiness()
        guard ready.certificate != nil else { return .noCertificate }
        if let problem = ready.problems.first { return .blocked(problem) }
        var options = SignOptions()
        options.expectedSHA256 = offer.sha256
        let source: AppSource = switch offer.location {
        case .remote(let url): .remote(url)
        case .file(let url): .local(url)
        }
        let request = InstallRequest(source: source, title: "FastSign",
                                     subtitle: offer.version.map { "Update to \($0)" } ?? "Update",
                                     bundleID: Bundle.main.bundleIdentifier ?? SelfUpdate.builtBundleID,
                                     version: offer.version?.short ?? "", sizeBytes: offer.sizeBytes,
                                     iconURL: nil, iconPNG: SelfUpdateLive.iconPNG, sourceName: nil, downloadURL: nil,
                                     options: options, isSelfUpdate: true)
        return .ready(request)
    }

    func launchSelfUpdateCheck() async {
        guard !showOnboarding, !showInstallSheet, session == nil else { return }
        #if DEBUG
        guard UserDefaults.standard.string(forKey: "FSLens") == nil,
              !UserDefaults.standard.bool(forKey: "FSSelfUpdateAuto") else { return }
        #endif
        await selfUpdate.launchCheck()
    }

    /// The launch alert's Update: the same path as the Settings row.
    func startPromptedSelfUpdate() {
        selfUpdate.prompt = nil
        startPreparedSelfUpdate()
    }

    /// Starts the self-update `prepareSelfUpdate` readies, or says why it can't. `ifNothing` runs when nothing is on offer.
    private func startPreparedSelfUpdate(ifNothing: () -> Void = {}) {
        switch prepareSelfUpdate() {
        case .ready(let request): start(request)
        case .blocked(let problem): importError = problem.title + ". " + problem.reason
        case .noCertificate: showCertificateSheet = true
        case .nothing: ifNothing()
        }
    }

    #if DEBUG
    /// `-FSSelfUpdate <link> -FSSelfUpdateAuto YES`: check and start straight after launch (device tests).
    func autoStartSelfUpdate() async {
        guard UserDefaults.standard.bool(forKey: "FSSelfUpdateAuto") else { return }
        showOnboarding = false
        try? await Task.sleep(for: .seconds(1.5))
        await selfUpdate.refresh(force: true)
        startPreparedSelfUpdate { importError = "No FastSign update: \(selfUpdate.line)" }
    }
    #endif
}
