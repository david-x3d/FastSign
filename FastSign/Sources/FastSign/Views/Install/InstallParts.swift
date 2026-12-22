import SwiftUI
import UIKit

// What both install screens share: the state, the wording, the buttons and the list of steps.

/// The screen this install was given when it started.
struct InstallScreen: View {
    let session: InstallSession

    var body: some View {
        if session.usesSigningScreen { SigningScreen(session: session) } else { InstallSheet(session: session) }
    }
}

// MARK: - Phase

enum InstallPhase: Equatable {
    case running, waiting, done, failed
    /// Still going: Hide instead of Close.
    var isLive: Bool { self == .running || self == .waiting }
}

extension InstallSession {
    var phase: InstallPhase {
        if isDone { return .done }
        if failure != nil { return .failed }
        if stage == .waitingForApproval { return .waiting }
        return .running
    }

    /// What Copy Log puts on the clipboard: the engine's report, short enough for one chat message.
    var fullLog: String { report?() ?? logText }

    /// The name this install shows on the Home Screen.
    var appName: String { request.options.displayName ?? request.title }

    /// What went wrong in one sentence, plus the fix when it isn't just "Try Again" (that's the button).
    var failureText: String? {
        guard let failure else { return nil }
        guard let action = failure.action, action.caseInsensitiveCompare("Try Again") != .orderedSame else { return failure.reason }
        let fix = action.prefix(1).uppercased() + action.dropFirst()
        return failure.reason + " " + fix + (fix.hasSuffix(".") ? "" : ".")
    }
}

/// Wording both install screens use.
enum InstallCopy {
    /// Said while FastSign updates itself, because it really does close at the end.
    static let selfUpdate = "FastSign will close to finish the update."
    static let leave = "You can leave FastSign. It keeps going and tells you when it's ready."
    static let firstInstall = "\u{201C}fastsign.dev\u{201D} is FastSign handing the app to iOS."
    static let queued = "Other apps are updating. This will start when they're done."
    static func close(_ name: String) -> String { "Close \(name) in the app switcher to finish updating" }
}

@MainActor
enum WindowInsets {
    static var window: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
    }
    static var top: CGFloat { window?.safeAreaInsets.top ?? 0 }
}

// MARK: - Buttons

/// The install screen's buttons: one height and one width for every button in the stack.
struct InstallButton: View {
    let title: String
    let prominent: Bool
    var fill: Color = Theme.lime
    let action: () -> Void

    var body: some View {
        let label = Text(title)
            .font(.headline)
            .lineLimit(1)
            .contentTransition(.opacity)
        if #available(iOS 26, *) {
            if prominent {
                Button(action: action) {
                    label.foregroundStyle(Color.black).frame(maxWidth: .infinity, minHeight: InstallButton.labelHeight)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(fill)
            } else {
                Button(action: action) {
                    label.frame(maxWidth: .infinity, minHeight: InstallButton.labelHeight)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            }
        } else {
            Button(action: action) {
                label.frame(maxWidth: .infinity, minHeight: InstallButton.height).contentShape(Capsule())
            }
            .buttonStyle(FlatCapsuleStyle(prominent: prominent, fill: fill))
        }
    }

    nonisolated static let height: CGFloat = 52
    /// Label height inside the system glass button so the whole capsule measures 52 on device.
    static let labelHeight: CGFloat = 22
}

private struct FlatCapsuleStyle: ButtonStyle {
    let prominent: Bool
    let fill: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Color.black : Color.primary)
            .background(Capsule().fill(prominent ? fill : Theme.raised))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Theme.snappy, value: configuration.isPressed)
    }
}

// MARK: - Numbers

/// Plex Mono for the digits only; words and units stay SF ("88 of 146 MB", "3.8 s"), so a unit never floats
/// a mono space away from its number.
struct NumberText: View {
    let string: String
    let style: Font.TextStyle

    init(_ string: String, style: Font.TextStyle = .body) {
        self.string = string
        self.style = style
    }

    var body: some View {
        var text = AttributedString()
        for run in Self.runs(string) {
            var piece = AttributedString(run.text)
            piece.font = run.number ? Mono.font(style) : .system(style)
            text += piece
        }
        return Text(text)
    }

    /// Splits "88 of 146 MB" into number and word runs. A dot or comma counts as part of a number only between
    /// digits; a trailing % stays with its number.
    static func runs(_ string: String) -> [(text: String, number: Bool)] {
        var runs: [(text: String, number: Bool)] = []
        let chars = Array(string)
        for (i, char) in chars.enumerated() {
            let prevDigit = i > 0 && chars[i - 1].isNumber
            let nextDigit = i + 1 < chars.count && chars[i + 1].isNumber
            let isNumber = char.isNumber || ((char == "." || char == ",") && prevDigit && nextDigit)
                || (char == "%" && prevDigit)
            if let last = runs.last, last.number == isNumber {
                runs[runs.count - 1].text.append(char)
            } else {
                runs.append((String(char), isNumber))
            }
        }
        return runs
    }
}

// MARK: - Steps sheet

struct InstallStepsSheet: View {
    let session: InstallSession
    @Environment(\.dismiss) private var dismiss
    @ViewState private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(session.detailSteps, id: \.self) { step in
                        StepRow(mark: mark(for: step),
                                label: session.detailLabel(step),
                                value: session.detailValue(step),
                                dimmed: session.detailState(step) == .waiting)
                    }
                }
                if session.endedAt != nil {
                    Section {
                        StepRow(mark: nil, label: "Total", value: Fmt.seconds(session.elapsed), dimmed: false)
                    }
                }
            }
            .environment(\.defaultMinListRowHeight, 52)
            .scrollContentBackground(.hidden)
            .background(Theme.canvas)
            .navigationTitle("Steps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { CloseButton { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(copied ? "Copied" : "Copy Log") {
                        UIPasteboard.general.string = session.fullLog
                        copied = true
                    }
                    .sensoryFeedback(.success, trigger: copied)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func mark(for step: InstallSession.DetailStep) -> StepRow.Mark? {
        switch session.detailState(step) {
        case .done: .done
        case .active: .active
        case .failed: .failed
        case .waiting: nil
        }
    }
}

private struct StepRow: View {
    enum Mark { case done, active, failed }
    let mark: Mark?
    let label: String
    let value: String
    let dimmed: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                switch mark {
                case .done:
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.limeText)
                case .active:
                    ProgressView().controlSize(.small)
                case .failed:
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.failure)
                case nil:
                    EmptyView()
                }
            }
            .frame(width: 22)
            Text(label)
                .font(.body)
                .foregroundStyle(dimmed ? .tertiary : .primary)
                .lineLimit(1)
            Spacer(minLength: 12)
            NumberText(value)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }
}
