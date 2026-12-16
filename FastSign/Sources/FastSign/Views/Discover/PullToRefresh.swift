import SwiftUI

/// Discover's pull to refresh. The system control's spinner disappears into the dark header, so FastSign draws its
/// own in the install screen's ring language: a glass circle fades in above the title and its ring draws as you
/// pull; past the line the arrow flips (with a tick); let go and the page rests lower while the ring spins; then the
/// circle stretches into a capsule saying what it found, and the page springs back up over it.
@MainActor
@Observable
final class PullState {
    enum Stage: Equatable { case idle, refreshing, done(RefreshNote) }

    /// How far past the top counts as a pull.
    static let threshold: CGFloat = 78
    /// The room the page leaves above its title while refreshing and while the result shows.
    static let rest: CGFloat = 60

    /// Changes every frame of a pull: only the indicator reads it, so the page itself never re-renders mid-pull.
    var pull: CGFloat = 0 {
        didSet {
            if settling, pull < 1 { settling = false }
            let now = pull >= Self.threshold && !settling
            if armed != now { armed = now }
        }
    }
    /// How far the page sits from its resting top, unclamped: negative once scrolled down.
    var offset: CGFloat = 0
    private(set) var armed = false
    var stage: Stage = .idle
    /// The result has gone and the page is sliding back up: the indicator stays hidden until it's home, so the
    /// slide never shows a half-drawn ring or re-arms.
    private(set) var settling = false

    func settle() {
        settling = pull > 0 || offset > -1
        stage = .idle
    }

    var progress: CGFloat { min(max(pull / Self.threshold, 0), 1) }
    /// Held as a scroll content margin, not a spacer: a margin moves where the page rests without moving the
    /// content under the finger, so letting go never jumps.
    var gap: CGFloat { stage == .idle ? 0 : Self.rest }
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
                    .contentMargins(.top, state.gap, for: .scrollContent)
                    .onScrollGeometryChange(for: CGFloat.self) { geometry in
                        -(geometry.contentOffset.y + geometry.contentInsets.top)
                    } action: { _, pulled in
                        state.offset = pulled
                        state.pull = max(0, pulled)
                    }
                    .onScrollPhaseChange { old, new in
                        if old == .interacting, new != .interacting, state.armed, state.stage == .idle, !state.settling { start() }
                    }
                    .accessibilityAction(named: "Refresh") { if state.stage == .idle { start() } }
            } else {
                // iOS 17 has no scroll geometry: the system control pulls, then the result shows the same way.
                content
                    .contentMargins(.top, state.gap, for: .scrollContent)
                    .refreshable { finish(await action()) }
            }
        }
        .overlay(alignment: .top) {
            PullIndicator(state: state)
                .allowsHitTesting(false)
        }
        .sensoryFeedback(trigger: state.stage) { _, stage in
            guard case .done(let note) = stage else { return nil }
            return note.result == .failed ? .warning : .success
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
        withAnimation(Theme.snappy) { state.stage = .refreshing }
        Task {
            let result = await action()
            if slow { try? await Task.sleep(for: .seconds(4)) }
            finish(result)
        }
    }

    private func finish(_ result: CatalogueStore.RefreshResult) {
        let note = RefreshNote(result: result)
        withAnimation(Theme.snappy) { state.stage = .done(note) }
        Task {
            try? await Task.sleep(for: .seconds(slow ? 5 : result == .failed ? 2.6 : 1.4))
            guard state.stage == .done(note) else { return }
            withAnimation(Theme.smooth) { state.settle() }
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
        case .idle: state.settling ? 0 : Double(min(max((state.pull - 16) / 36, 0), 1))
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
        .sensoryFeedback(.impact(weight: .light), trigger: state.armed) { was, now in now && !was && state.stage == .idle }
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
