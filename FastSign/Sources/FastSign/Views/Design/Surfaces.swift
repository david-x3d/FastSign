import SwiftUI
import UIKit

/// The tinted cards (app page build card, hand-picked tiles, category covers, picker rows) in both appearances.
/// Dark: a near-black base with colour glowing through. Light: a white base, with a pale top wash on covers and
/// pick tiles. Views ask this for their light/dark values instead of branching on the colour scheme themselves.
struct TintedCardStyle {
    let scheme: ColorScheme

    var isLight: Bool { scheme == .light }

    static let washSaturation: CGFloat = 0.25
    static let washExtent: CGFloat = 0.6

    /// The card's base: near-black in dark, white in light.
    var base: Color { isLight ? .white : Color(red: 0.075, green: 0.075, blue: 0.085) }

    /// A tint or glow opacity tuned for dark, softened for a light card so the colour reads as a wash, not a stain.
    func wash(_ darkOpacity: Double) -> Double { isLight ? darkOpacity * 0.6 : darkOpacity }

    /// A clean pastel of this colour's hue in HSB. Mixing a dark-tuned colour with white turns it grey instead.
    func pastel(_ colour: Color, saturation: CGFloat) -> Color {
        var hue: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(colour).getHue(&hue, saturation: &s, brightness: &b, alpha: &a)
        return Color(uiColor: UIColor(hue: hue, saturation: saturation, brightness: 1, alpha: 1))
    }

    /// A tint used as a foreground on the card (chevrons, small symbols): lifted in dark, deepened in light.
    func ink(_ tint: Color) -> Color { isLight ? ConfigureColour.deep(tint, 0.25) : ConfigureColour.lift(tint, 0.45) }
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
