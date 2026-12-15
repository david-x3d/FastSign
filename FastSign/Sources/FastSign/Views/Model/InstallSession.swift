import Foundation
import Observation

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
}

/// One Get, from tap to the last stage. Drives the install sheet and the in-place Get progress.
@MainActor
@Observable
final class InstallSession: Identifiable {
    let id = UUID()
    let request: InstallRequest
    let isFirstInstall: Bool
    let startedAt = Date()

    private(set) var stage: InstallStage = .queued
    private(set) var downloaded = false        // a download stage was seen (remote source)
    private(set) var downloadTotal: Int64?
    private(set) var signSeconds: Double?
    private(set) var totalSeconds: Double?
    private(set) var log: [String] = []

    @ObservationIgnored private var signStartedAt: Date?

    init(request: InstallRequest, isFirstInstall: Bool) {
        self.request = request
        self.isFirstInstall = isFirstInstall
    }

    var isRunning: Bool {
        switch stage { case .done, .failed: false; default: true }
    }
    var isDone: Bool { if case .done = stage { true } else { false } }
    var failure: InstallFailure? { if case .failed(let f) = stage { f } else { nil } }

    func apply(_ next: InstallStage) {
        let t = Date().timeIntervalSince(startedAt)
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
            if signStartedAt == nil { signStartedAt = .now }
        case .verifying, .waitingForApproval:
            if signSeconds == nil, let s = signStartedAt { signSeconds = Date().timeIntervalSince(s) }
        case .done(let seconds):
            totalSeconds = seconds
            if signSeconds == nil, let s = signStartedAt { signSeconds = Date().timeIntervalSince(s) }
        default: break
        }
        stage = next
    }

    // MARK: Honest progress

    /// Stage-weighted: each stage owns a fixed band and only moves inside it when the engine reports a real
    /// fraction. Holds while Apple's prompt is up. Never time-based.
    var progress: Double {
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
        case .waitingForApproval: current = .approve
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
        case .waitingForApproval: failedStep = .approve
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
            case .preparing, .signing, .verifying: return "Signing on iPhone"
            default: return "Signed on iPhone"
            }
        case .approve: return "Tap Install in Apple's prompt"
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
        case .waitingForApproval: "waiting for approval"
        case .installing(let f): "installing \(f.map { String(format: "%.2f", $0) } ?? "-")"
        case .done(let s): "done in \(s) s"
        case .failed(let f): "failed: \(f.title). \(f.reason)\n\(f.log)"
        }
    }

    var logText: String {
        (["FastSign install log", "\(request.title) \(request.version) (\(request.bundleID))"] + log).joined(separator: "\n")
    }
}
