import SwiftUI
import UIKit

/// The fan's three springs in one place, kept only just bouncy.
/// DEBUG: `-FSFanBounce <scale>` multiplies all three bounces (1 = these defaults).
enum FanMotion {
    static let openDuration = 0.55, openBounce = 0.08
    static let swapDuration = 0.45, swapBounce = 0.06
    static let closeDuration = 0.5, closeBounce = 0.05

    static var open: Animation { .spring(duration: openDuration, bounce: bounce(openBounce)) }
    static var swap: Animation { .spring(duration: swapDuration, bounce: bounce(swapBounce)) }
    static var close: Animation { .spring(duration: closeDuration, bounce: bounce(closeBounce)) }
    /// Reduce Motion: opening, closing and switching are a 0.2 s crossfade instead.
    static let fade = Animation.easeInOut(duration: 0.2)

    private static func bounce(_ base: Double) -> Double { min(0.9, max(0, base * bounceScale)) }

    private static let bounceScale: Double = {
        #if DEBUG
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "FSFanBounce") != nil { return max(0, defaults.double(forKey: "FSFanBounce")) }
        #endif
        return 1
    }()
}

/// Library's certificates as a stack you can fan out, like Wallet.
/// Closed: the active pass, with the real cards behind it showing as edges (none for one certificate, one for
/// two, two for three or more). Tap: the cards spring out above the pass, usable ones nearest the thumb,
/// revoked and ended ones dimmed at the back. Tap a card to make it active, the front card or anywhere else to
/// close. Long-press any card for Check with Apple, Copy Team ID and Remove.
/// Size-agnostic: it takes the width it's given and grows downwards.
struct CertificateFan: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Owned by the page, so the apps under the fan can step aside (`followsCertificateFan`).
    @Binding var open: Bool
    /// A new certificate flying in from the Add Certificate sheet: the front pass only.
    var passOffset: CGFloat = 0

    /// Closed, each card behind shows as an edge this far above the one in front of it.
    static let edgeStep: CGFloat = 8
    /// Edges showing behind a closed stack of `count` cards: none for one, at most two.
    static func edgeCount(_ count: Int) -> CGFloat { CGFloat(min(max(count - 1, 0), 2)) }

    /// Each card behind shows its top 72: name 28, type 20, 16 above and 8 of air.
    @ScaledMetric(relativeTo: .title2) private var step: CGFloat = 72
    @ViewState private var heights: [String: CGFloat] = [:]
    @ViewState private var width: CGFloat = 0
    @ViewState private var line: FanLine?
    @ViewState private var confirmRemove: Certificate?
    /// The front card when the fan opened, so closing can say what changed.
    @ViewState private var openedWith: Certificate?
    @ViewState private var pending: Task<Void, Never>?
    @ViewState private var lineTimer: Task<Void, Never>?
    @ViewState private var scroll = FanScroll()
    @ViewState private var openTicks = 0
    @ViewState private var swapTicks = 0
    @ViewState private var landTicks = 0
    @ViewState private var pressTicks = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .top) {
                // Reduce Motion: each state is its own view, crossfaded.
                cards.id(reduceMotion ? "\(open)-\(frontID)" : "fan")
                    .transition(.opacity)
            }
            .animation(reduceMotion ? FanMotion.fade : FanMotion.swap, value: frontID)
            .animation(openAnimation, value: open)
            if open {
                footer.transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: reduceMotion ? 0 : 16))
                        .animation(.easeOut(duration: 0.25).delay(reduceMotion ? 0 : 0.38)),
                    removal: .opacity.animation(.easeOut(duration: 0.2))))
            } else if let line {
                lineView(line)
                    .padding(.top, 16)
                    .transition(.opacity)
            }
        }
        .animation(openAnimation, value: open)
        // Tapping anywhere outside the fan closes it (the page's apps stop taking touches while it's open).
        .background(alignment: .top) {
            if open {
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: 4000, height: 8000)
                    .offset(y: -2000)
                    .onTapGesture { closeFan() }
                    .accessibilityHidden(true)
            }
        }
        // Scrolling the page clears the line under the pass and closes the fan. The fan takes a real scroll
        // (120), so a long fan can still be scrolled to reach Add Certificate.
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { y in
            scroll.y = y
            guard let base = scroll.base, abs(y - base) > (open ? 120 : 12) else { return }
            scroll.base = nil
            if open { closeFan() }
            if line != nil { clearLine() }
        }
        .accessibilityAction(.escape) { closeFan() }
        .sensoryFeedback(.impact(weight: .light), trigger: openTicks)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: pressTicks)
        .sensoryFeedback(.selection, trigger: swapTicks)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: landTicks)
        .confirmationDialog("Remove this certificate?", isPresented: Binding(get: { confirmRemove != nil },
                                                                            set: { if !$0 { confirmRemove = nil } }),
                            titleVisibility: .visible, presenting: confirmRemove) { c in
            Button("Remove", role: .destructive) {
                // Once the dialog has gone: removing the last certificate swaps this fan for the empty pass, and a
                // dialog whose view leaves mid-dismissal leaves SwiftUI thinking it's still up, so no sheet opens
                // again until FastSign restarts.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    remove(c)
                }
            }
        } message: { _ in
            Text("Apps already installed keep working until it ends. You'll need it again to update them.")
        }
        .onChange(of: frontID) { _, id in
            // Switched somewhere else (a new certificate landed): the Undo line no longer describes it.
            if case .switched(_, let to) = line, to.id != id { clearLine() }
        }
        .onDisappear { if open { open = false } }
        #if DEBUG
        .task { await openForLens() }
        #endif
    }

    // MARK: Order and layout

    private var frontID: String { model.activeCertificate?.id ?? "" }

    private var openAnimation: Animation {
        reduceMotion ? FanMotion.fade : open ? FanMotion.open : FanMotion.close
    }

    static func usable(_ c: Certificate) -> Bool {
        let s = PassStatus(c)
        return s != .revoked && s != .ended
    }

    /// Back to front: unusable at the very back, then usable by days left (fewest at the back), then the active pass.
    private var order: [Certificate] {
        guard let front = model.activeCertificate else { return model.certificates }
        let others = model.certificates.filter { $0.id != front.id }
        let dead = others.filter { !Self.usable($0) }
        let live = others.filter { Self.usable($0) }.sorted { $0.expires < $1.expires }
        return dead + live + [model.certificates.first { $0.id == front.id } ?? front]
    }

    private var passHeight: CGFloat { max(Pass.height, heights[frontID] ?? Pass.height) }

    private var cards: some View {
        let all = order
        let n = all.count
        let edges = Self.edgeCount(n)
        let height = open ? step * CGFloat(max(n - 1, 0)) + passHeight : Self.edgeStep * edges + passHeight
        return ZStack(alignment: .top) {
            ForEach(Array(all.enumerated()), id: \.element.id) { i, c in
                card(c, behind: n - 1 - i, slot: i, edges: edges)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// `behind`: places behind the front (0 is the front). Closed, card 1 sits 8 up at 384/408 wide under a
    /// #232326 fold, card 2 16 up at 360/408 under #2e2e32, deeper cards hide behind card 2.
    /// Open, slot i (0 at the back) sits `step` x i down.
    @ViewBuilder private func card(_ c: Certificate, behind k: Int, slot i: Int, edges: CGFloat) -> some View {
        let front = k == 0
        let depth = CGFloat(min(k, 2))
        let y = open ? step * CGFloat(i) : Self.edgeStep * (edges - depth)
        let inset = open ? 0 : 12 * depth
        let scaleX = width > 0 ? (width - 2 * inset) / width : 1
        let usable = Self.usable(c) || front
        face(c, front: front)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[c.id] = $0 }
            .frame(height: passHeight, alignment: .top)
            .clipShape(Pass.shape)
            .overlay { fold(depth: k) }
            .contentShape(.contextMenuPreview, Pass.shape)
            .contentShape(.interaction, Pass.shape)
            .modifier(CardTap(enabled: usable) { tap(c, front: front) })
            .contextMenu { if open || front { menu(c) } } preview: {
                face(c, front: front)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: width > 0 ? width : nil)
            }
            .scaleEffect(x: scaleX, y: 1, anchor: .top)
            .shadow(color: .black.opacity(open ? 0.35 : 0), radius: 12, y: -8)
            .offset(y: y + (front ? passOffset : 0))
            .opacity(!open && k > 2 ? 0 : 1)
            .zIndex(Double(i))
            .accessibilityLabel(spoken(c, front: front))
            .accessibilityHint(hint(c, front: front, usable: usable))
            .accessibilityAddTraits(front && open ? .isSelected : [])
            .accessibilityHidden(!open && !front)
            .modifier(CardActions(fan: self, certificate: c, front: front))
    }

    /// The front keeps its seal; cards behind show days left in Mono where the seal was, crossfading on a switch.
    @ViewBuilder private func face(_ c: Certificate, front: Bool) -> some View {
        if Self.usable(c) || front {
            CertificatePass(certificate: c, showsSeal: front, kindLine: kindLine(c))
                .overlay(alignment: .topTrailing) {
                    FanDays(certificate: c)
                        .opacity(front ? 0 : 1)
                        .padding(.top, Theme.margin)
                        .padding(.trailing, Theme.margin)
                }
        } else {
            FanDeadCard(certificate: c, kindLine: kindLine(c))
        }
    }

    /// Open, each card counts the apps it signed: "Ad hoc, 5 apps", "Development, no apps".
    private func kindLine(_ c: Certificate) -> String? {
        open ? label(c) + ", " + appCount(c) : label(c)
    }

    /// The type, or the profile's name when another certificate has the same holder and type: two profiles for one
    /// certificate look the same without it.
    fileprivate func label(_ c: Certificate) -> String {
        let twins = model.certificates.filter { $0.id != c.id && Pass.holder($0) == Pass.holder(c) && $0.kind == c.kind }
        guard !twins.isEmpty, let name = c.profileName, !name.isEmpty else { return c.kind.title }
        return twins.contains { $0.profileName == name } ? "\(name), \(c.applicationIdentifier)" : name
    }

    private func appCount(_ c: Certificate) -> String {
        let count = model.appCounts[c.id] ?? 0
        return count == 0 ? "no apps" : ReinstallOffer.apps(count)
    }

    /// Closed, the cards behind read as flat edges. The tint clears early in the open (by about 0.6 of the way).
    private func fold(depth k: Int) -> some View {
        Pass.shape
            .fill(k >= 2 ? Color(red: 46 / 255, green: 46 / 255, blue: 50 / 255)
                         : Color(red: 35 / 255, green: 35 / 255, blue: 38 / 255))
            .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
            .opacity(!open && k > 0 ? 1 : 0)
            .animation(reduceMotion ? FanMotion.fade
                       : open ? .easeOut(duration: 0.3) : .easeIn(duration: 0.25).delay(0.2), value: open)
            .allowsHitTesting(false)
    }

    @ViewBuilder fileprivate func menu(_ c: Certificate) -> some View {
        Button("Check with Apple", systemImage: "arrow.clockwise") { check(c) }
        Button("Copy Team ID", systemImage: "doc.on.doc") { copyTeam(c) }
        Button("Remove", systemImage: "trash", role: .destructive) { confirmRemove = c }
    }

    // MARK: Footer and the line under the pass

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(lineMessage ?? (model.certificates.count > 1
                 ? "The front card signs new installs. Tap another to switch."
                 : "This card signs every app you get."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .padding(.top, 16)
            Button { addCertificate() } label: {
                Label("Add Certificate", systemImage: "plus")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .controlSize(.large)
            .glassAction()
            .padding(.top, Theme.groupGap)
        }
    }

    private var lineMessage: String? {
        if case .message(let m) = line { return m }
        return nil
    }

    @ViewBuilder private func lineView(_ line: FanLine) -> some View {
        switch line {
        case .switched(_, let to):
            HStack(spacing: 12) {
                Text("New installs use \(Text(name(to)).fontWeight(.semibold).foregroundStyle(.primary)).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Undo") { undo() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityHint("Goes back to the certificate you had")
            }
            .frame(minHeight: 44)
        case .message(let m):
            Text(m)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }

    /// The holder, plus the type when another certificate has the same holder ("Alex Morgan, Development").
    private func name(_ c: Certificate) -> String {
        let holder = Pass.holder(c)
        let twin = model.certificates.contains { $0.id != c.id && Pass.holder($0) == holder }
        return twin ? holder + ", " + label(c) : holder
    }

    // MARK: Actions

    /// Closed, any part of the stack (the front or an edge) opens it. A lone certificate has nothing to fan out,
    /// so a tap is just the press; its actions live in the touch-and-hold menu.
    private func tap(_ c: Certificate, front: Bool) {
        if !open && model.certificates.count <= 1 { pressTicks += 1; return }
        if !open { openFan(); return }
        if front { closeFan(); return }
        guard Self.usable(c) else { return }
        pending?.cancel()
        swapTicks += 1
        model.setActive(c)
        // The new front settles, then the fan closes around it.
        pending = Task {
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 300 : 700))
            guard !Task.isCancelled else { return }
            closeFan()
        }
    }

    fileprivate func openFan() {
        guard !open, model.activeCertificate != nil else { return }
        pending?.cancel()
        if line != nil { clearLine() }
        openedWith = model.activeCertificate
        openTicks += 1
        open = true
        scroll.base = scroll.y
    }

    fileprivate func closeFan() {
        guard open else { return }
        pending?.cancel()
        scroll.base = nil
        open = false
        let from = openedWith, to = model.activeCertificate
        openedWith = nil
        pending = Task {
            // The soft tap lands with the stack.
            try? await Task.sleep(for: .seconds(reduceMotion ? 0.2 : FanMotion.closeDuration * 0.9))
            guard !Task.isCancelled else { return }
            landTicks += 1
            if let from, let to, from.id != to.id { show(.switched(from: from, to: to)) }
        }
    }

    private func undo() {
        guard case .switched(let from, _) = line else { return }
        let back = model.certificates.first { $0.id == from.id } ?? from
        clearLine()
        swapTicks += 1
        model.setActive(back)
        AccessibilityNotification.Announcement("New installs use \(name(back)).").post()
    }

    private func show(_ new: FanLine) {
        withAnimation(.smooth(duration: 0.35)) { line = new }
        scroll.base = scroll.y
        if case .switched(_, let to) = new {
            AccessibilityNotification.Announcement("New installs use \(name(to)).").post()
        }
        lineTimer?.cancel()
        lineTimer = Task {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            clearLine()
        }
    }

    private func clearLine() {
        lineTimer?.cancel()
        withAnimation(.smooth(duration: 0.35)) { line = nil }
    }

    fileprivate func check(_ c: Certificate) {
        Task {
            await model.checkRevocation(c)
            let now = model.certificates.first { $0.id == c.id } ?? c
            let holder = name(now)
            let answer = switch now.revoked {
            case true?: "Apple has revoked \(holder)."
            case false?: "Apple says \(holder) is still valid."
            case nil: "Couldn't reach Apple. Try again later."
            }
            say(answer)
        }
    }

    fileprivate func copyTeam(_ c: Certificate) {
        UIPasteboard.general.string = c.teamID
        say("Copied the Team ID for \(name(c)).")
    }

    /// A menu action's answer: on the line under the pass, and to VoiceOver.
    private func say(_ message: String) {
        show(.message(message))
        AccessibilityNotification.Announcement(message).post()
    }

    fileprivate func askRemove(_ c: Certificate) { confirmRemove = c }

    private func remove(_ c: Certificate) {
        // The last certificate going, or the front one with nothing to take over: the page shows the empty pass,
        // so the fan must not stay open behind it.
        if model.certificates.count <= 1 { open = false }
        if case .switched(let from, let to) = line, from.id == c.id || to.id == c.id { clearLine() }
        withAnimation(Theme.smooth) { model.remove(c) }
        if model.activeCertificate == nil { open = false }
    }

    fileprivate func addCertificate() {
        closeFan()
        model.showCertificateSheet = true
    }

    // MARK: VoiceOver

    private func spoken(_ c: Certificate, front: Bool) -> String {
        let head = "\(Pass.holder(c)), \(label(c))"
        let days = Fmt.days(until: c.expires)
        let state: String = switch PassStatus(c) {
        case .revoked: ", revoked" + (c.checkedAt.map { " on " + Pass.shortDate($0) } ?? "") + ", can't sign"
        case .ended: ", ended on " + Pass.shortDate(c.expires) + ", can't sign"
        default: ", \(days) \(days == 1 ? "day" : "days") left"
        }
        let carries = open ? ", " + appCount(c) : ""
        guard front else { return head + carries + state }
        let more = model.certificates.count - 1
        let tail = more > 0 ? " \(more) more." : ""
        return open ? head + carries + state + ", signs new installs"
                    : "Certificates. " + head + state + ", signs new installs." + tail
    }

    private func hint(_ c: Certificate, front: Bool, usable: Bool) -> String {
        if front && !open && model.certificates.count <= 1 { return "Touch and hold for options" }
        if front { return open ? "Closes the certificates" : "Shows all certificates" }
        return usable ? "Use for new installs" : ""
    }

    /// Usable certificates other than the front one, nearest first.
    fileprivate var others: [Certificate] {
        order.reversed().filter { $0.id != frontID && Self.usable($0) }
    }

    fileprivate func use(_ c: Certificate) {
        let from = model.activeCertificate
        swapTicks += 1
        model.setActive(c)
        if let from, from.id != c.id, !open { show(.switched(from: from, to: c)) }
    }

    // MARK: Lens

    #if DEBUG
    /// `-FSLens library-fan-open`: the fan opens by itself once the lens's fake certificates are in.
    private func openForLens() async {
        let lens = UserDefaults.standard.string(forKey: "FSLens")
        guard lens == "library-fan-open" || lens == "library-apps-fan" else { return }
        for _ in 0..<300 where !model.lensFixture { try? await Task.sleep(for: .milliseconds(100)) }
        guard model.lensFixture else { return }
        try? await Task.sleep(for: .milliseconds(900))
        openFan()
    }
    #endif
}

/// What the line under the pass says: a switch (with Undo), or the answer to a card's menu.
private enum FanLine: Equatable {
    case switched(from: Certificate, to: Certificate)
    case message(String)
}

/// The fan's last scroll position, kept out of SwiftUI's state so scrolling doesn't redraw the fan.
@MainActor private final class FanScroll {
    var y: CGFloat = 0
    var base: CGFloat?
}

/// Usable cards are buttons. Unusable ones only take the tap (opening a closed stack, otherwise nothing), so an
/// open fan's dead card neither selects nor closes.
private struct CardTap: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    func body(content: Content) -> some View {
        if enabled {
            Button(action: action) { content }.buttonStyle(PressScale())
        } else {
            content.onTapGesture(perform: action).accessibilityElement(children: .ignore)
        }
    }
}

/// VoiceOver's way round the gestures: the context menu's three actions on every card, and on the closed pass
/// "Switch certificate" plus a direct "Use ..." for each usable certificate.
private struct CardActions: ViewModifier {
    let fan: CertificateFan
    let certificate: Certificate
    let front: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityActions {
                if front && !fan.open {
                    if !fan.others.isEmpty {
                        Button("Switch certificate") { fan.openFan() }
                    }
                    ForEach(fan.others) { c in
                        Button("Use \(Pass.holder(c)), \(fan.label(c))") { fan.use(c) }
                    }
                    Button("Add Certificate") { fan.addCertificate() }
                }
                Button("Check with Apple") { fan.check(certificate) }
                Button("Copy Team ID") { fan.copyTeam(certificate) }
                Button("Remove") { fan.askRemove(certificate) }
            }
    }
}

/// Days left where the seal goes on a card behind: Mono 22 and "days".
private struct FanDays: View {
    let certificate: Certificate
    var body: some View {
        let status = PassStatus(certificate)
        let days = Fmt.days(until: certificate.expires)
        HStack(alignment: .lastTextBaseline, spacing: 6) {
            Text("\(days)")
                .font(.custom(Mono.regular, size: 22, relativeTo: .title2))
                .foregroundStyle(status == .fine ? AnyShapeStyle(.primary) : AnyShapeStyle(status.accent))
            Text(days == 1 ? "day" : "days")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)
    }
}

/// A revoked or ended certificate: flat #111113, a 7 % rim, the guilloche at 2.2 %, no glow, holder and type
/// at 45 %, no seal, and what happened in words. It can't sign, so it can't be chosen.
private struct FanDeadCard: View {
    let certificate: Certificate
    var kindLine: String? = nil

    var body: some View {
        let revoked = certificate.revoked == true
        let when = revoked ? certificate.checkedAt.map(Pass.shortDate) : Pass.shortDate(certificate.expires)
        let tone: AnyShapeStyle = revoked ? AnyShapeStyle(Pass.red) : AnyShapeStyle(.secondary)
        let what = revoked ? "Revoked" : "Ended"
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(Pass.holder(certificate))
                        .font(.title2.bold())
                        .lineLimit(2)
                    Text(kindLine ?? certificate.kind.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .opacity(0.45)
                Spacer(minLength: 8)
                Text(what + (when.map { " " + $0 } ?? ""))
                    .font(.subheadline)
                    .foregroundStyle(tone)
                    .lineLimit(1)
                    .padding(.top, 6)
            }
            Spacer(minLength: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(what + (when.map { " on " + $0 } ?? ""))
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(tone)
                Text(revoked ? "Apple withdrew it, so it can't sign." : "It has ended, so it can't sign.")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding([.horizontal, .top], Theme.margin)
        .padding(.bottom, 24)
        .passCard {
            ZStack {
                Color(red: 17 / 255, green: 17 / 255, blue: 19 / 255)
                Guilloche().opacity(0.44)
                Pass.shape.strokeBorder(.white.opacity(0.07), lineWidth: 0.5)
            }
        }
    }
}

/// The page's content under the fan (Library's apps): slides down and fades while the fan is open, and takes no
/// touches. Reduce Motion: it only fades.
private struct CertificateFanFollower: ViewModifier {
    let open: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .offset(y: open && !reduceMotion ? 600 : 0)
            .opacity(open ? 0 : 1)
            .allowsHitTesting(!open)
            .accessibilityHidden(open)
            .animation(reduceMotion ? FanMotion.fade
                       : open ? .easeOut(duration: 0.38) : .easeOut(duration: 0.55).delay(0.05), value: open)
    }
}

extension View {
    func followsCertificateFan(_ open: Bool) -> some View { modifier(CertificateFanFollower(open: open)) }
}
