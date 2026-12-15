import BackgroundTasks
import Foundation
import UIKit
import UserNotifications

/// Keeps one Get going when the user leaves FastSign.
///
/// iOS 26+: a `BGContinuedProcessingTask` submitted from the Get tap. While FastSign is in the background iOS shows
/// its progress (download, unzip, sign) in a system Live Activity, where the user can also stop it. It ends once the
/// app is signed: Apple's install prompt only opens with FastSign in the foreground, so from there a notification
/// asks the user back.
/// Every iOS, and the only help on 17-25: a `beginBackgroundTask` grace period (about 30 s once FastSign leaves the
/// screen). The download itself carries on while FastSign is suspended either way (background URLSession).
final class BackgroundWork: @unchecked Sendable {
    private let lock = NSLock()
    private let title: String
    private let hasDownload: Bool
    private let logLine: @Sendable (String) -> Void
    private var task: BGTask?
    private var ended = false
    private var fraction = 0.0
    private var subtitle = "Starting"
    private var lastTitleUpdate = Date.distantPast
    @MainActor private var grace: UIBackgroundTaskIdentifier = .invalid
    /// Main actor: iOS took the continued task back (the user tapped Stop, or the system needed the resources).
    @MainActor var onExpire: (() -> Void)?
    /// Main actor: the grace period ran out while no continued task was running, just before iOS suspends
    /// FastSign. Called synchronously inside iOS's expiration handler: keep it short.
    @MainActor var onGraceExpired: (() -> Void)?

    /// `log` gets one plain line per change, on any thread.
    init(title: String, hasDownload: Bool, log: @escaping @Sendable (String) -> Void) {
        self.title = title
        self.hasDownload = hasDownload
        self.logLine = log
    }

    /// The continued task is running (iOS 26+, accepted and started).
    var isContinued: Bool { lock.withLock { task != nil } }

    /// Overall progress last reported, 0...1.
    var reportedFraction: Double { lock.withLock { fraction } }

    /// Call from the user's tap, with FastSign in the foreground.
    @MainActor func start() {
        beginGrace()
        if #available(iOS 26, *) { submitContinued() } else { logLine("Background: grace period only before iOS 26") }
    }

    /// A fresh grace period, e.g. when a download finishes while FastSign is in the background without a continued task.
    @MainActor func renewGrace() {
        guard !lock.withLock({ ended }) else { return }
        endGrace()
        beginGrace()
    }

    /// Ends both. `success` false tells iOS the work didn't finish. Safe to call more than once.
    @MainActor func end(success: Bool) {
        let t: BGTask? = lock.withLock {
            if ended { return nil }
            ended = true
            if success { fraction = 1; subtitle = "Ready" }
            let t = task
            task = nil
            return t
        }
        if let t {
            if success { push(force: true, to: t) }
            t.setTaskCompleted(success: success)
            logLine(success ? "Background: task finished" : "Background: task ended early")
        }
        endGrace()
    }

    /// Any thread. Moves the system progress on (never backwards) and, at most once a second, its subtitle.
    func update(_ stage: InstallStage) {
        guard let (f, sub) = describe(stage) else { return }
        let t: BGTask? = lock.withLock {
            if ended { return nil }
            fraction = max(fraction, f)
            subtitle = sub
            return task
        }
        if let t { push(force: false, to: t) }
    }

    // MARK: Continued processing (iOS 26+)

    /// From Info.plist: the BGTaskSchedulerPermittedIdentifiers entry ending in `.install.*`, minus the `*`.
    /// iOS wants it to start with the running bundle ID, which changes whenever FastSign is re-signed.
    static var identifierPrefix: String? {
        let ids = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        let own = (Bundle.main.bundleIdentifier ?? "") + "."
        let match = ids.first { $0.hasSuffix(".install.*") && $0.hasPrefix(own) } ?? ids.first { $0.hasSuffix(".install.*") }
        return match.map { String($0.dropLast()) }
    }

    @available(iOS 26, *)
    @MainActor private func submitContinued() {
        guard let prefix = Self.identifierPrefix else {
            logLine("Background: no task identifier in Info.plist, grace period only")
            return
        }
        // One identifier per Get: iOS kills an app that registers the same identifier twice.
        let id = prefix + UUID().uuidString.prefix(8).lowercased()
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil, launchHandler: launchHandler())
        guard registered else {
            logLine("Background: iOS refused to register \(id), grace period only")
            return
        }
        let title = "Getting \(self.title)"
        let log = logLine
        // iOS 27's submit may block, so it runs off the main thread; the request is made there too (not Sendable).
        DispatchQueue.global(qos: .userInitiated).async {
            let req = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: "Starting")
            req.strategy = .fail     // run now or not at all: a Get that starts minutes later would be confusing
            if #available(iOS 27, *) {
                BGTaskScheduler.shared.submitTaskRequest(req) { error in
                    log(error.map { "Background: task refused (\(Self.explain($0))), grace period only" }
                        ?? "Background: task submitted \(id)")
                }
            } else {
                do {
                    try BGTaskScheduler.shared.submit(req)
                    log("Background: task submitted \(id)")
                } catch {
                    log("Background: task refused (\(Self.explain(error))), grace period only")
                }
            }
        }
    }

    /// Made outside the main actor: iOS calls it on a background queue, and a closure formed in a @MainActor
    /// method would inherit that isolation and trap there (seen on device).
    private func launchHandler() -> @Sendable (BGTask) -> Void {
        { [weak self] t in
            guard let self else { t.setTaskCompleted(success: false); return }
            self.attach(t)
        }
    }

    private func attach(_ t: BGTask) {
        let already: Bool = lock.withLock {
            if ended { return true }
            task = t
            return false
        }
        if already { t.setTaskCompleted(success: true); return }
        if #available(iOS 26, *), let c = t as? BGContinuedProcessingTask {
            c.progress.totalUnitCount = 1000
        }
        t.expirationHandler = { [weak self] in self?.expired() }
        logLine("Background: continued processing running")
        push(force: true, to: t)
    }

    private func expired() {
        let t: BGTask? = lock.withLock { let t = task; task = nil; return t }
        t?.setTaskCompleted(success: false)
        logLine("Background: iOS stopped the task")
        Task { @MainActor in self.onExpire?() }
    }

    private func push(force: Bool, to t: BGTask) {
        guard #available(iOS 26, *), let c = t as? BGContinuedProcessingTask else { return }
        let (f, sub, due): (Double, String, Bool) = lock.withLock {
            let due = force || Date().timeIntervalSince(lastTitleUpdate) >= 1
            if due { lastTitleUpdate = Date() }
            return (fraction, subtitle, due)
        }
        // iOS reads completedUnitCount (not a child progress) to judge whether the task is stuck.
        let units = Int64((f * 1000).rounded())
        if units > c.progress.completedUnitCount { c.progress.completedUnitCount = units }
        if due { c.updateTitle(c.title, subtitle: sub) }
    }

    /// Overall fraction and subtitle. The download takes the first 60% when there is one.
    private func describe(_ s: InstallStage) -> (Double, String)? {
        let base = hasDownload ? 0.6 : 0.0
        let pct = { (x: Double) in "\(Int((min(max(x, 0), 1) * 100).rounded()))%" }
        switch s {
        case .downloading(let r, let t):
            guard let t, t > 0 else { return (0, "Downloading \(ByteCountFormatter.string(fromByteCount: r, countStyle: .file))") }
            let x = Double(r) / Double(t)
            return (base * min(1, x), "Downloading \(pct(x))")
        case .preparing: return (base + 0.02, "Preparing")
        case .signing(let f): return (base + 0.05 + (0.97 - base - 0.05) * (f ?? 0), f.map { "Signing \(pct($0))" } ?? "Signing")
        case .verifying: return (0.97, "Checking the signature")
        default: return nil
        }
    }

    private static func explain(_ error: Error) -> String {
        let ns = error as NSError
        guard ns.domain == BGTaskScheduler.errorDomain else { return "\(ns.domain) \(ns.code)" }
        switch ns.code {
        case 1: return "unavailable: Background App Refresh may be off"
        case 2: return "too many pending tasks"
        case 3: return "not permitted: identifier or background mode"
        case 4: return "iOS is busy, can't start now"
        default: return "error \(ns.code)"
        }
    }

    // MARK: Grace period (every iOS)

    @MainActor private func beginGrace() {
        guard grace == .invalid else { return }
        // iOS calls this on the main thread and wants the task ended before it returns, or it kills the app.
        grace = UIApplication.shared.beginBackgroundTask(withName: "FastSign Get") { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.isContinued && !self.lock.withLock({ self.ended }) {
                    self.logLine("Background: grace period over")
                    self.onGraceExpired?()
                }
                self.endGrace()
            }
        }
    }

    @MainActor private func endGrace() {
        guard grace != .invalid else { return }
        UIApplication.shared.endBackgroundTask(grace)
        grace = .invalid
    }
}

/// Local notifications for a Get that ends while FastSign is in the background. One at a time: a newer one replaces
/// the last. Permission is asked at the first Get, not at launch.
enum Notify {
    static let id = "install"

    /// Tapping a notification calls this (AppModel shows the install screen again).
    @MainActor static var opened: (() -> Void)?

    static func askOnce() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            guard s.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    static func post(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    static func clear() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }
}
