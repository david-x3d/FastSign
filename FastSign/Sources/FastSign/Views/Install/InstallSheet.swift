import SwiftUI
import UIKit

/// The full-screen install surface. Every size, gap and position comes from docs/INSTALL-SPEC.md through
/// `InstallMetrics`; nothing here is eyeballed.
struct InstallSheet: View {
    @Environment(AppModel.self) private var model
    let session: InstallSession
    @ViewState private var showSteps = false

    /// Library > Appearance > Install screen. DEBUG builds also take `-FSInstallStyle fullColour|ring`.
    private var style: Preferences.InstallStyle {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "FSInstallStyle"),
           let forced = Preferences.InstallStyle(rawValue: raw) {
            return forced
        }
        #endif
        return model.prefs.installStyle
    }

    var body: some View {
        let phase = session.phase
        NavigationStack {
            RingInstallView(session: session, style: style, showSteps: $showSteps)
                // System bar buttons: Liquid Glass on iOS 26, plain bar items before.
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if phase.isLive {
                            CloseButton(systemImage: "chevron.down", label: "Hide") { model.showInstallSheet = false }
                        } else {
                            CloseButton { model.dismissSession() }
                        }
                    }
                    if phase.isLive, session.beforeApproval {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Cancel") { model.cancel() }
                        }
                    }
                }
                .toolbarBackground(.hidden, for: .navigationBar)
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $showSteps) { InstallStepsSheet(session: session).padSheet() }
        }
        .statusBarHidden(false)
        #if DEBUG
        .onAppear {
            let defaults = UserDefaults.standard
            if defaults.string(forKey: "FSLens") == "install-steps" || defaults.bool(forKey: "FSSteps") { showSteps = true }
        }
        #endif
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
}

// MARK: - Metrics (INSTALL-SPEC.md "Fixed landmarks" and "Vertical rhythm")

struct InstallMetrics {
    /// Full screen size.
    let size: CGSize
    /// Content insets: top is the toolbar row's bottom edge, bottom the home indicator.
    let insets: EdgeInsets
    /// The window's own safe area top (status bar or Dynamic Island), without the toolbar.
    let windowTop: CGFloat

    static let ring: CGFloat = 224
    static let icon: CGFloat = 152
    static let stroke: CGFloat = 6
    static let button: CGFloat = 52
    static let buttonGap: CGFloat = 16
    static let margin = Theme.margin
    static let textInset: CGFloat = 32
    /// Ring, 24, title 34, 4, subtitle 22, 24, status 22.
    static let homeGroup: CGFloat = ring + 24 + 34 + 4 + 22 + 24 + 22
    /// Title, 8, status: everything under the ring while waiting.
    static let waitText: CGFloat = 24 + 34 + 8 + 22

    var contentTop: CGFloat { insets.top }
    var safeBottom: CGFloat { size.height - insets.bottom }
    /// Apple centres its alert in the window's safe area (measured on iOS 27: 418 to 566 on a 440 x 956 screen).
    var alertCentre: CGFloat { (windowTop + safeBottom) / 2 }
    var keepOutTop: CGFloat { alertCentre - 96 }
    var keepOutBottom: CGFloat { alertCentre + 96 }
    var buttonBottom: CGFloat { safeBottom - 8 }
    var stackTop: CGFloat { buttonBottom - 2 * Self.button - Self.buttonGap }

    var homeScale: CGFloat {
        min(1, max(0.5, (stackTop - contentTop - 32) / Self.homeGroup))
    }
    var homeCentre: CGFloat {
        let s = homeScale
        return round8((contentTop + stackTop) / 2 - Self.homeGroup * s / 2 + Self.ring * s / 2)
    }

    var waitScale: CGFloat {
        let room = keepOutTop - 16 - (contentTop + 8) - Self.waitText
        return min(0.75, max(0.5, room / Self.ring))
    }
    var waitCentre: CGFloat {
        round8(keepOutTop - 16 - Self.waitText - Self.ring * waitScale / 2)
    }

    var textWidth: CGFloat { size.width - 2 * Self.textInset }

    private func round8(_ v: CGFloat) -> CGFloat { (v / 8).rounded() * 8 }
}

@MainActor
private enum WindowInsets {
    static var top: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        return window?.safeAreaInsets.top ?? 0
    }
}

// MARK: - Install view

private struct RingInstallView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let session: InstallSession
    let style: Preferences.InstallStyle
    @Binding var showSteps: Bool
    @ViewState private var promptHint = false
    @ViewState private var copied = false
    /// Nothing has moved for a while: Copy Log without waiting for a failure.
    @ViewState private var stuck = false

    /// Full colour puts the app's colour behind everything, so lime never appears on it: the ring and Open turn
    /// white. A failure drains the field to graphite, where lime is fine again.
    private var fullColour: Bool { style == .fullColour }

    var body: some View {
        GeometryReader { geo in
            let ins = geo.safeAreaInsets
            let screen = CGSize(width: geo.size.width + ins.leading + ins.trailing,
                                height: geo.size.height + ins.top + ins.bottom)
            let top = WindowInsets.top
            let metrics = InstallMetrics(size: screen, insets: ins, windowTop: top > 0 ? top : max(0, ins.top - 44))
            let phase = session.phase
            let waiting = phase == .waiting
            let scale = waiting ? metrics.waitScale : metrics.homeScale
            let centre = waiting ? metrics.waitCentre : metrics.homeCentre

            ZStack(alignment: .top) {
                PaletteReader(url: session.request.iconURL, data: session.request.iconPNG) { palette in
                    if fullColour {
                        ColourField(palette: palette, drained: phase == .failed)
                    } else {
                        HeroGlow(palette: palette, centre: CGPoint(x: screen.width / 2, y: centre), size: screen)
                            .opacity(phase == .failed ? 0 : 1)
                    }
                }

                hero(scale: scale, waiting: waiting, phase: phase, width: metrics.textWidth)
                    .offset(y: centre - InstallMetrics.ring * scale / 2)

                if waiting, session.isFirstInstall || session.request.isSelfUpdate {
                    Text(session.request.isSelfUpdate ? Self.selfUpdateLine : "\u{201C}fastsign.dev\u{201D} is FastSign handing the app to iOS.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                        .fixedSize(horizontal: false, vertical: true)
                        .offset(y: metrics.keepOutBottom + 24)
                        .transition(.opacity.animation(.easeOut(duration: 0.3).delay(0.3)))
                }

                buttons(phase: phase)
                    .padding(.horizontal, InstallMetrics.margin)
                    .frame(width: screen.width, height: screen.height - ins.bottom - 8, alignment: .bottom)
            }
            .frame(width: screen.width, height: screen.height, alignment: .top)
            .animation(.smooth(duration: 0.55), value: waiting)
            .animation(Theme.smooth, value: phase)
            .offset(x: -ins.leading, y: -ins.top)
        }
        .background(Theme.canvas.ignoresSafeArea())
        // White type on the colour field in either appearance.
        .environment(\.colorScheme, fullColour ? .dark : scheme)
        .task(id: session.phase == .waiting) {
            // iOS 27 can't tell us if the alert was dismissed, so offer it again after a beat.
            promptHint = false
            guard session.phase == .waiting else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            withAnimation(Theme.smooth) { promptHint = true }
        }
        .task(id: session.stage) {
            if stuck { withAnimation(Theme.smooth) { stuck = false } }
            copied = false
            guard session.isRunning else { return }
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            withAnimation(Theme.smooth) { stuck = true }
        }
    }

    // MARK: Hero

    private func hero(scale: CGFloat, waiting: Bool, phase: InstallPhase, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ring
                .frame(width: InstallMetrics.ring, height: InstallMetrics.ring)
                .scaleEffect(scale)
                .frame(width: InstallMetrics.ring * scale, height: InstallMetrics.ring * scale)

            Text(title(phase))
                .font(.title.bold())
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .contentTransition(.opacity)
                .padding(.top, 24)

            if phase == .running, session.stage.isWaitingForClose {
                Text("Close \(title(phase)) in the app switcher to finish updating")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            } else if phase == .running, session.stage == .waitingForIOS {
                Text("Other apps are updating. This will start when they're done.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            } else if !waiting, let sub = subtitle(phase) {
                Text(sub)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(phase == .running ? 3 : 6)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .padding(.top, 4)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            }

            // Done and failed say it in the title: no extra line. The step list stays a tap on the hero away.
            if phase != .done && phase != .failed {
                statusLine
                    .padding(.top, waiting ? 8 : 24)
                    .transition(.opacity)
            }
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .onTapGesture { if phase == .done || phase == .failed { showSteps = true } }
        .accessibilityAction(named: "Show steps") { showSteps = true }
    }

    private var ring: some View {
        let failed = session.phase == .failed
        return ZStack {
            HeroRing(progress: session.progress,
                     arc: failed ? Color.primary.opacity(0.28)
                         : fullColour ? Color.white : (scheme == .dark ? Theme.lime : Theme.limeText),
                     track: Color.primary.opacity(fullColour ? 0.2 : 0.1),
                     lineWidth: InstallMetrics.stroke)
            AppIcon(url: session.request.iconURL, data: session.request.iconPNG, size: InstallMetrics.icon)
                .saturation(failed ? 0 : 1)
                .opacity(failed ? 0.55 : 1)
                .animation(.easeOut(duration: 0.4), value: failed)
                .keyframeAnimator(initialValue: CGFloat(1), trigger: session.isDone) { content, scale in
                    content.scaleEffect(scale)
                } keyframes: { _ in
                    SpringKeyframe(1.05, duration: 0.2, spring: .snappy)
                    SpringKeyframe(1, duration: 0.35, spring: .bouncy)
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Int((session.progress * 100).rounded(.down))) percent")
    }

    private func title(_ phase: InstallPhase) -> String {
        let name = session.request.options.displayName ?? session.request.title
        switch phase {
        case .done: return "\(name) is ready"
        case .failed: return session.failure?.title ?? "Something went wrong"
        default: return name
        }
    }

    private func subtitle(_ phase: InstallPhase) -> String? {
        if phase == .failed, let failure = session.failure {
            // One sentence, plus the fix when it isn't just "Try Again" (that's the button).
            guard let action = failure.action, action.caseInsensitiveCompare("Try Again") != .orderedSame else {
                return failure.reason
            }
            let fix = action.prefix(1).uppercased() + action.dropFirst()
            return failure.reason + " " + fix + (fix.hasSuffix(".") ? "" : ".")
        }
        // What FastSign left out (encrypted extensions) replaces the build line once the app is in.
        if phase == .done, !session.notes.isEmpty { return session.notes.joined(separator: " ") }
        return session.request.subtitle ?? session.request.version
    }

    /// The one live line. Tapping it opens the full step list.
    private var statusLine: some View {
        Button { showSteps = true } label: {
            HStack(spacing: 0) {
                Text(session.statusLabel)
                    .font(.body)
                    .foregroundStyle(.primary)
                let value = session.statusValue
                if !value.isEmpty {
                    NumberText(value)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .padding(.leading, 8)
                }
            }
            .fixedSize()
            // A new step replaces the whole line (a blur, never two centred lines overlapping); numbers inside a
            // step roll in place.
            .id(session.statusLabel)
            .transition(.blurReplace)
            // The words sit on the centre line; the chevron hangs off the end so it doesn't pull them left.
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .alignmentGuide(.trailing) { d in d[.leading] - 6 }
            }
            .lineLimit(1)
            .frame(minHeight: 44)
            .padding(.horizontal, 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(height: 22)
        .accessibilityHint("Shows every step with its time")
    }

    // MARK: Buttons (same width, same height)

    /// Said while FastSign updates itself, because it really does close at the end.
    static let selfUpdateLine = "FastSign will close to finish the update."

    static let leaveHint = "You can leave FastSign. It keeps going and tells you when it's ready."

    @ViewBuilder private func buttons(phase: InstallPhase) -> some View {
        VStack(spacing: InstallMetrics.buttonGap) {
            Group {
                switch phase {
                case .done:
                    InstallButton(title: "Open", prominent: true, fill: fullColour ? .white : Theme.lime) {
                        model.open(session.request.options.bundleID ?? session.request.bundleID)
                        model.dismissSession()
                    }
                    InstallButton(title: "Done", prominent: false) { model.dismissSession() }
                case .failed:
                    InstallButton(title: "Try Again", prominent: true) { model.retry() }
                    copyLog
                case .waiting:
                    if promptHint {
                        InstallButton(title: "Show Apple's Prompt Again", prominent: false) { model.engine.reopenPrompt() }
                    }
                    if stuck { copyLog }
                case .running:
                    if session.request.isSelfUpdate {
                        footnote(Self.selfUpdateLine)
                    } else if session.mayLeaveHint {
                        // Big jobs survive leaving FastSign, so say so rather than make people wait here.
                        footnote(Self.leaveHint)
                    }
                    if stuck { copyLog }
                }
            }
            .transition(.offset(y: 16).combined(with: .opacity))
        }
    }

    private var copyLog: some View {
        InstallButton(title: copied ? "Copied" : "Copy Log", prominent: false) {
            UIPasteboard.general.string = session.fullLog
            copied = true
        }
        .sensoryFeedback(.success, trigger: copied)
    }

    /// A quiet centred line where the buttons go while the install runs.
    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 16)
    }
}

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
                label.frame(maxWidth: .infinity, minHeight: InstallMetrics.button).contentShape(Capsule())
            }
            .buttonStyle(FlatCapsuleStyle(prominent: prominent, fill: fill))
        }
    }

    /// Label height inside the system glass button so the whole capsule measures 52 on device.
    static let labelHeight: CGFloat = 22
}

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

// MARK: - Ring

struct HeroRing: View {
    let progress: Double
    let arc: Color
    let track: Color
    let lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0, min(1, progress)))
                .stroke(arc, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(progress > 0.004 ? 1 : 0)
                .animation(Theme.smooth, value: progress)
        }
    }
}

/// Full colour style: the app's colour fills the screen, darker towards the bottom so white type and the glass
/// buttons keep their contrast. Failure drains it to graphite.
private struct ColourField: View {
    let palette: IconPalette?
    let drained: Bool

    var body: some View {
        let field = (palette ?? .neutral).dominant.field(maxBrightness: 0.6)
        let top = drained ? Color(white: 0.16) : field.color
        let bottom = drained ? Color(white: 0.06) : Color(red: field.r * 0.38, green: field.g * 0.38, blue: field.b * 0.38)
        LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.5), value: drained)
            .animation(Theme.smooth, value: palette)
            .accessibilityHidden(true)
    }
}

/// The icon colour as a soft light behind the hero, centred on the ring. Brightness is capped hard so the lime
/// arc always sits on near-black, never on the app's saturated colour.
private struct HeroGlow: View {
    let palette: IconPalette?
    let centre: CGPoint
    let size: CGSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colour = (palette ?? .neutral).dominant.field(maxBrightness: scheme == .dark ? 0.5 : 0.9).color
        let strength = scheme == .dark ? 1.0 : 0.35
        RadialGradient(stops: [
            .init(color: colour.opacity(0.42 * strength), location: 0),
            .init(color: colour.opacity(0.24 * strength), location: 0.3),
            .init(color: colour.opacity(0.08 * strength), location: 0.65),
            .init(color: .clear, location: 1),
        ], center: UnitPoint(x: centre.x / max(1, size.width), y: centre.y / max(1, size.height)),
           startRadius: 0, endRadius: 380)
            .frame(width: size.width, height: size.height)
            .animation(Theme.smooth, value: palette)
            .accessibilityHidden(true)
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
