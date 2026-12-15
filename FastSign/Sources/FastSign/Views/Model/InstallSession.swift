import Foundation
import Observation
import SwiftUI

/// What we are installing, independent of where it came from.
struct InstallRequest: Hashable, Sendable {
    var source: AppSource
    var title: String               // app name shown in Apple's prompt and on our screens
    var subtitle: String?           // variant ("YTKACE 1.2.2")
    var bundleID: String            // original bundle ID (catalogue or IPA)
    var version: String
    var sizeBytes: Int64?
    var iconURL: URL?
    var iconPNG: Data?
    var sourceName: String?
    var downloadURL: URL?           // for updates later
    var options: SignOptions
    /// E11: a newer FastSign over the running one (AppModel.startSelfUpdate). Never in the Library.
    var isSelfUpdate = false
}

/// One Get, from tap to the last stage. Drives the install sheet and the in-place Get progress.
///
/// Observation granularity: rows only read `isRunning` (and the session's identity), which change twice per Get.
/// `stage` and `progress` change on every tick and are read only by the live ring or capsule and the install
/// sheet, so a download redraws one view, not every Get button on screen.
@MainActor
@Observable
final class InstallSession: Identifiable {
    let id = UUID()
    let request: InstallRequest
    let isFirstInstall: Bool
    let startedAt: Date
    /// The certificate that was active when this Get started: the one that signs it, saved on the record.
    @ObservationIgnored var signer: Certificate?

    private(set) var stage: InstallStage = .queued
    /// Stage-weighted progress (see `computeProgress`), stored so it's worked out once per tick.
    private(set) var progress: Double = 0
    /// Coarse outcome: written only when it actually changes, so rows aren't invalidated per tick.
    private(set) var isRunning = true
    private(set) var isDone = false
    private(set) var failure: InstallFailure?
    /// Before Apple's prompt (the install screen's Cancel).
    private(set) var beforeApproval = true
    private(set) var downloaded = false        // a download stage was seen (remote source)
    private(set) var downloadTotal: Int64?
    private(set) var signSeconds: Double?
    private(set) var totalSeconds: Double?
    /// The engine's notes for the done screen (B26: encrypted extensions removed).
    private(set) var notes: [String] = []
    /// The "you can leave FastSign" line under a long job. Set by the background-progress lens; otherwise the
    /// size decides (`mayLeaveHint`).
    @ObservationIgnored var forceLeaveHint = false

    /// B10, B19: big jobs keep going when the user leaves (continued processing on iOS 26+, keep-alive before), so
    /// say so while downloading and signing anything over 100 MB.
    var mayLeaveHint: Bool {
        switch stage {
        case .downloading, .preparing, .signing:
            return forceLeaveHint || (request.sizeBytes ?? downloadTotal ?? 0) > 100_000_000
        default: return false
        }
    }

    /// Only read when the log is copied, never in a view body.
    @ObservationIgnored private(set) var log: [String] = []

    @ObservationIgnored private var signStartedAt: Date?
    /// The last stage before done or failed (the Steps sheet shows where a download stopped).
    @ObservationIgnored private(set) var lastRunningStage: InstallStage = .queued

    // Progress ticks are applied at most ~15 times a second; the latest held-back tick lands at the end of the
    // window, so the figure never sticks on a stale value.
    static let tickInterval = Duration.milliseconds(66)
    @ObservationIgnored private var lastTick: ContinuousClock.Instant?
    @ObservationIgnored private var pendingTick: InstallStage?
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    /// Start and end of each detail step (the Steps sheet). Written only when the step changes, not per tick.
    private(set) var timings: [DetailStep: StepTiming] = [:]
    /// The detail step that was running when the install failed.
    private(set) var failedDetail: DetailStep?
    /// When the session ended (done or failed).
    private(set) var endedAt: Date?

    init(request: InstallRequest, isFirstInstall: Bool, startedAt: Date = Date()) {
        self.request = request
        self.isFirstInstall = isFirstInstall
        self.startedAt = startedAt
    }

    /// The engine's stream lands here. Stage changes and final stages apply at once (animated); repeated
    /// progress ticks of the same stage are throttled to ~15 Hz.
    func receive(_ next: InstallStage) {
        let now = ContinuousClock.now
        if let kind = next.tickKind, kind == stage.tickKind, let last = lastTick, now - last < Self.tickInterval {
            pendingTick = next
            if flushTask == nil {
                let due = last + Self.tickInterval
                flushTask = Task { [weak self] in
                    try? await Task.sleep(until: due, clock: .continuous)
                    guard let self, !Task.isCancelled else { return }
                    self.flushTask = nil
                    guard self.isRunning, let tick = self.pendingTick else { return }
                    self.pendingTick = nil
                    self.lastTick = .now
                    withAnimation(Theme.smooth) { self.apply(tick) }
                }
            }
            return
        }
        lastTick = now
        withAnimation(Theme.smooth) { apply(next) }
    }

    func apply(_ next: InstallStage, at now: Date = Date()) {
        if next.tickKind == nil || next.tickKind != stage.tickKind {
            // A newer stage supersedes any held-back tick.
            flushTask?.cancel()
            flushTask = nil
            pendingTick = nil
        }
        noteTiming(next, at: now)
        let t = now.timeIntervalSince(startedAt)
        log.append(String(format: "%7.2f s  ", t) + describe(next))
        if case .failed = next {
            noteFailureProgress()
            noteFailureStep()
        }
        switch next {
        case .downloading(_, let total):
            downloaded = true
            if let total { downloadTotal = total }
        case .preparing, .signing:
            if signStartedAt == nil { signStartedAt = now }
        case .verifying, .openingPrompt, .waitingForApproval:
            if signSeconds == nil, let s = signStartedAt { signSeconds = now.timeIntervalSince(s) }
        case .done(let seconds, let n):
            totalSeconds = seconds
            if notes != n { notes = n }
            if signSeconds == nil, let s = signStartedAt { signSeconds = now.timeIntervalSince(s) }
        default: break
        }
        if !next.isFinal { lastRunningStage = next }
        stage = next
        progress = computeProgress
        let running: Bool, done: Bool
        switch next {
        case .done: running = false; done = true
        case .failed(let f): running = false; done = false; if failure != f { failure = f }
        default: running = true; done = false
        }
        if isRunning != running { isRunning = running }
        if isDone != done { isDone = done }
        let early: Bool
        switch next {
        case .queued, .downloading, .preparing, .signing, .verifying, .openingPrompt: early = true
        default: early = false
        }
        if beforeApproval != early { beforeApproval = early }
    }

    // MARK: Steps sheet timings

    /// The full step list (Steps sheet). The main screen shows one live line instead.
    enum DetailStep: Int, CaseIterable, Sendable { case download, prepare, sign, verify, approve, install }
    struct StepTiming: Equatable, Sendable { var start: Date; var end: Date? }

    private func detailStep(_ s: InstallStage) -> DetailStep? {
        switch s {
        case .downloading: .download
        case .preparing: .prepare
        case .signing: .sign
        case .verifying: .verify
        case .openingPrompt, .waitingForApproval: .approve
        case .installing: .install
        case .queued, .done, .failed: nil
        }
    }

    private func noteTiming(_ next: InstallStage, at now: Date) {
        let current = detailStep(stage)
        let upcoming = detailStep(next)
        guard current != upcoming || next.isFinal else { return }
        if let current, timings[current]?.end == nil { timings[current]?.end = now }
        if let upcoming, timings[upcoming] == nil { timings[upcoming] = StepTiming(start: now) }
        if case .failed = next { failedDetail = current }
        if next.isFinal { endedAt = now }
    }

    /// Which detail steps this install has (Download only for remote sources).
    var detailSteps: [DetailStep] {
        if case .local = request.source, !downloaded { return DetailStep.allCases.filter { $0 != .download } }
        return DetailStep.allCases
    }

    enum DetailState: Equatable { case waiting, active, done, failed }

    func detailState(_ step: DetailStep) -> DetailState {
        if failedDetail == step { return .failed }
        guard let t = timings[step] else { return .waiting }
        if t.end != nil { return .done }
        return isRunning ? .active : .waiting
    }

    func detailLabel(_ step: DetailStep) -> String {
        switch step {
        case .download: "Download"
        case .prepare: "Prepare"
        case .sign: "Sign on this \(Device.name)"
        case .verify: "Verify"
        case .approve: "Apple's prompt"
        case .install: "Install"
        }
    }

    /// The Plex value in the Steps sheet: a live figure while running, the step's time once done.
    func detailValue(_ step: DetailStep) -> String {
        if detailState(step) == .active {
            switch stage {
            case .downloading(let r, let t):
                if let t, t > 0 { return Fmt.part(r, of: t) }
                return Fmt.size(r)
            case .signing(let f?): return "\(Int((f * 100).rounded()))%"
            case .installing(let f?): return "\(Int((f * 100).rounded()))%"
            default: return ""
            }
        }
        guard let t = timings[step], let end = t.end else { return "" }
        if detailState(step) == .failed, step == .download, case .downloading(let r, let total) = lastRunningStage, let total {
            return Fmt.part(r, of: total)
        }
        return Fmt.seconds(end.timeIntervalSince(t.start))
    }

    /// Seconds from the tap to the end (done or failed), or so far.
    var elapsed: Double { (endedAt ?? Date()).timeIntervalSince(startedAt) }

    // MARK: The one live status line

    /// SF label of the status line under the name.
    var statusLabel: String {
        switch stage {
        case .queued: "Getting ready"
        case .downloading: "Downloading"
        case .preparing: "Preparing"
        case .signing: "Signing on this \(Device.name)"
        case .verifying: "Checking the signature"
        case .openingPrompt: "Opening Apple's prompt"
        case .waitingForApproval: "Tap Install in Apple's prompt"
        case .installing: "Installing to Home Screen"
        case .done: "Installed in"
        case .failed: "Stopped after"
        }
    }

    /// Plex number after the label, or "" for none.
    var statusValue: String {
        switch stage {
        case .downloading(let r, let t):
            if let t, t > 0 { return Fmt.part(r, of: t) }
            return Fmt.size(r)
        case .signing(let f?): return "\(Int((f * 100).rounded()))%"
        case .installing(let f?): return "\(Int((f * 100).rounded()))%"
        case .done(let s, _): return Fmt.seconds(totalSeconds ?? s)
        case .failed: return Fmt.seconds(elapsed)
        default: return ""
        }
    }

    // MARK: Honest progress

    /// Stage-weighted: each stage owns a fixed band and only moves inside it when the engine reports a real
    /// fraction. Holds while Apple's prompt is up. Never time-based.
    private var computeProgress: Double {
        let pre = downloaded ? 0.30 : 0.0      // download band, only when there is one
        let signEnd = downloaded ? 0.55 : 0.45
        let approval = signEnd + 0.05
        switch stage {
        case .queued: return 0
        case .downloading(let received, let total):
            guard let total, total > 0 else { return 0 }
            return pre * min(1, Double(received) / Double(total))
        case .preparing: return pre + 0.02
        case .signing(let f): return pre + 0.05 + (signEnd - pre - 0.05) * (f ?? 0)
        case .verifying: return signEnd
        case .openingPrompt: return signEnd + 0.025
        case .waitingForApproval: return approval
        case .installing(let f): return approval + (1 - approval) * min(1, f ?? 0)
        case .done: return 1
        case .failed: return progressBeforeFailure
        }
    }
    @ObservationIgnored private var progressBeforeFailure: Double = 0

    func noteFailureProgress() {
        if !isDone { progressBeforeFailure = progress }
    }

    /// The three steps on the install screen.
    enum Step: Int, CaseIterable { case sign, approve, install }
    enum StepState: Equatable { case waiting, active, done }

    func state(of step: Step) -> StepState {
        let current: Step
        switch stage {
        case .queued, .downloading, .preparing, .signing, .verifying: current = .sign
        case .openingPrompt, .waitingForApproval: current = .approve
        case .installing: current = .install
        case .done: return .done
        case .failed: return step.rawValue < failedStep.rawValue ? .done : .waiting
        }
        if step.rawValue < current.rawValue { return .done }
        return step == current ? .active : .waiting
    }
    @ObservationIgnored var failedStep: Step = .sign

    func noteFailureStep() {
        switch stage {
        case .openingPrompt, .waitingForApproval: failedStep = .approve
        case .installing: failedStep = .install
        case .failed: break
        default: failedStep = .sign
        }
    }

    func label(for step: Step) -> String {
        switch step {
        case .sign:
            switch stage {
            case .queued: return "Getting ready"
            case .downloading: return "Downloading"
            case .preparing, .signing, .verifying: return "Signing on \(Device.name)"
            default: return "Signed on \(Device.name)"
            }
        case .approve: return stage == .openingPrompt ? "Opening Apple's prompt" : "Tap Install in Apple's prompt"
        case .install:
            return isDone ? "Installed to Home Screen" : "Installing to Home Screen"
        }
    }

    /// The Plex value at the end of a step's leader. Never contradicts another row.
    func value(for step: Step) -> String {
        switch step {
        case .sign:
            if case .downloading(let r, let t) = stage {
                if let t, t > 0 { return "\(Int((Double(r) / Double(t) * 100).rounded()))%" }
                return Fmt.size(r)
            }
            if let s = signSeconds, state(of: .sign) == .done { return Fmt.seconds(s) }
            return ""
        case .approve: return ""
        case .install:
            if case .installing(let f?) = stage { return "\(Int((f * 100).rounded()))%" }
            if isDone { return Fmt.size(request.sizeBytes ?? downloadTotal) }
            return ""
        }
    }

    private func describe(_ s: InstallStage) -> String {
        switch s {
        case .queued: "queued"
        case .downloading(let r, let t): "downloading \(r)/\(t.map(String.init) ?? "?")"
        case .preparing: "preparing"
        case .signing(let f): "signing \(f.map { String(format: "%.2f", $0) } ?? "-")"
        case .verifying: "verifying"
        case .openingPrompt: "opening Apple's prompt"
        case .waitingForApproval: "waiting for approval"
        case .installing(let f): "installing \(f.map { String(format: "%.2f", $0) } ?? "-")"
        case .done(let s, let n): "done in \(s) s" + n.map { "\n" + $0 }.joined()
        case .failed(let f): "failed: \(f.title). \(f.reason)\n\(f.log)"
        }
    }

    var logText: String {
        (["FastSign install log", "\(request.title) \(request.version) (\(request.bundleID))"] + log).joined(separator: "\n")
    }
}

extension InstallStage {
    var isFinal: Bool {
        switch self {
        case .done, .failed: true
        default: false
        }
    }

    /// Stages that repeat with a moving figure (throttled); nil for one-off stages.
    var tickKind: Int? {
        switch self {
        case .downloading: 1
        case .signing: 2
        case .installing: 3
        default: nil
        }
    }
}
