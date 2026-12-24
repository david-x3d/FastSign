import Foundation
import UIKit

/// Writes down how an install goes: the lines behind Copy Log, and the same story as named fields. Both are kept on
/// disk as they grow, so they are still there after FastSign was closed.
@MainActor
final class AttemptRecorder {
    var attempt = InstallAttempt()
    private(set) var lines: [String] = []
    private let started: Date
    private var scrubber = AttemptLog.scrubber()
    private var savedAt = Date.distantPast
    private var keeps = true

    init(started: Date) { self.started = started }

    var log: String { lines.joined(separator: "\n") }

    /// Before anything can fail: what is being installed and with what.
    func describe(title: String, source: AppSource, options: SignOptions, cert: Certificate?, selfUpdate: Bool) {
        attempt.name = options.displayName ?? title
        attempt.bundleID = options.bundleID ?? ""
        switch source {
        case .local: attempt.source = "imported"
        case .remote(let url): attempt.source = url.host ?? "link"
        }
        attempt.customised = options.isCustomised
        attempt.model = Device.model
        attempt.iOS = UIDevice.current.systemVersion
        attempt.fastSign = "\(SelfUpdateLive.runningVersion)"
        attempt.freeBytes = LiveEngine.freeSpace()
        // FastSign's own update has its own record for the next launch, and always ends by closing FastSign.
        keeps = !selfUpdate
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
        save(now: true)
        if keeps { AttemptLog.store.prune() }
    }

    /// IDs of the user's that turn up later and must not be in the log either.
    func hide(_ ids: String?...) { scrubber.ids += ids.compactMap { $0 } }

    func note(_ line: String) {
        let elapsed = String(format: "%6.1f", Date().timeIntervalSince(started))
        let line = "[\(elapsed)] \(scrubber.scrub(line))"
        lines.append(line)
        attempt.add(line)
        save()
    }

    /// `now` for the moments a report turns on; anything else at most once a second.
    func save(now: Bool = false) {
        guard keeps else { return }
        let date = Date()
        guard now || date.timeIntervalSince(savedAt) >= 1 else { return }
        savedAt = date
        attempt.lastAliveAt = date
        AttemptLog.store.save(attempt)
    }

    /// A sign of life for the next launch while nothing else happens.
    func keepFresh() {
        if Date().timeIntervalSince(savedAt) >= 15 { save(now: true) }
    }

    /// Stages only go forward: the report says how far it got. `sent`: iOS has every byte of the app.
    func reach(_ stage: InstallStage, sent: Bool) {
        let reached: InstallAttempt.Stage
        switch stage {
        case .queued: reached = .starting
        case .downloading: reached = .downloading
        case .preparing: reached = .preparing
        case .signing: reached = .signing
        case .verifying: reached = .checking
        case .openingPrompt: reached = .openingPrompt
        case .waitingForApproval: reached = .prompt
        case .installing: reached = sent ? .installing : .copying
        case .waitingForIOS: reached = .copying
        case .waitingForClose: reached = .installing
        case .done, .failed: return
        }
        guard attempt.outcome == .running, reached > attempt.stage else { return }
        attempt.stage = reached
        save(now: true)
    }

    func end(_ stage: InstallStage) {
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
        save(now: true)
    }
}
