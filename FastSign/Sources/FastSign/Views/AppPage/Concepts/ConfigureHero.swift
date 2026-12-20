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

/// The 3D stack as a physical button: holds the tap counting and the groundhog that pops out of the plates.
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

    /// Taps in a row less than 1.5 s apart; a pause or the egg itself starts the count again.
    private func tap() {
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
        .buttonStyle(StackPressStyle(url: url, data: data, tint: tint, layers: layers))
        .overlay {
            ZStack {
                Groundhog(rise: rise, look: look)
                    .frame(width: 64, height: 54, alignment: .bottom)
                    .clipped()
                    .position(x: 130, y: 105)
                    .opacity(burrow ? 1 : 0)
                Ellipse()
                    .fill(Color(red: 0.09, green: 0.06, blue: 0.04).opacity(0.85))
                    .frame(width: 46, height: 11)
                    .position(x: 130, y: 133)
                    .opacity(burrow ? 1 : 0)
            }
            .frame(width: 260, height: 176)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.8), trigger: pop)
        .onDisappear { eggTask?.cancel() }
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

    func makeBody(configuration: Configuration) -> some View {
        IconStack(url: url, data: data, tint: tint, layers: layers, pressed: configuration.isPressed)
            .contentShape(Rectangle())
            .sensoryFeedback(trigger: configuration.isPressed) { _, down in
                down ? .impact(weight: .light, intensity: 0.7) : .impact(flexibility: .soft, intensity: 0.5)
            }
    }
}

/// A small groundhog that rises out of the plates, looks about, then ducks back with a pop.
private struct Groundhog: View {
    var rise: CGFloat
    var look: CGFloat

    private let fur = Color(red: 0.52, green: 0.34, blue: 0.2)
    private let furDark = Color(red: 0.36, green: 0.22, blue: 0.12)
    private let muzzle = Color(red: 0.86, green: 0.72, blue: 0.55)
    private let pink = Color(red: 0.92, green: 0.56, blue: 0.56)

    var body: some View {
        ZStack {
            Circle().fill(furDark)
                .frame(width: 12, height: 12)
                .offset(x: -13, y: -20)
            Circle().fill(furDark)
                .frame(width: 12, height: 12)
                .offset(x: 13, y: -20)
            RoundedRectangle(cornerRadius: 21, style: .continuous)
                .fill(LinearGradient(colors: [fur, furDark], startPoint: .top, endPoint: .bottom))
                .frame(width: 42, height: 46)
                .offset(y: 3)
            Circle().fill(muzzle.opacity(0.8))
                .frame(width: 5, height: 5)
                .offset(x: -13, y: -23)
            Circle().fill(muzzle.opacity(0.8))
                .frame(width: 5, height: 5)
                .offset(x: 13, y: -23)
            Group {
                Ellipse()
                    .fill(muzzle)
                    .frame(width: 24, height: 16)
                    .offset(y: 2)
                HStack(spacing: 12) {
                    Circle().fill(Color.black.opacity(0.85)).frame(width: 5, height: 5)
                    Circle().fill(Color.black.opacity(0.85)).frame(width: 5, height: 5)
                }
                .offset(y: -5)
                Capsule()
                    .fill(pink)
                    .frame(width: 9, height: 6)
                    .offset(y: 2)
                HStack(spacing: 1) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous).fill(.white).frame(width: 4, height: 6)
                    RoundedRectangle(cornerRadius: 1, style: .continuous).fill(.white).frame(width: 4, height: 6)
                }
                .offset(y: 8)
            }
            .offset(x: look * 4)
        }
        .frame(width: 56, height: 54)
        .rotationEffect(.degrees(look * 3), anchor: .bottom)
        .offset(y: (1 - rise) * 52)
    }
}
