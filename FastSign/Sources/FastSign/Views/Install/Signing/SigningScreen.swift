import SwiftUI
import UIKit

/// The full-screen install surface for apps Burrow signs: the app as a field of points that signing lifts into its icon,
/// and one sentence under it that says how that went. docs/INSTALL-SPEC.md, "The signing screen".
struct SigningScreen: View {
    @Environment(AppModel.self) private var model
    let session: InstallSession
    @ViewState private var showSteps = false

    var body: some View {
        let phase = session.phase
        NavigationStack {
            SigningView(session: session, showSteps: $showSteps)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if phase.isLive {
                            CloseButton(systemImage: "chevron.down", label: "Hide") { model.showInstallSheet = false }
                        } else {
                            CloseButton { model.dismissSession() }
                        }
                    }
                    if phase.isLive, session.canCancel {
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

// MARK: - Metrics

/// Where everything goes, from the space there is. Apple centres its prompt in the window, which on iPad isn't the middle
/// of our sheet, so the prompt's place comes from the window.
struct SigningMetrics {
    let size: CGSize
    /// The toolbar row's bottom edge, and the room under the buttons.
    let top: CGFloat, bottom: CGFloat
    /// The middle of Apple's prompt, in this view.
    let prompt: CGFloat

    static let boardSide: CGFloat = 284
    /// The smallest iPhones have no room to spare.
    private var tight: Bool { size.height < 700 }
    /// Apple's prompt reaches this far from its middle: 96 with a four-line title, 74 with the usual two.
    var keepOut: CGFloat { tight ? 84 : 96 }
    var buttonGap: CGFloat { tight ? 8 : 16 }
    /// The picture reaches this far above and below the glass's middle, for a side of 1.
    private static let above: CGFloat = 0.617, below: CGFloat = 0.45

    /// Height of one line of the sentence at the standard text size.
    var line: CGFloat { size.height >= 900 ? 40 : size.height >= 780 ? 38 : 34 }
    var wordsTop: CGFloat { prompt + keepOut + 12 }
    var buttonsTop: CGFloat { bottom - 8 - 2 * InstallButton.height - buttonGap }

    /// Where the words start when there are two buttons under them.
    func restingTop(_ height: CGFloat) -> CGFloat {
        min(wordsTop, max(top + 96, buttonsTop - 20 - height))
    }

    func place(_ side: CGFloat, from a: CGFloat, to b: CGFloat) -> FieldScene.Place {
        let reach = Self.above + Self.below
        let side = max(72, min(side, size.width * 0.645, (b - a) / reach))
        // A little under the middle: the glass below the icon is lighter than the icon.
        return .init(side: side, y: a + Self.above * side + max(0, b - a - reach * side) * 0.62)
    }
    var board: FieldScene.Place { place(Self.boardSide, from: top + 8, to: wordsTop - 24) }
    var clear: FieldScene.Place { place(208, from: top + 4, to: prompt - keepOut - 10) }
    func home(above words: CGFloat) -> FieldScene.Place { place(236, from: top + 8, to: words - 32) }
}

// MARK: - The screen

private struct SigningView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: InstallSession
    @Binding var showSteps: Bool
    @ViewState private var promptHint = false
    @ViewState private var copied = false
    /// Nothing has moved for a while: Copy Log without waiting for a failure.
    @ViewState private var stuck = false
    /// Signing has taken long enough to say so. Most are over before the words could be read.
    @ViewState private var saysSigning = false
    @ViewState private var wordsHeight: CGFloat = 0
    @ViewState private var footnoteHeight: CGFloat = 0
    @ViewState private var opened = CACurrentMediaTime()

    var body: some View {
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            let metrics = metrics(geo)
            let phase = session.phase
            let over = phase == .done || phase == .failed
            let wordsTop = over ? metrics.restingTop(wordsHeight) : metrics.wordsTop

            ZStack(alignment: .top) {
                PaletteReader(url: session.request.iconURL, data: session.request.iconPNG) { read in
                    // The page people come from has worked it out already, so the screen needn't open grey.
                    let palette = read ?? IconStore.shared.cachedPalette(url: session.request.iconURL, data: session.request.iconPNG)
                    let tint = AppPageView.tint(palette)
                    SigningWash(tint: tint, drained: phase == .failed)
                    SigningField(url: session.request.iconURL, data: session.request.iconPNG, palette: palette,
                                 scene: scene(metrics, wordsTop: wordsTop, tint: tint), hashed: session.hashed)
                        .frame(width: metrics.size.width, height: metrics.wordsTop + 40)
                }

                // The first pass has no width yet, and a line laid out in none would be seen fading away.
                if geo.size.width > 1 { ScrollView {
                    SigningWords(session: session, saysSigning: saysSigning, line: metrics.line, showsFoot: hasFootRoom(metrics)) { showSteps = true }
                        .padding(.horizontal, Theme.margin)
                        .background { GeometryReader { g in Color.clear.preference(key: WordsHeight.self, value: g.size.height) } }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: metrics.size.width, height: max(60, wordsRoom(metrics, from: wordsTop, over: over)))
                .offset(y: wordsTop)
                .onPreferenceChange(WordsHeight.self) { height in
                    Task { @MainActor in if abs(height - wordsHeight) > 0.5 { wordsHeight = height } }
                } }

                VStack(spacing: metrics.buttonGap) {
                    buttons(phase: phase)
                }
                .padding(.horizontal, Theme.margin)
                .frame(maxWidth: 560)
                .frame(width: metrics.size.width, height: metrics.bottom - 8, alignment: .bottom)
            }
            .frame(width: metrics.size.width, height: metrics.size.height, alignment: .top)
            .animation(reduceMotion ? nil : .spring(duration: 0.5, bounce: 0.1), value: wordsTop)
            .animation(Theme.smooth, value: phase)
            .offset(x: -insets.leading, y: -insets.top)
        }
        .background(Theme.canvas.ignoresSafeArea())
        // The proof arriving, felt once.
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.7), trigger: session.signed != nil) { _, now in now }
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
        .task(id: session.isSigning) {
            guard session.isSigning, !saysSigning else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { saysSigning = true }
        }
        .onChange(of: announcement) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
        #if DEBUG
        .overlay(alignment: .bottom) { FrameReadout() }
        .overlay(alignment: .top) { PromptStandIn(shown: session.phase == .waiting) }
        #endif
    }

    private func metrics(_ geo: GeometryProxy) -> SigningMetrics {
        #if DEBUG
        if let other = SigningMetrics.lens { return other }
        #endif
        let insets = geo.safeAreaInsets
        let size = CGSize(width: geo.size.width + insets.leading + insets.trailing, height: geo.size.height + insets.top + insets.bottom)
        let window = WindowInsets.window
        let bounds = window?.bounds ?? CGRect(origin: .zero, size: size), safe = window?.safeAreaInsets ?? .zero
        let middle = (safe.top + bounds.height - safe.bottom) / 2
        return SigningMetrics(size: size, top: insets.top, bottom: size.height - insets.bottom,
                              prompt: middle - (geo.frame(in: .global).minY - insets.top))
    }

    /// The words may use everything down to whatever is under them, and scroll if that isn't enough.
    private func wordsRoom(_ m: SigningMetrics, from top: CGFloat, over: Bool) -> CGFloat {
        if over { return m.buttonsTop - 12 - top }
        if promptHint, stuck { return m.buttonsTop - 4 - top }
        let under = promptHint || stuck ? InstallButton.height : footnote != nil ? max(InstallButton.height, footnoteHeight + 8) : 0
        return m.bottom - 8 - top - under
    }

    /// With both buttons up while Apple's prompt is, the last line only says what the first button does.
    private func hasFootRoom(_ m: SigningMetrics) -> Bool {
        !(session.phase == .waiting && promptHint && stuck) || m.wordsTop + 3 * m.line + 50 < m.buttonsTop
    }

    // MARK: The picture

    private func scene(_ m: SigningMetrics, wordsTop: CGFloat, tint: Color) -> FieldScene {
        var s = FieldScene()
        let failed = session.phase == .failed
        let stage = failed ? session.lastRunningStage : session.stage
        s.place = m.board
        s.light = scheme == .light
        s.failed = failed
        s.still = reduceMotion
        s.landed = session.isDone
        if let c = UIColor(tint).cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components, c.count >= 3 {
            s.tint = SIMD3(Float(c[0]), Float(c[1]), Float(c[2]))
        }
        switch stage {
        case .queued: s.filled = session.isSigning ? 1 : 0
        case .downloading(let received, let total): s.filled = total.map { $0 > 0 ? min(1, Double(received) / Double($0)) : 0 } ?? 0
        default: s.filled = 1
        }
        switch stage {
        case .openingPrompt: s.next = m.clear
        case .waitingForApproval: s.next = m.clear; s.hurry = true
        case .installing(let share), .waitingForClose(let share):
            s.next = m.home(above: wordsTop); s.hurry = true; s.installed = share ?? 0
        case .waitingForIOS: s.next = m.home(above: wordsTop); s.hurry = true; s.installed = 0
        default: break
        }
        if session.phase == .done || failed { s.next = m.home(above: wordsTop); s.hurry = true }

        let handedOver = switch stage {
        case .installing, .waitingForIOS, .waitingForClose, .done: true
        default: false
        }
        s.opens = opened + 0.45
        s.missed = session.signed.map { $0.at < opened } ?? handedOver
        if session.signed != nil || handedOver { s.wave = .over }
        else if failed || !session.isSigning { s.wave = .resting }
        else if session.isClassic {
            // About how long each of its steps takes, from what they took on a few apps.
            let pace = Double(session.request.sizeBytes ?? session.downloadTotal ?? 100_000_000) / 1_000_000 * 0.04
            switch stage {
            case .signing(let share): s.wave = .classic(from: 0.3 + 0.25 * (share ?? 0), to: 0.7, seconds: pace)
            case .verifying: s.wave = .classic(from: 0.7, to: 0.98, seconds: pace)
            default: s.wave = .classic(from: 0.04, to: 0.3, seconds: pace)
            }
        } else { s.wave = .burrow }
        #if DEBUG
        s.frozen = session.frozenWave
        #endif
        return s
    }

    // MARK: Under the words

    /// Said once each, instead of reading every number as it changes.
    private var announcement: String? {
        switch session.phase {
        case .done: return "\(session.appName) is ready"
        case .failed: return [session.failure?.title, session.failureText].compactMap { $0 }.joined(separator: ". ")
        default: break
        }
        if session.stage.isWaitingForClose { return InstallCopy.close(session.appName) }
        if let signed = session.signed { return SigningCopy.files(signed.files) + " " + SigningCopy.time(signed.seconds) }
        return nil
    }

    private var footnote: String? {
        switch session.phase {
        case .waiting:
            // Both buttons leave no room for it between them and the sentence.
            if session.request.isSelfUpdate { return promptHint && stuck ? nil : InstallCopy.selfUpdate }
            return session.isFirstInstall && !promptHint && !stuck ? InstallCopy.firstInstall : nil
        case .running:
            if session.request.isSelfUpdate { return InstallCopy.selfUpdate }
            // Big jobs survive leaving FastSign, so say so rather than make people wait here.
            return session.mayLeaveHint && !stuck ? InstallCopy.leave : nil
        default: return nil
        }
    }

    @ViewBuilder private func buttons(phase: InstallPhase) -> some View {
        Group {
            if let footnote {
                Text(footnote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    // It shares what's under Apple's prompt with the sentence, so it can't take all of it.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .frame(maxWidth: 320, minHeight: 44)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footnoteHeight = $0 }
                    .id(footnote)
            }
            switch phase {
            case .done:
                InstallButton(title: "Open", prominent: true) {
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
                if stuck { copyLog }
            }
        }
        .transition(reduceMotion ? .opacity : .offset(y: 16).combined(with: .opacity))
    }

    private var copyLog: some View {
        InstallButton(title: copied ? "Copied" : "Copy Log", prominent: false) {
            UIPasteboard.general.string = session.fullLog
            copied = true
        }
        .sensoryFeedback(.success, trigger: copied)
    }
}

private struct WordsHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The app's colour over the top of the screen, as on its page but fuller, gone before the words. A failure drains it.
private struct SigningWash: View {
    let tint: Color
    let drained: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .top) {
            wash(tint).opacity(drained ? 0 : 1)
            wash(Color(white: 0.5), strength: 0.5).opacity(drained ? 1 : 0)
        }
        .animation(.easeInOut(duration: 0.5), value: drained)
        .animation(Theme.smooth, value: tint)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private func wash(_ tint: Color, strength: Double = 1) -> some View {
        let dark = scheme == .dark
        let colour = dark ? tint : SigningWash.pale(tint)
        return ZStack(alignment: .top) {
            LinearGradient(stops: [
                .init(color: colour.opacity((dark ? 0.29 : 0.38) * strength), location: 0),
                .init(color: colour.opacity((dark ? 0.17 : 0.26) * strength), location: 0.42),
                .init(color: colour.opacity((dark ? 0.055 : 0.08) * strength), location: 0.7),
                .init(color: colour.opacity(0), location: 1),
            ], startPoint: .top, endPoint: .bottom)
                .frame(height: 640)
            RadialGradient(stops: [
                .init(color: colour.opacity((dark ? 0.46 : 0.34) * strength), location: 0),
                .init(color: colour.opacity((dark ? 0.29 : 0.2) * strength), location: 0.4),
                .init(color: colour.opacity((dark ? 0.09 : 0.07) * strength), location: 0.75),
                .init(color: colour.opacity(0), location: 1),
            ], center: .center, startRadius: 0, endRadius: 390)
                .frame(width: 780, height: 780)
                .offset(y: -330)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }

    /// The same hue, bright and light enough to lie on white.
    private static func pale(_ tint: Color) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(tint).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: h, saturation: s * 0.55, brightness: max(b, 0.94))
    }
}

#if DEBUG
extension SigningMetrics {
    /// `-FSSize 375,667,20,0`: laid out for another screen (width, height, safe area top and bottom) in the corner of this
    /// one. The bar's buttons stay where they are.
    static var lens: SigningMetrics? {
        guard let parts = UserDefaults.standard.string(forKey: "FSSize")?.split(separator: ",").compactMap({ Double($0) }), parts.count == 4 else { return nil }
        return SigningMetrics(size: CGSize(width: parts[0], height: parts[1]), top: parts[2] + 54, bottom: parts[1] - parts[3], prompt: (parts[2] + parts[1] - parts[3]) / 2)
    }
}

/// `-FSPrompt YES`: where Apple's prompt would be, for frozen states.
private struct PromptStandIn: View {
    let shown: Bool
    var body: some View {
        if shown, UserDefaults.standard.bool(forKey: "FSPrompt") {
            GeometryReader { geo in
                let other = SigningMetrics.lens
                RoundedRectangle(cornerRadius: 36, style: .continuous)
                    .fill(.regularMaterial)
                    .frame(width: 300, height: 148)
                    .position(x: (other?.size.width ?? geo.size.width) / 2, y: other?.prompt ?? geo.size.height / 2)
            }
            .ignoresSafeArea(edges: SigningMetrics.lens == nil ? [] : .all)
        }
    }
}

/// `-FSFrames YES`: how the last wave really ran, over the bottom of the screen.
private struct FrameReadout: View {
    var body: some View {
        if UserDefaults.standard.bool(forKey: "FSFrames") {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(FieldLog.text).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            .allowsHitTesting(false)
        }
    }
}
#endif
