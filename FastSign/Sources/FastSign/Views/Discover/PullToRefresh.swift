import SwiftUI
import UIKit

/// Discover's pull to refresh. iOS 26 hangs the system refresh control off the navigation bar, which Discover hides,
/// so its spinner never shows. Pull from the top and a ring draws in the gap; let go past the line and the page
/// settles a little open, with the ring spinning in the gap while FastSign checks, then stretching into a pill that
/// says what it found before the page closes. A pull only counts when the touch began with the page at its top, so
/// the bounce after a fling never refreshes.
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
    @ObservationIgnored let frames = FrameTicker()
    /// iOS is still bouncing the page into the held room.
    @ObservationIgnored var settling = false
    #if DEBUG
    @ObservationIgnored let trace = UserDefaults.standard.bool(forKey: "FSPullTrace")
    #endif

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
    @ViewBuilder func pullToRefresh(_ state: PullState, action: @escaping () async -> CatalogueStore.RefreshResult) -> some View {
        #if DEBUG
        if #available(iOS 18, *), UserDefaults.standard.bool(forKey: "FSNoRefresh") {
            self.onScrollGeometryChange(for: CGPoint.self) { geometry in
                state.trace ? CGPoint(x: geometry.contentInsets.top, y: geometry.contentOffset.y) : .zero
            } action: { _, sample in
                if sample.y + sample.x < 100 {
                    FSLog.engine.notice("pull inset=\(sample.x) offset=\(sample.y) hold=0 dragging=false")
                }
            }
        } else {
            modifier(PullToRefresh(state: state, action: action))
        }
        #else
        modifier(PullToRefresh(state: state, action: action))
        #endif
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
                    let previous = state.offset
                    state.offset = pulled
                    // A fling that started down the page must never animate the refresh overlay.
                    guard state.stage != .idle || (state.dragging && state.fromTop) else { return }
                    state.gap = max(0, pulled + state.hold)
                    // iOS's bounce into the held room stalls a few points short, then jumps the rest when it ends.
                    // Once it has all but stopped, take up what's left as extra room, which doesn't move the page,
                    // so there's nothing left to jump.
                    if state.settling, !state.dragging, pulled > 0 {
                        let step = previous - pulled
                        if pulled < 5, step >= 0, step < 0.5 {
                            state.hold += pulled
                            state.settling = false
                        }
                    }
                }
                #if DEBUG
                .onScrollGeometryChange(for: CGPoint.self) { geometry in
                    state.trace ? CGPoint(x: geometry.contentInsets.top, y: geometry.contentOffset.y) : .zero
                } action: { _, sample in
                    if sample.y + sample.x < 100 {
                        FSLog.engine.notice("pull inset=\(sample.x) offset=\(sample.y) hold=\(state.hold) dragging=\(state.dragging)")
                    }
                }
                #endif
                .onScrollPhaseChange { old, new, context in
                    let geometry = context.geometry
                    let gap = -(geometry.contentOffset.y + geometry.contentInsets.top)
                    if new == .idle || new == .interacting { state.settling = false }
                    if new == .interacting, old != .interacting {
                        state.fromTop = gap > -4
                        if state.stage == .idle { state.gap = state.fromTop ? max(0, gap) : 0 }
                    }
                    if old == .interacting, new != .interacting, state.stage == .idle {
                        if state.fromTop && gap >= PullState.threshold { start() }
                        else { state.gap = 0 }
                    }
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
        state.settling = true
        withAnimation(.easeOut(duration: 0.2)) { state.stage = .refreshing }
        Task { await run() }
    }

    private func run() async {
        let result = await action()
        if slow { try? await Task.sleep(for: .seconds(6)) }
        let note = RefreshNote(result: result)
        withAnimation(.spring(duration: 0.5, bounce: 0.22)) { state.stage = .done(note) }
        try? await Task.sleep(for: .seconds(slow ? 8 : result == .failed ? 2.2 : 1.2))
        guard state.stage == .done(note) else { return }
        await close()
        guard state.stage == .done(note) else { return }
        state.stage = .idle
    }

    /// Winds the held room away once per screen refresh. SwiftUI doesn't animate scroll insets, so removing it in
    /// one go snaps the page shut; shrinking it on the display's own clock brings the page home on an even curve.
    private func close() async {
        let duration = 0.5
        let from = state.hold
        state.settling = false
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var start: CFTimeInterval?
            state.frames.run { now in
                let began = start ?? now
                start = began
                let t = min((now - began) / duration, 1)
                state.hold = from * pow(1 - t, 3)
                // The page sits still against the shrinking room, so the scroll callback goes quiet: keep the
                // indicator's gap in step here.
                state.gap = max(0, state.offset + state.hold)
                if t >= 1 { done.resume(); return false }
                return true
            }
        }
    }
}

/// What sits in the gap a pull opens, centred in it: one glass pill throughout. A ring drawing as you pull (the arrow
/// flipping past the line), spinning while FastSign checks, then stretching sideways to say what it found while the
/// tick draws itself. Keeping one glass view means the change is a size animation; swapping glass views pops.
private struct PullIndicator: View {
    let state: PullState

    private var note: RefreshNote? {
        if case .done(let note) = state.stage { return note }
        return nil
    }

    var body: some View {
        let pulling = state.stage == .idle
        // While the page closes the pill has to be gone before the title reaches it, so it fades over the first
        // part of the glide rather than tracking the whole gap.
        let leaving = min(max((state.gap - 38) / 22, 0), 1)
        let opacity = pulling
            ? (state.dragging && state.fromTop ? min(max((state.gap - 16) / 36, 0), 1) : 0)
            : leaving
        HStack(spacing: 7) {
            icon.frame(width: 22, height: 22)
            if let note {
                Text(Self.text(note.result))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .transition(.opacity.animation(.easeOut(duration: 0.3).delay(0.12)))
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, note == nil ? 9 : 16)
        .frame(height: 40)
        // The glass grows to make room and the text is revealed inside it, never drawn past its edge.
        .clipShape(.capsule)
        .glassCapsule(interactive: false)
        .scaleEffect(pulling ? 0.6 + 0.4 * state.progress : 0.85 + 0.15 * leaving)
        .blur(radius: pulling ? 0 : 4 * (1 - leaving))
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

    /// The ring, the spinner and the result share one spot and cross-fade there.
    private var icon: some View {
        let stage = state.stage
        let result = note?.result
        return ZStack {
            // Pulling: the ring fills, the arrow flips past the line.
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
            .opacity(stage == .idle ? 1 : 0)

            // Checking. Stays in place (paused when idle) so it keeps turning while it fades under the result; a
            // removed view stops updating and would freeze mid-turn.
            TimelineView(.animation(minimumInterval: nil, paused: stage == .idle)) { context in
                let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
                ZStack {
                    Circle().stroke(.primary.opacity(0.14), lineWidth: 2.25)
                    Circle()
                        .trim(from: 0, to: 0.3)
                        .stroke(.primary, style: StrokeStyle(lineWidth: 2.25, lineCap: .round))
                        .rotationEffect(.degrees(-90 + turn * 360))
                }
            }
            .scaleEffect(stage == .refreshing ? 1 : 0.5)
            .opacity(stage == .refreshing ? 1 : 0)

            // Found: a tick that draws itself, or a symbol for the other outcomes.
            Tick()
                .trim(from: 0, to: result == .upToDate ? 1 : 0)
                .stroke(.primary, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                .animation(.easeOut(duration: 0.35).delay(0.08), value: result == .upToDate)
            if let result, result != .upToDate {
                Image(systemName: Self.symbol(result))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(result == .failed ? Theme.caution : .primary)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
    }

    static func symbol(_ result: CatalogueStore.RefreshResult) -> String {
        switch result {
        case .upToDate: "checkmark"
        case .added: "arrow.down"
        case .failed: "exclamationmark"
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

/// A tick drawn as one stroke, so trimming it draws it on.
private struct Tick: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.2, y: rect.minY + rect.height * 0.53))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.41, y: rect.minY + rect.height * 0.74))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.8, y: rect.minY + rect.height * 0.3))
        return path
    }
}

/// Calls back once per screen refresh with the time that frame will show, until the callback returns false.
@MainActor
final class FrameTicker: NSObject {
    private var link: CADisplayLink?
    private var tick: ((CFTimeInterval) -> Bool)?

    func run(_ tick: @escaping (CFTimeInterval) -> Bool) {
        stop()
        self.tick = tick
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        tick = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        if tick?(link.targetTimestamp) == false { stop() }
    }
}
