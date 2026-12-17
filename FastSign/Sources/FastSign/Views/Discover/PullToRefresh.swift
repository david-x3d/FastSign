import SwiftUI
import UIKit

/// Discover's pull to refresh. iOS's own control does the physics (when it starts, where the page rests, the spring
/// home), so every way of pulling moves the same way; its spinner is hidden (it disappears into the dark header) and
/// FastSign draws its own in the install screen's ring language: a glass circle fades in above the title and its
/// ring draws as you pull, spins while the page rests lower, then stretches into a capsule saying what it found,
/// and the page springs home under it. Only a pull that starts with the page at its top refreshes: the bounce after
/// a fling, or a drag that began further down, never shows the ring.
@MainActor
@Observable
final class PullState {
    enum Stage: Equatable { case idle, refreshing, done(RefreshNote) }

    /// The pull the ring fills over: about where iOS starts refreshing.
    static let fill: CGFloat = 100
    /// The room above the title the indicator sits in.
    static let rest: CGFloat = 60

    /// Changes every frame of a pull: only the indicator reads it, so the page itself never re-renders mid-pull.
    var pull: CGFloat = 0
    /// How far the page sits from its top, unclamped: negative once scrolled down. Read when a touch begins.
    @ObservationIgnored var offset: CGFloat = 0
    /// The current touch began with the page at its top. iOS 17 has no scroll phases, so every pull counts there.
    var fromTop = true
    var dragging = false
    var stage: Stage = .idle

    var progress: CGFloat { min(max(pull / Self.fill, 0), 1) }
}

/// One pull's outcome. A fresh id each time, so pulling twice in a row shows (and feels) twice.
struct RefreshNote: Equatable, Identifiable {
    let id = UUID()
    let result: CatalogueStore.RefreshResult
}

extension View {
    /// Goes on the ScrollView. Put `HideSystemRefreshSpinner()` behind something inside it.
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
                        state.dragging = new == .interacting
                    }
            } else {
                content
            }
        }
        .refreshable { await refresh() }
        .overlay(alignment: .top) {
            PullIndicator(state: state)
                .allowsHitTesting(false)
        }
        .sensoryFeedback(trigger: state.stage) { _, stage in
            switch stage {
            case .refreshing: .impact(weight: .light)
            case .done(let note): note.result == .failed ? .warning : .success
            case .idle: nil
            }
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

    /// iOS holds the page lower until this returns, so the result shows in the room the hold leaves.
    private func refresh() async {
        // A drag that began scrolled down: returning straight away lets iOS carry on as a plain scroll.
        guard state.fromTop, state.stage == .idle else { return }
        withAnimation(Theme.snappy) { state.stage = .refreshing }
        let result = await action()
        if slow { try? await Task.sleep(for: .seconds(4)) }
        withAnimation(Theme.snappy) { state.stage = .done(RefreshNote(result: result)) }
        try? await Task.sleep(for: .seconds(slow ? 5 : result == .failed ? 2.2 : 1.1))
        // The capsule fades as iOS springs the page home.
        withAnimation(.easeOut(duration: 0.22)) { state.stage = .idle }
    }
}

/// Hides iOS's refresh spinner on the scroll view around it (PullIndicator draws FastSign's). iOS 17 keeps it: there
/// is no scroll geometry there to draw the ring from.
struct HideSystemRefreshSpinner: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ probe: Probe, context: Context) { probe.apply() }

    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
            // SwiftUI can attach the control after this view lands.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            apply()
        }

        func apply() {
            guard #available(iOS 18, *) else { return }
            var view = superview
            while let current = view, !(current is UIScrollView) { view = current.superview }
            guard let control = (view as? UIScrollView)?.refreshControl, control.tintColor != .clear else { return }
            control.tintColor = .clear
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
        case .idle: state.fromTop && state.dragging ? Double(min(max((state.pull - 16) / 36, 0), 1)) : 0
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
                    .opacity(refreshing ? 0 : 1)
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
