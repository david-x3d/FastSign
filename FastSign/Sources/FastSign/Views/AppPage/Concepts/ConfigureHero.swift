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
        IconStack(url: url, data: data, tint: tint, layers: layers)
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
