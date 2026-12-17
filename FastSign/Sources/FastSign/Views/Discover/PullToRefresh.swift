import SwiftUI

/// Discover's pull to refresh. iOS 26 hangs the system refresh control off the navigation bar, which Discover hides,
/// so its spinner never shows. Pull from the top and a ring draws in the gap; let go past the line and the page
/// settles a little open, with the ring spinning in the gap while FastSign checks, then saying what it found before
/// the page closes. A pull only counts when the touch began with the page at its top, so the bounce after a fling
/// never refreshes.
@MainActor
@Observable
final class PullState {
    enum Stage: Equatable { case idle, refreshing, done(RefreshNote) }

    /// How far past the top counts as a pull.
    static let threshold: CGFloat = 60
    /// How far the page stays open while checking.
    static let held: CGFloat = 64

    /// The gap above the page's content, every frame of a pull: only the indicator reads it, so the page itself
    /// never re-renders mid-pull.
    var gap: CGFloat = 0
    /// How far the page sits from its top, unclamped: negative once scrolled down. Read when a touch begins.
    @ObservationIgnored var offset: CGFloat = 0
    /// The current touch began with the page at its top.
    var fromTop = false
    var dragging = false
    var stage: Stage = .idle
    /// Extra room at the top of the page while a check runs.
    var hold: CGFloat = 0

    var progress: CGFloat { min(max(gap / Self.threshold, 0), 1) }
    var armed: Bool { dragging && fromTop && gap >= Self.threshold }
}

/// One pull's outcome. A fresh id each time, so pulling twice in a row shows (and feels) twice.
struct RefreshNote: Equatable, Identifiable {
    let id = UUID()
    let result: CatalogueStore.RefreshResult
}

extension View {
    /// Goes on the ScrollView.
    func pullToRefresh(_ state: PullState, action: @escaping () async -> CatalogueStore.RefreshResult) -> some View {
        modifier(PullToRefresh(state: state, action: action))
    }
}

private struct PullToRefresh: ViewModifier {
    let state: PullState
    let action: () async -> CatalogueStore.RefreshResult

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .contentMargins(.top, state.hold, for: .scrollContent)
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    -(geometry.contentOffset.y + geometry.contentInsets.top)
                } action: { _, pulled in
                    state.offset = pulled
                    state.gap = max(0, pulled + state.hold)
                }
                #if DEBUG
                .onScrollGeometryChange(for: String.self) { g in
                    "off \(Int(g.contentOffset.y)) inset \(Int(g.contentInsets.top))"
                } action: { _, line in FSLog.engine.notice("ptrgeo: \(line, privacy: .public) hold \(Int(state.hold)) gap \(Int(state.gap))") }
                .onChange(of: state.stage) { _, st in FSLog.engine.notice("ptrgeo: stage \(String(describing: st).prefix(12), privacy: .public)") }
                #endif
                .onScrollPhaseChange { old, new in
                    if new == .interacting, old != .interacting { state.fromTop = state.offset > -4 }
                    if old == .interacting, new != .interacting, state.armed, state.stage == .idle { start() }
                    state.dragging = new == .interacting
                }
                .overlay(alignment: .top) { PullIndicator(state: state).allowsHitTesting(false) }
                .accessibilityAction(named: "Refresh") { if state.stage == .idle { start() } }
        } else {
            content.refreshable { _ = await action() }
        }
    }

    /// DEBUG: `-FSPullSlow YES` holds each stage for seconds, long enough to screenshot.
    private var slow: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "FSPullSlow")
        #else
        false
        #endif
    }

    private func start() {
        guard state.stage == .idle else { return }
        // Not animated: a bigger inset doesn't move the page, it only gives iOS's bounce a new place to settle.
        state.hold = PullState.held
        state.stage = .refreshing
        Task { await run() }
    }

    private func run() async {
        let result = await action()
        if slow { try? await Task.sleep(for: .seconds(6)) }
        let note = RefreshNote(result: result)
        withAnimation(Theme.snappy) { state.stage = .done(note) }
        try? await Task.sleep(for: .seconds(slow ? 8 : result == .failed ? 2.2 : 1.2))
        guard state.stage == .done(note) else { return }
        await close()
        guard state.stage == .done(note) else { return }
        state.stage = .idle
    }

    /// Winds the held room away a frame at a time. SwiftUI doesn't animate scroll insets, so removing it in one go
    /// snaps the page shut; shrinking it brings the page home along an ease-out curve.
    private func close() async {
        let start = ContinuousClock.now
        let duration = 0.45
        while true {
            let t = min((ContinuousClock.now - start) / .seconds(duration), 1)
            state.hold = PullState.held * pow(1 - t, 3)
            if t >= 1 { return }
            try? await Task.sleep(for: .milliseconds(8))
        }
    }
}

/// What sits in the gap a pull opens, centred in it: a ring drawing as you pull (the arrow flipping past the line),
/// spinning while FastSign checks, then what it found.
private struct PullIndicator: View {
    let state: PullState

    private var note: RefreshNote? {
        if case .done(let note) = state.stage { return note }
        return nil
    }

    var body: some View {
        let pulling = state.stage == .idle
        let opacity = pulling
            ? (state.dragging && state.fromTop ? min(max((state.gap - 16) / 36, 0), 1) : 0)
            : min(max((state.gap - 12) / 32, 0), 1)
        Group {
            if let note {
                HStack(spacing: 8) {
                    Image(systemName: Self.symbol(note.result))
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(note.result == .failed ? Theme.caution : .primary)
                    Text(Self.text(note.result))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.horizontal, 16)
                .frame(height: 40)
                .glassCapsule(interactive: false)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else {
                ring
                    .frame(width: 40, height: 40)
                    .glassCircle(interactive: false)
                    .scaleEffect(pulling ? 0.6 + 0.4 * state.progress : 1)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .opacity(opacity)
        .animation(.easeOut(duration: 0.15), value: state.dragging)
        .offset(y: state.gap / 2 - 20)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityHidden(note == nil)
        .sensoryFeedback(trigger: state.armed) { was, now in now && !was ? .impact(weight: .light) : nil }
        .sensoryFeedback(trigger: state.stage) { _, stage in
            guard case .done(let note) = stage else { return nil }
            return note.result == .failed ? .warning : .success
        }
    }

    @ViewBuilder private var ring: some View {
        if state.stage == .refreshing {
            TimelineView(.animation) { context in
                let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
                ZStack {
                    Circle().stroke(.primary.opacity(0.14), lineWidth: 2.25)
                    Circle()
                        .trim(from: 0, to: 0.3)
                        .stroke(.primary, style: StrokeStyle(lineWidth: 2.25, lineCap: .round))
                        .rotationEffect(.degrees(-90 + turn * 360))
                }
                .frame(width: 22, height: 22)
            }
        } else {
            ZStack {
                Circle().stroke(.primary.opacity(0.14), lineWidth: 2.25)
                Circle()
                    .trim(from: 0, to: state.progress)
                    .stroke(.primary, style: StrokeStyle(lineWidth: 2.25, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "arrow.down")
                    .font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(state.armed ? 180 : 0))
                    .animation(Theme.snappy, value: state.armed)
            }
            .frame(width: 22, height: 22)
        }
    }

    static func symbol(_ result: CatalogueStore.RefreshResult) -> String {
        switch result {
        case .upToDate: "checkmark"
        case .added: "arrow.down"
        case .failed: "wifi.exclamationmark"
        }
    }

    static func text(_ result: CatalogueStore.RefreshResult) -> String {
        switch result {
        case .upToDate: "Up to date"
        case .added(let count): count == 1 ? "1 new build" : "\(count.formatted()) new builds"
        case .failed: "Couldn't check for new apps"
        }
    }
}
