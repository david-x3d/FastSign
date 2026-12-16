import SwiftUI

/// Discover's pull to refresh. The system control's spinner disappears into the dark header, so FastSign draws its
/// own in the install screen's ring language: a glass circle fades in above the title and its ring draws as you
/// pull; past the line the arrow flips (with a tick); let go and the page rests lower while the ring spins; then the
/// circle stretches into a capsule saying what it found, and the page springs back up over it.
struct PullState: Equatable {
    enum Stage: Equatable { case idle, refreshing, done(RefreshNote) }

    /// How far past the top counts as a pull.
    static let threshold: CGFloat = 78
    /// The room the page leaves above its title while refreshing and while the result shows.
    static let rest: CGFloat = 60

    var pull: CGFloat = 0
    var stage: Stage = .idle

    var progress: CGFloat { min(max(pull / Self.threshold, 0), 1) }
    var armed: Bool { pull >= Self.threshold }
    /// Goes at the top of the scroll content.
    var gap: CGFloat { stage == .idle ? 0 : Self.rest }
}

/// One pull's outcome. A fresh id each time, so pulling twice in a row shows (and feels) twice.
struct RefreshNote: Equatable, Identifiable {
    let id = UUID()
    let result: CatalogueStore.RefreshResult
}

extension View {
    /// Goes on the ScrollView; put `Color.clear.frame(height: state.gap)` first in its content.
    func pullToRefresh(_ state: Binding<PullState>, action: @escaping () async -> CatalogueStore.RefreshResult) -> some View {
        modifier(PullToRefresh(state: state, action: action))
    }
}

private struct PullToRefresh: ViewModifier {
    @Binding var state: PullState
    let action: () async -> CatalogueStore.RefreshResult

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 18, *) {
                content
                    .onScrollGeometryChange(for: CGFloat.self) { geometry in
                        -(geometry.contentOffset.y + geometry.contentInsets.top)
                    } action: { _, pulled in
                        state.pull = max(0, pulled)
                    }
                    .onScrollPhaseChange { old, new in
                        if old == .interacting, new != .interacting, state.armed, state.stage == .idle { start() }
                    }
                    .accessibilityAction(named: "Refresh") { if state.stage == .idle { start() } }
            } else {
                // iOS 17 has no scroll geometry: the system control pulls, then the result shows the same way.
                content.refreshable { finish(await action()) }
            }
        }
        .overlay(alignment: .top) {
            PullIndicator(state: state)
                .allowsHitTesting(false)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: state.armed) { was, now in now && !was && state.stage == .idle }
        .sensoryFeedback(trigger: state.stage) { _, stage in
            guard case .done(let note) = stage else { return nil }
            return note.result == .failed ? .warning : .success
        }
    }

    private func start() {
        withAnimation(Theme.snappy) { state.stage = .refreshing }
        Task { finish(await action()) }
    }

    private func finish(_ result: CatalogueStore.RefreshResult) {
        let note = RefreshNote(result: result)
        withAnimation(Theme.snappy) { state.stage = .done(note) }
        Task {
            try? await Task.sleep(for: .seconds(result == .failed ? 2.6 : 1.4))
            guard state.stage == .done(note) else { return }
            withAnimation(Theme.smooth) { state.stage = .idle }
        }
    }
}

/// The glass circle and its ring, then the capsule with the result. One glass shape throughout, so the circle
/// visibly stretches into the capsule rather than swapping for it.
private struct PullIndicator: View {
    let state: PullState

    private var note: RefreshNote? {
        if case .done(let note) = state.stage { return note }
        return nil
    }

    private var visible: Double {
        switch state.stage {
        case .idle: Double(min(max((state.pull - 16) / 36, 0), 1))
        case .refreshing, .done: 1
        }
    }

    var body: some View {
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
                ring.transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .padding(.horizontal, note == nil ? 0 : 16)
        .frame(minWidth: 40, minHeight: 40)
        .glassCapsule(interactive: false)
        .scaleEffect(state.stage == .idle ? 0.6 + 0.4 * state.progress : 1)
        .opacity(visible)
        .frame(maxWidth: .infinity)
        .frame(height: PullState.rest)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(note.map { Self.text($0.result) } ?? "")
        .accessibilityHidden(note == nil)
    }

    private var ring: some View {
        let refreshing = state.stage == .refreshing
        return TimelineView(.animation(paused: !refreshing)) { context in
            let turn = refreshing ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9 : 0
            ZStack {
                Circle().stroke(.primary.opacity(0.14), lineWidth: 2.25)
                Circle()
                    .trim(from: 0, to: refreshing ? 0.3 : state.progress)
                    .stroke(.primary, style: StrokeStyle(lineWidth: 2.25, lineCap: .round))
                    .rotationEffect(.degrees(-90 + turn * 360))
                Image(systemName: "arrow.down")
                    .font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(state.armed ? 180 : 0))
                    .opacity(refreshing ? 0 : 1)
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
