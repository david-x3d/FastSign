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
    }
}

/// The 3D stack as a physical button: holds the tap counting and the groundhog that peeks over the stack.
private struct StackHero: View {
    let url: URL?
    let data: Data?
    let tint: Color
    let layers: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var taps = 0
    @State private var lastTap = Date.distantPast
    @State private var eggTask: Task<Void, Never>?
    @State private var rise: CGFloat = 0
    @State private var look: CGFloat = 0
    @State private var burrow = false
    @State private var pop = 0
    /// Holds the squish for a beat on a tap, so a quick tap still shows the whole press (inside a scroll view
    /// the button's own pressed state can come and go before a frame draws it).
    @State private var held = false
    @State private var holdTask: Task<Void, Never>?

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
        ZStack {
            Groundhog(rise: rise, look: look)
                .frame(width: 80, height: 88, alignment: .bottom)
                .clipped()
                .position(x: 130, y: 22)
                .opacity(burrow ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Button(action: tap) {
                EmptyView()
            }
            .buttonStyle(StackPressStyle(url: url, data: data, tint: tint, layers: layers, held: held))
        }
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

    func makeBody(configuration: Configuration) -> some View {
        IconStack(url: url, data: data, tint: tint, layers: layers, pressed: configuration.isPressed || held)
            .contentShape(Rectangle())
            .sensoryFeedback(trigger: configuration.isPressed) { _, down in
                down ? .impact(weight: .light, intensity: 0.7) : .impact(flexibility: .soft, intensity: 0.5)
            }
    }
}

/// A groundhog that climbs up from behind the stack, looks about, then ducks back with a pop.
private struct Groundhog: View {
    var rise: CGFloat
    var look: CGFloat

    private let fur = Color(red: 0.54, green: 0.35, blue: 0.2)
    private let furDark = Color(red: 0.34, green: 0.2, blue: 0.11)
    private let paw = Color(red: 0.68, green: 0.47, blue: 0.29)
    private let muzzle = Color(red: 0.92, green: 0.81, blue: 0.66)
    private let pink = Color(red: 0.93, green: 0.54, blue: 0.55)
    private let eye = Color(red: 0.09, green: 0.06, blue: 0.04)

    var body: some View {
        ZStack {
            Circle().fill(fur)
                .frame(width: 20, height: 20)
                .offset(x: -21, y: -32)
            Circle().fill(fur)
                .frame(width: 20, height: 20)
                .offset(x: 21, y: -32)
            Circle().fill(furDark)
                .frame(width: 10, height: 10)
                .offset(x: -21, y: -32)
            Circle().fill(furDark)
                .frame(width: 10, height: 10)
                .offset(x: 21, y: -32)
            RoundedRectangle(cornerRadius: 31, style: .continuous)
                .fill(LinearGradient(colors: [fur, furDark], startPoint: .top, endPoint: .bottom))
                .frame(width: 62, height: 86)
                .offset(y: 6)
            Capsule()
                .fill(paw)
                .frame(width: 15, height: 11)
                .offset(x: -21, y: 7)
            Capsule()
                .fill(paw)
                .frame(width: 15, height: 11)
                .offset(x: 21, y: -2)
            Group {
                Ellipse()
                    .fill(muzzle)
                    .frame(width: 34, height: 24)
                    .offset(y: -6)
                Circle().fill(eye)
                    .frame(width: 8, height: 8)
                    .offset(x: -10, y: -21)
                Circle().fill(eye)
                    .frame(width: 8, height: 8)
                    .offset(x: 10, y: -21)
                Circle().fill(.white.opacity(0.95))
                    .frame(width: 2.6, height: 2.6)
                    .offset(x: -11.5, y: -22.5)
                Circle().fill(.white.opacity(0.95))
                    .frame(width: 2.6, height: 2.6)
                    .offset(x: 8.5, y: -22.5)
                Capsule()
                    .fill(pink)
                    .frame(width: 11, height: 8)
                    .offset(y: -10)
                Capsule()
                    .fill(furDark.opacity(0.55))
                    .frame(width: 1.5, height: 5)
                    .offset(y: -5)
                HStack(spacing: 1) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous).fill(.white).frame(width: 5, height: 8)
                    RoundedRectangle(cornerRadius: 1, style: .continuous).fill(.white).frame(width: 5, height: 8)
                }
                .offset(y: 1)
            }
            .offset(x: look * 5)
        }
        .frame(width: 80, height: 88)
        .rotationEffect(.degrees(look * 3), anchor: .bottom)
        .offset(y: (1 - rise) * 54)
    }
}
