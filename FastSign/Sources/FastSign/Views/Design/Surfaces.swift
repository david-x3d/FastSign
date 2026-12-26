import SwiftUI
import UIKit

/// The tinted cards, in light and dark. Dark is nearly black with some colour shining through, light is white with a
/// bit of colour at the top. Ask this instead of checking for dark mode everywhere.
struct TintedCardStyle {
    let scheme: ColorScheme

    var isLight: Bool { scheme == .light }

    static let washSaturation: CGFloat = 0.25
    static let washExtent: CGFloat = 0.6

    /// The card's base: near-black in dark, white in light.
    var base: Color { isLight ? .white : Color(red: 0.075, green: 0.075, blue: 0.085) }

    /// Less colour in light mode, or it looks like a stain.
    func wash(_ darkOpacity: Double) -> Double { isLight ? darkOpacity * 0.6 : darkOpacity }

    /// A light version of a colour. Mixing it with white only makes it grey.
    func pastel(_ colour: Color, saturation: CGFloat) -> Color {
        var hue: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(colour).getHue(&hue, saturation: &s, brightness: &b, alpha: &a)
        return Color(uiColor: UIColor(hue: hue, saturation: saturation, brightness: 1, alpha: 1))
    }

    /// The colour for small symbols: lighter in dark mode, darker in light.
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
    /// The edge of a card. In light mode there's a shadow too, or you can't see where it ends.
    func tintedCardEdge(_ shape: some InsettableShape) -> some View {
        modifier(TintedCardEdge(shape: shape))
    }
}
