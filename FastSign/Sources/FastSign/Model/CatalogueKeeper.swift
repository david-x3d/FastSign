import BackgroundTasks
import Foundation
import Network
import UIKit

/// Keeps the catalogue and the user's sources current for as long as FastSign is on screen: a check on arriving, one
/// every few minutes after it, sooner after one that failed, and at once when the connection comes back.
@MainActor
final class CatalogueKeeper {
    private let catalogue: CatalogueStore
    private let isBusy: () -> Bool
    private var checking: Task<Void, Never>?
    private var connection: NWPathMonitor?
    private var online = true

    init(catalogue: CatalogueStore, isBusy: @escaping () -> Bool) {
        self.catalogue = catalogue
        self.isBusy = isBusy
    }

    /// FastSign is on screen. Does nothing when it already was (Control Centre, a call).
    func start() {
        guard checking == nil else { return }
        watchConnection()
        check()
    }

    func stop() {
        checking?.cancel()
        checking = nil
        connection?.cancel()
        connection = nil
    }

    private func check() {
        checking?.cancel()
        checking = Task {
            var failures = 0
            while !Task.isCancelled {
                if isBusy() {
                    try? await Task.sleep(for: .seconds(RefreshRules.whileBusy))
                    continue
                }
                // A task of its own: leaving FastSign ends the waiting, not a download that's nearly there.
                let reached = await Task { await catalogue.revalidate() }.value
                failures = reached ? 0 : failures + 1
                try? await Task.sleep(for: .seconds(RefreshRules.wait(afterFailures: failures)))
            }
        }
    }

    private func watchConnection() {
        online = true
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.connectionChanged(online: online) }
        }
        monitor.start(queue: .global(qos: .utility))
        connection = monitor
    }

    private func connectionChanged(online now: Bool) {
        let back = now && !online
        online = now
        if back, checking != nil { check() }
    }
}

/// The same check now and then while FastSign isn't open, so it opens up to date. iOS decides when, from how often
/// FastSign is used, and never runs it with Background App Refresh off or after FastSign was swiped away.
enum BackgroundRefresh {
    /// Does the check: true when everything answered. Set by AppModel.
    @MainActor static var run: (() async -> Bool)?
    nonisolated(unsafe) private static var registered: String?

    /// Before FastSign finishes launching, which is the only time iOS allows it. The handler is made outside the main
    /// actor because iOS calls it on a queue of its own.
    nonisolated static func register() {
        guard let id = RefreshRules.backgroundID(in: Bundle.main.infoDictionary),
              BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil, launchHandler: { handle($0) }) else { return }
        registered = id
    }

    /// Asks for the next one. Asking again replaces the last.
    nonisolated static func schedule() {
        guard let registered else { return }
        let request = BGAppRefreshTaskRequest(identifier: registered)
        request.earliestBeginDate = Date(timeIntervalSinceNow: RefreshRules.backgroundEvery)
        do { try BGTaskScheduler.shared.submit(request) } catch {
            FSLog.engine.notice("background refresh not scheduled: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated private static func handle(_ task: BGTask) {
        schedule()
        let ending = Ending(task)
        let work = Task { @MainActor in
            // iOS keeps FastSign awake for its own launches; this does the same when it was only just left.
            let awake = UIApplication.shared.beginBackgroundTask(withName: "FastSign refresh")
            defer { UIApplication.shared.endBackgroundTask(awake) }
            return await run?() ?? false
        }
        task.expirationHandler = {
            work.cancel()
            ending.end(false)
        }
        Task { ending.end(await work.value) }
    }

    /// iOS is told once, by whichever comes first: the check or its time running out.
    private final class Ending: @unchecked Sendable {
        private let lock = NSLock()
        private var task: BGTask?
        init(_ task: BGTask) { self.task = task }
        func end(_ success: Bool) {
            let ended = lock.withLock { defer { task = nil }; return task }
            ended?.setTaskCompleted(success: success)
            if ended != nil { FSLog.engine.notice("background refresh ended, everything answered: \(success)") }
        }
    }

    #if DEBUG
    /// `-FSRefreshInBackground YES`: iOS runs the check as soon as FastSign leaves the screen, by its own debugging hook.
    @MainActor static func runNowIfAsked() {
        guard UserDefaults.standard.bool(forKey: "FSRefreshInBackground"), let registered else { return }
        BGTaskScheduler.shared.perform(NSSelectorFromString("_simulateLaunchForTaskWithIdentifier:"), with: registered)
    }
    #endif
}
