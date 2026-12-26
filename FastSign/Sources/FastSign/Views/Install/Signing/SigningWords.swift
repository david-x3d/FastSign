import SwiftUI

/// Wording only this screen uses. Everything else is InstallCopy's and the session's.
enum SigningCopy {
    static func files(_ count: Int) -> String { count == 1 ? "1 file signed" : "\(Fmt.count(count)) files signed" }

    static func time(_ seconds: Double) -> String { "in \(figure(seconds)) seconds" }

    /// Two places only where one would say 0.0.
    static func figure(_ seconds: Double) -> String { figure(max(0.01, seconds), like: seconds) }

    static func figure(_ seconds: Double, like whole: Double) -> String {
        String(format: whole < 0.095 ? "%.2f" : whole < 9.95 ? "%.1f" : "%.0f", seconds)
    }
}

/// One sentence in three lines: which app, and what's happening to it. The lines don't move. Whatever matters right now
/// is bright and the rest is grey.
struct SigningWords: View {
    let session: InstallSession
    let saysSigning: Bool
    let line: CGFloat
    let showsFoot: Bool
    let showSteps: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var scale: CGFloat = 1

    /// The two lines under the name.
    private enum Middle: Equatable {
        case none
        case pair(String, String)
        case proof(InstallSession.Signed)
        case message(String, strong: Bool)
    }

    private var phase: InstallPhase { session.phase }
    private var proud: Bool { session.signed != nil && phase.isLive }

    var body: some View {
        let height = line * min(scale, 1.35)
        let middle = middle
        VStack(spacing: 0) {
            Text(title)
                .modifier(Headline(height: height))
                .lineLimit(phase == .failed ? 2 : 1)
                .minimumScaleFactor(0.6)
                .truncationMode(.middle)
                .frame(minHeight: height)
                .foregroundStyle(proud && !isMessage(middle) ? .secondary : .primary)
                .contentTransition(.opacity)

            Group {
                switch middle {
                case .none: EmptyView()
                case .pair(let first, let second):
                    VStack(spacing: 0) {
                        Text(first).monospacedDigit().modifier(Headline(height: height)).frame(height: height)
                        Text(second).modifier(Headline(height: height)).frame(height: height)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(.secondary)
                    .id(second)
                case .proof(let signed):
                    Proof(signed: signed, height: height, counts: !reduceMotion && phase == .running && !session.isFrozen)
                        .foregroundStyle(phase.isLive ? .primary : .secondary)
                case .message(let text, let strong):
                    Text(text)
                        .font(strong ? .title3.weight(.semibold) : .body)
                        .foregroundStyle(strong ? .primary : .secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }
            }
            .transition(.opacity.animation(.easeOut(duration: 0.16)))

            if showsFoot, let foot {
                Button(action: showSteps) {
                    HStack(spacing: 7) {
                        Text(foot).monospacedDigit().contentTransition(.numericText())
                    }
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    // The words are centred on their own. The arrow doesn't count.
                    .overlay(alignment: .trailing) {
                        Image(systemName: "chevron.forward")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .alignmentGuide(.trailing) { d in d[.leading] - 6 }
                    }
                    .padding(.horizontal, 24)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id(footKind)
                .transition(.opacity.animation(.easeOut(duration: 0.2)))
                .padding(.top, footTop(middle, height))
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(perform: showSteps)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityValue(spokenValue)
        .accessibilityAddTraits([.isButton, .updatesFrequently])
        .accessibilityHint("Shows every step with its time")
        .accessibilityAction(.default, showSteps)
    }

    /// The last line stays where it is whatever the two above it hold.
    private func footTop(_ middle: Middle, _ height: CGFloat) -> CGFloat {
        switch middle {
        case .none: height * 2 + 6
        case .pair, .proof: 6
        case .message: 10
        }
    }

    private func isMessage(_ m: Middle) -> Bool { if case .message = m { true } else { false } }

    // MARK: What it says

    private var title: String {
        switch phase {
        case .done: "\(session.appName) is ready"
        case .failed: session.failure?.title ?? "Something went wrong"
        default: session.appName
        }
    }

    private var middle: Middle {
        switch phase {
        case .failed: return session.failureText.map { .message($0, strong: false) } ?? .none
        case .done:
            // What FastSign left out of the app matters more than how fast it was.
            if !session.notes.isEmpty { return .message(session.notes.joined(separator: " "), strong: false) }
        default: break
        }
        if session.stage.isWaitingForClose { return .message(InstallCopy.close(session.appName), strong: true) }
        if session.stage == .waitingForIOS { return .message(InstallCopy.queued, strong: false) }
        if let signed = session.signed { return .proof(signed) }
        guard phase.isLive else { return .none }
        if session.isSigning, saysSigning || session.isClassic {
            if session.stage == .verifying { return .pair("Checking", "the signature") }
            return .pair("Signing", "on this \(Device.name)")
        }
        switch session.stage {
        case .downloading(let received, let total):
            if let total, total > 0 { return .pair(Fmt.part(session.isSigning ? total : received, of: total), "downloaded") }
            if received > 0 { return .pair(Fmt.size(received), "downloaded") }
            return .pair("Getting ready", "")
        case .preparing, .signing, .verifying, .openingPrompt, .waitingForApproval:
            // It's all downloaded but not signed yet. Keep the number there, don't flash something for a split second.
            if let total = session.downloadTotal, session.downloaded { return .pair(Fmt.part(total, of: total), "downloaded") }
            return .pair("Getting ready", "")
        case .queued: return .pair("Getting ready", "")
        default: return .none
        }
    }

    private var footKind: String {
        switch session.stage {
        case .waitingForApproval, .waitingForIOS: session.statusLabel
        case .installing, .waitingForClose: "installing"
        default: "build"
        }
    }

    /// The small line at the bottom: which build, then what iOS is doing.
    private var foot: String? {
        guard phase.isLive else {
            guard phase == .done, !session.notes.isEmpty, let signed = session.signed else { return nil }
            return SigningCopy.files(signed.files) + " " + SigningCopy.time(signed.seconds)
        }
        switch session.stage {
        case .waitingForApproval, .waitingForIOS: return session.statusLabel
        case .installing, .waitingForClose: return session.statusValue.isEmpty ? session.statusLabel : session.statusLabel + "  " + session.statusValue
        default:
            let build = session.request.subtitle ?? session.request.version
            return build.isEmpty ? session.statusLabel : build
        }
    }

    // MARK: VoiceOver

    private var spoken: String {
        switch middle {
        case .none: return title
        case .pair(_, let second): return second.isEmpty ? title : "\(title), \(session.statusLabel)"
        case .proof(let s): return "\(title), \(SigningCopy.files(s.files)) \(SigningCopy.time(s.seconds))"
        case .message(let text, _): return "\(title), \(text)"
        }
    }

    private var spokenValue: String {
        guard phase.isLive else { return "" }
        switch session.stage {
        case .downloading(let received, let total?) where total > 0: return "\(Int(Double(received) / Double(total) * 100)) percent"
        case .installing(let share?): return "\(session.statusLabel), \(Int(share * 100)) percent"
        case .waitingForApproval, .waitingForIOS: return session.statusLabel
        default: return ""
        }
    }

    private struct Headline: ViewModifier {
        let height: CGFloat
        func body(content: Content) -> some View {
            content
                .font(.system(size: height * 0.85, weight: .bold))
                .tracking(-0.6)
                .multilineTextAlignment(.center)
        }
    }

    /// "12,456 files signed / in 0.8 seconds". Counts up while the wave comes back. The width never changes.
    private struct Proof: View {
        let signed: InstallSession.Signed
        let height: CGFloat
        let counts: Bool
        @ViewState private var began: Date?
        @ViewState private var landed = false
        private static let run = 0.45

        var body: some View {
            Group {
                if counts, !landed {
                    TimelineView(.animation) { timeline in
                        let t = began.map { min(1, max(0, timeline.date.timeIntervalSince($0) / Self.run)) } ?? 0
                        lines(1 - pow(1 - t, 3))
                    }
                } else {
                    lines(1)
                }
            }
            .task {
                began = Date()
                try? await Task.sleep(for: .seconds(Self.run + 0.02))
                landed = true
            }
        }

        private func lines(_ share: Double) -> some View {
            let files = signed.files > 1 ? Fmt.count(max(2, Int((Double(signed.files) * share).rounded()))) : Fmt.count(signed.files)
            let time = share < 1 ? SigningCopy.figure(signed.seconds * share, like: signed.seconds) : SigningCopy.figure(signed.seconds)
            return VStack(spacing: 0) {
                row(SigningCopy.files(signed.files), Fmt.count(signed.files), files)
                row(SigningCopy.time(signed.seconds), SigningCopy.figure(signed.seconds), time)
            }
        }

        /// Swaps `last` for `now`, with invisible digits in front, so nothing moves while it counts.
        private func row(_ text: String, _ last: String, _ now: String) -> some View {
            var line = AttributedString(text)
            if let range = line.range(of: last) {
                var unseen = AttributedString(String(last.prefix(max(0, last.count - now.count))))
                unseen.foregroundColor = .clear
                line.replaceSubrange(range, with: unseen + AttributedString(now))
            }
            return Text(line)
                .monospacedDigit()
                .modifier(Headline(height: height))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(height: height)
        }
    }
}

extension InstallSession {
    /// A lens, held still.
    var isFrozen: Bool {
        #if DEBUG
        frozenWave != nil
        #else
        false
        #endif
    }
}
