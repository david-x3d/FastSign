import SwiftUI

/// The app page hero's icon treatment. Every style uses only the real icon and its tint.
struct ConfigureHero: View {
    let style: Preferences.HeroStyle
    let url: URL?
    let data: Data?
    let tint: Color
    let name: String
    let subtitle: Text
    var layers: Int = 1

    @ScaledMetric(relativeTo: .largeTitle) private var heroNameSize: CGFloat = 34
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        switch style {
        case .stack:
            bigHero { stackArt }
        case .flat:
            bigHero { flatArt }
        case .glow:
            bigHero { glowArt }
        case .reflection:
            bigHero { reflectionArt }
        case .compact:
            compactHero
        }
    }

    // MARK: Big heroes

    private func bigHero<Art: View>(@ViewBuilder art: () -> Art) -> some View {
        VStack(spacing: 0) {
            art()
            Text(name)
                .font(.system(size: heroNameSize, weight: .bold))
                .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
            subtitle
                .font(.subheadline)
                .foregroundStyle(Color.primary.opacity(0.75))
                .multilineTextAlignment(.center)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
    }

    private var stackArt: some View {
        StackHero(url: url, data: data, tint: tint, layers: layers)
            .padding(.top, 6)
    }

    private var flatArt: some View {
        AppIcon(url: url, data: data, size: 128)
            .shadow(color: tint.opacity(0.35), radius: 24, x: 0, y: 12)
            .padding(.top, 24)
            .accessibilityHidden(true)
    }

    private var glowArt: some View {
        ZStack {
            // The bloom is the icon itself blurred beyond its edge, with no clip so no hard rim shows.
            AppIcon(url: url, data: data, size: 112)
                .scaleEffect(1.35)
                .blur(radius: 36)
                .opacity(0.55)
                .accessibilityHidden(true)
            AppIcon(url: url, data: data, size: 112)
        }
        .padding(.top, 48)
        .accessibilityHidden(true)
    }

    private var reflectionArt: some View {
        VStack(spacing: 6) {
            AppIcon(url: url, data: data, size: 112)
            AppIcon(url: url, data: data, size: 112)
                .scaleEffect(x: 1, y: -1)
                .frame(height: 112 * 0.4, alignment: .top)
                .clipped()
                .mask {
                    LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                }
                .opacity(0.22)
                .accessibilityHidden(true)
        }
        .padding(.top, 18)
        .accessibilityHidden(true)
    }

    // MARK: Compact

    /// The card sits 4 pt inside the page margin and insets its text a further `ConfigurePrint.inset`, so the
    /// inline hero shares that inner edge and lines up with the card content at every width and text size.
    private let cardInnerInset: CGFloat = ConfigurePrint.inset + 4

    private var compactHero: some View {
        HStack(alignment: .center, spacing: 14) {
            AppIcon(url: url, data: data, size: 72)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                subtitle
                    .font(.subheadline)
                    .foregroundStyle(Color.primary.opacity(0.75))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, cardInnerInset)
    }
}

/// The 3D stack as a physical button: holds the tap counting and the groundhog that peeks over the stack.
private struct StackHero: View {
    let url: URL?
    let data: Data?
    let tint: Color
    let layers: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var taps = 0
    @ViewState private var lastTap = Date.distantPast
    @ViewState private var eggTask: Task<Void, Never>?
    @ViewState private var rise: CGFloat = 0
    @ViewState private var look: CGFloat = 0
    @ViewState private var burrow = false
    @ViewState private var pop = 0
    /// Holds the squish for a beat on a tap, so a quick tap still shows the whole press (inside a scroll view
    /// the button's own pressed state can come and go before a frame draws it).
    @ViewState private var held = false
    @ViewState private var holdTask: Task<Void, Never>?

    /// Taps in a row less than 1.5 s apart; a pause or the egg itself starts the count again.
    private func tap() {
        holdTask?.cancel()
        held = true
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            held = false
        }
        let now = Date()
        if now.timeIntervalSince(lastTap) > 1.5 { taps = 0 }
        lastTap = now
        taps += 1
        if taps >= 7 {
            taps = 0
            playEgg()
        }
    }

    private func playEgg() {
        eggTask?.cancel()
        eggTask = Task { @MainActor in
            withAnimation(.easeOut(duration: 0.15)) { burrow = true }
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.3, bounce: 0.35)) { rise = 1 }
            try? await Task.sleep(for: .milliseconds(340))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.18)) { look = -1 }
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.22)) { look = 1 }
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.15)) { look = 0 }
            try? await Task.sleep(for: .milliseconds(170))
            guard !Task.isCancelled else { return }
            pop += 1
            withAnimation(reduceMotion ? .easeIn(duration: 0.18) : .easeIn(duration: 0.22)) { rise = 0 }
            try? await Task.sleep(for: .milliseconds(240))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.15)) { burrow = false }
        }
    }

    var body: some View {
        Button(action: tap) {
            EmptyView()
        }
        .buttonStyle(StackPressStyle(url: url, data: data, tint: tint, layers: layers, held: held,
                                     peek: burrow ? GroundhogPeek(rise: rise, look: look) : nil))
        .frame(width: 260, height: 176)
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.8), trigger: pop)
        .onDisappear { eggTask?.cancel(); holdTask?.cancel() }
        #if DEBUG
        .task {
            guard UserDefaults.standard.bool(forKey: "FSGroundhog") else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            burrow = true
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.3, bounce: 0.25)) { rise = 1 }
        }
        #endif
    }
}

/// Feeds the button's pressed state straight into the stack so the compression starts on touch down.
private struct StackPressStyle: ButtonStyle {
    let url: URL?
    let data: Data?
    let tint: Color
    let layers: Int
    var held = false
    var peek: GroundhogPeek?

    func makeBody(configuration: Configuration) -> some View {
        IconStack(url: url, data: data, tint: tint, layers: layers, pressed: configuration.isPressed || held, peek: peek)
            .contentShape(Rectangle())
            .sensoryFeedback(trigger: configuration.isPressed) { _, down in
                down ? .impact(weight: .light, intensity: 0.7) : .impact(flexibility: .soft, intensity: 0.5)
            }
    }
}

/// Where the groundhog is in its climb: `rise` 0 (out of sight below the icon's back edge) to 1 (up), `look` -1 to 1.
struct GroundhogPeek: Equatable {
    var rise: CGFloat
    var look: CGFloat
}

/// The groundhog's head and body, drawn behind the icon with its bottom on the icon's back edge. It climbs up out of
/// a window that ends at that edge, looks about with a blink, then drops back. Artwork: Assets/Groundhog.
struct GroundhogBody: View {
    let peek: GroundhogPeek
    @ViewState private var blinking = false

    static let width: CGFloat = 76
    static let height: CGFloat = 62
    /// The window it climbs out of: a little wider and taller than the picture, so the look about isn't clipped.
    static let window = CGSize(width: width + 12, height: height + 8)
    /// Looking about, it leans from where its claws grip the edge; the claws lean with it, so it stays in one piece.
    static func lean(_ peek: GroundhogPeek) -> Angle { .degrees(peek.look * 4) }
    private static let open = UIImage(named: "groundhog-body-open", in: .module, compatibleWith: nil)
    private static let closed = UIImage(named: "groundhog-body-closed", in: .module, compatibleWith: nil)

    var body: some View {
        Group {
            if let image = blinking ? Self.closed : Self.open {
                Image(uiImage: image).resizable().interpolation(.high)
            }
        }
        .frame(width: Self.width, height: Self.height)
        .rotationEffect(Self.lean(peek), anchor: .bottom)
        .offset(y: (1 - peek.rise) * (Self.height + 4))
        .frame(width: Self.window.width, height: Self.window.height, alignment: .bottom)
        .clipped()
        .task(id: peek.rise >= 1) {
            guard peek.rise >= 1 else { blinking = false; return }
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled else { return }
            blinking = true
            try? await Task.sleep(for: .milliseconds(130))
            blinking = false
        }
    }
}

/// The groundhog's forearms and claws, drawn in front of the icon so they reach over its rim and hook over the edge.
/// The picture is the body's canvas plus the claws below it, so both layers line up and lean about the same point.
/// They take hold as it reaches the top and let go first on the way down.
struct GroundhogPaws: View {
    let peek: GroundhogPeek

    static let height: CGFloat = 68.4
    /// The edge line within the picture, where the body picture ends.
    static let grip = UnitPoint(x: 0.5, y: GroundhogBody.height / height)
    private static let image = UIImage(named: "groundhog-paws", in: .module, compatibleWith: nil)

    var body: some View {
        let hold = max(0, min(1, (peek.rise - 0.88) / 0.12))
        Group {
            if let image = Self.image { Image(uiImage: image).resizable().interpolation(.high) }
        }
        .frame(width: GroundhogBody.width, height: Self.height)
        .rotationEffect(GroundhogBody.lean(peek), anchor: Self.grip)
        .offset(y: (1 - peek.rise) * (GroundhogBody.height + 4))
        .opacity(hold)
    }
}
