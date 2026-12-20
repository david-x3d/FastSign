import SwiftUI
import UIKit

/// Light-mode looks for Discover's category covers and Most wanted tiles, chosen by -FSLightCover in debug builds.
enum LightCoverLook: Int {
    case cleanWhite = 1
    case brightPastel = 2
    case topWash = 3
    case darkObjects = 4
}

/// The tinted cards (app page build card, hand-picked tiles, category covers, picker rows) in both appearances.
/// Dark: a near-black base with colour glowing through. Light: a white or pastel base with the same colour as a pale
/// wash. Views ask this for their light/dark values instead of branching on the colour scheme themselves.
struct TintedCardStyle {
    let scheme: ColorScheme

    var isLight: Bool { scheme == .light }

    /// The light-mode cover look. Release always uses bright pastel; debug builds can pick another with -FSLightCover.
    static let lightCoverLook: LightCoverLook = {
        #if DEBUG
        return LightCoverLook(rawValue: UserDefaults.standard.integer(forKey: "FSLightCover")) ?? .brightPastel
        #else
        return .brightPastel
        #endif
    }()

    static let pastelSaturation: CGFloat = 0.16
    static let glowSaturation: CGFloat = 0.28
    static let washSaturation: CGFloat = 0.25
    static let washExtent: CGFloat = 0.6
    static let vividSaturation: CGFloat = 0.75
    static let vividBrightness: CGFloat = 0.55

    /// The card's base: near-black in dark, white in light.
    var base: Color { isLight ? .white : Color(red: 0.075, green: 0.075, blue: 0.085) }

    /// A tint or glow opacity tuned for dark, softened for a light card so the colour reads as a wash, not a stain.
    func wash(_ darkOpacity: Double) -> Double { isLight ? darkOpacity * 0.6 : darkOpacity }

    /// A clean pastel of this colour's hue in HSB. Mixing a dark-tuned colour with white turns it grey instead.
    func pastel(_ colour: Color, saturation: CGFloat, brightness: CGFloat = 1) -> Color {
        var hue: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(colour).getHue(&hue, saturation: &s, brightness: &b, alpha: &a)
        return Color(uiColor: UIColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1))
    }

    /// A tint used as a foreground on the card (chevrons, small symbols): lifted in dark, deepened in light.
    func ink(_ tint: Color) -> Color { isLight ? ConfigureColour.deep(tint, 0.25) : ConfigureColour.lift(tint, 0.45) }

    /// The look in light mode, or nil in dark mode where every variant renders the original dark cover.
    var coverLook: LightCoverLook? { isLight ? Self.lightCoverLook : nil }

    /// The style a cover or pick tile draws with. Variant 4 keeps the dark rendering inside a light page.
    var coverStyle: TintedCardStyle {
        isLight && Self.lightCoverLook == .darkObjects ? TintedCardStyle(scheme: .dark) : self
    }
}

extension EnvironmentValues {
    /// The tinted-card values for the current appearance.
    var tintedCard: TintedCardStyle { TintedCardStyle(scheme: colorScheme) }
}

private struct TintedCardEdge<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let light = scheme == .light
        content
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [Color.primary.opacity(light ? 0.1 : 0.16),
                                                           Color.primary.opacity(light ? 0.05 : 0.04)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(light ? 0.06 : 0), radius: 10, y: 3)
    }
}

extension View {
    /// A tinted card's edge: a fine top-lit hairline, plus a soft shadow in light mode so a pale card still lifts off
    /// the grey canvas.
    func tintedCardEdge(_ shape: some InsettableShape) -> some View {
        modifier(TintedCardEdge(shape: shape))
    }
}
