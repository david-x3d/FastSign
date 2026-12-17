import SwiftUI

/// Discover's pull to refresh. iOS 26 hangs the system refresh control off the navigation bar, which Discover hides,
/// so its spinner never shows. FastSign only watches the scroll and never moves it: the page always bounces as iOS
/// bounces it. Pull from the top and a ring draws in the gap; let go past the line and the page goes home as usual
/// while a capsule above the tab bar checks, then says what it found. A pull only counts when the touch began with
/// the page at its top, so the bounce after a fling never refreshes.
@MainActor
@Observable
final class PullState {
    enum Stage: Equatable { case idle, refreshing, done(RefreshNote) }

    /// How far past the top counts as a pull.
    static let threshold: CGFloat = 60

    /// Changes every frame of a pull: only the ring reads it, so the page itself never re-renders mid-pull.
    var pull: CGFloat = 0
    /// How far the page sits from its top, unclamped: negative once scrolled down. Read when a touch begins.
    @ObservationIgnored var offset: CGFloat = 0
    /// The current touch began with the page at its top.
    var fromTop = false
    var dragging = false
    var stage: Stage = .idle

    var progress: CGFloat { min(max(pull / Self.threshold, 0), 1) }
    var armed: Bool { dragging && fromTop && pull >= Self.threshold }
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
        Group {
            if #available(iOS 18, *) {
                content
                    .onScrollGeometryChange(for: CGFloat.self) { geometry in
                        -(geometry.contentOffset.y + geometry.contentInsets.top)
                    } action: { _, pulled in
                        state.offset = pulled
                        state.pull = max(0, pulled)
                    }
                    .onScrollPhaseChange { old, new in
                        if new == .interacting, old != .interacting { state.fromTop = state.offset > -4 }
                        if old == .interacting, new != .interacting, state.armed, state.stage == .idle { start() }
                        state.dragging = new == .interacting
                    }
                    .overlay(alignment: .top) { PullRing(state: state).allowsHitTesting(false) }
            } else {
                content.refreshable { await run() }
            }
        }
        .overlay(alignment: .bottom) { RefreshCapsule(state: state).allowsHitTesting(false) }
        .accessibilityAction(named: "Refresh") { if state.stage == .idle { start() } }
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
        Task { await run() }
    }

    private func run() async {
        guard state.stage == .idle else { return }
        withAnimation(Theme.snappy) { state.stage = .refreshing }
        let result = await action()
        if slow { try? await Task.sleep(for: .seconds(6)) }
        let note = RefreshNote(result: result)
        withAnimation(Theme.snappy) { state.stage = .done(note) }
        try? await Task.sleep(for: .seconds(slow ? 8 : result == .failed ? 2.6 : 1.6))
        guard state.stage == .done(note) else { return }
        withAnimation(Theme.smooth) { state.stage = .idle }
    }
}

/// The ring in the gap a pull opens: centred in it, drawing as you pull, the arrow flipping past the line.
private struct PullRing: View {
    let state: PullState

    var body: some View {
        let shown = state.dragging && state.fromTop && state.stage == .idle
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
        .frame(width: 40, height: 40)
        .glassCircle(interactive: false)
        .scaleEffect(0.6 + 0.4 * state.progress)
        .opacity(shown ? Double(min(max((state.pull - 16) / 36, 0), 1)) : 0)
        .animation(.easeOut(duration: 0.15), value: shown)
        .offset(y: state.pull / 2 - 20)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
        // Here rather than on the page, so only this ring re-renders as the pull changes.
        .sensoryFeedback(trigger: state.armed) { was, now in now && !was ? .impact(weight: .light) : nil }
    }
}

/// "Checking" with a spinning ring, then what the check found. Sits above the tab bar, clear of the page.
private struct RefreshCapsule: View {
    let state: PullState

    private var note: RefreshNote? {
        if case .done(let note) = state.stage { return note }
        return nil
    }

    var body: some View {
        ZStack { capsule }
            .sensoryFeedback(trigger: state.stage) { _, stage in
                guard case .done(let note) = stage else { return nil }
                return note.result == .failed ? .warning : .success
            }
    }

    @ViewBuilder private var capsule: some View {
        if state.stage != .idle {
            HStack(spacing: 8) {
                if let note {
                    Image(systemName: Self.symbol(note.result))
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(note.result == .failed ? Theme.caution : .primary)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                    Text(Self.text(note.result))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity)
                } else {
                    spinner.transition(.scale(scale: 0.4).combined(with: .opacity))
                    Text("Checking")
                        .font(.subheadline.weight(.semibold))
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 40)
            .glassCapsule(interactive: false)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .combine)
        }
    }

    private var spinner: some View {
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            ZStack {
                Circle().stroke(.primary.opacity(0.14), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: 0.3)
                    .stroke(.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90 + turn * 360))
            }
            .frame(width: 16, height: 16)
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
