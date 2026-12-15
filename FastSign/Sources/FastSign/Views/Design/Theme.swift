import SwiftUI
import UIKit
import CoreText

/// FastSign design tokens. Midnight base: native components on #0a0a0a, lime only on the primary action
/// and live progress, black text on lime, Plex Mono only for machine data.
enum Theme {
    /// Brand lime. Fill only (black text on it). Never as text on light backgrounds.
    static let lime = Color(red: 196 / 255, green: 245 / 255, blue: 66 / 255)

    /// Lime as a foreground (ticks, small accents): lime in dark, #4F6B00 in light (6.1:1 on white).
    static var limeText: Color {
        Color(UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 196 / 255, green: 245 / 255, blue: 66 / 255, alpha: 1)
            : UIColor(red: 79 / 255, green: 107 / 255, blue: 0, alpha: 1) })
    }

    /// Canvas: #0a0a0a in dark, grouped background in light.
    static var canvas: Color {
        Color(UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 10 / 255, alpha: 1)
            : UIColor.systemGroupedBackground })
    }

    /// Cards and grouped rows: #1c1c1e in dark, white in light.
    static var card: Color {
        Color(UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 28 / 255, green: 28 / 255, blue: 30 / 255, alpha: 1)
            : UIColor.secondarySystemGroupedBackground })
    }

    /// Best Pick cards: a step above the canvas so the glow has somewhere to fade (#141414), in both appearances.
    static let pickCard = Color(white: 20 / 255)

    /// Quiet blocks on the canvas (Library's empty card): #141414 in dark, white in light.
    static var quietCard: Color {
        Color(UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 20 / 255, alpha: 1)
            : UIColor.secondarySystemGroupedBackground })
    }

    /// Sheets (settings, certificates): grouped background, which iOS lifts to #1c1c1e in a dark sheet.
    static var sheet: Color { Color(UIColor.systemGroupedBackground) }
    /// Rows on a sheet: #2c2c2e in a dark sheet, white in light.
    static var sheetRow: Color { Color(UIColor.secondarySystemGroupedBackground) }

    /// Raised controls on cards (#2c2c2e).
    static var raised: Color {
        Color(UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1)
            : UIColor.tertiarySystemFill })
    }

    /// Hairlines and leaders only.
    static var hairline: Color {
        Color(UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.29, alpha: 1)
            : UIColor(white: 0.78, alpha: 1) })
    }

    static let failure = Color(red: 1, green: 0.27, blue: 0.23)

    // Spacing scale (DESIGN-RESEARCH rule 4)
    static let margin: CGFloat = 16
    static let cardRadius: CGFloat = 26
    static let groupGap: CGFloat = 32

    // Springs (rule 13)
    static let smooth = Animation.smooth(duration: 0.5)
    static let snappy = Animation.snappy(duration: 0.35, extraBounce: 0.15)
    static let morph = Animation.bouncy(duration: 0.35)
}

// MARK: - IBM Plex Mono (machine data only)

enum Mono {
    static let regular = "FastSignMono-Regular"
    static let medium = "FastSignMono-Medium"

    /// Registers the bundled Plex Mono files for this process. Call once at launch.
    static func registerFonts() {
        let names = ["FastSignMono-Regular", "FastSignMono-Medium"]
        for name in names {
            let url = Bundle.module.url(forResource: name, withExtension: "ttf")
                ?? Bundle.module.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts")
            guard let url else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// Plex Mono sized to sit 1pt under the adjacent SF text style.
    static func font(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        let size: CGFloat
        switch style {
        case .largeTitle: size = 33
        case .title: size = 27
        case .title2: size = 21
        case .title3: size = 19
        case .headline, .body: size = 16
        case .callout: size = 15
        case .subheadline: size = 14
        case .footnote: size = 13
        case .caption, .caption2: size = 12
        @unknown default: size = 16
        }
        return .custom(weight == .medium || weight == .semibold || weight == .bold ? medium : regular,
                       size: size, relativeTo: style)
    }

    static func font(size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(regular, size: size, relativeTo: style)
    }
}

extension View {
    /// Machine data: Plex Mono, secondary colour, one size under its neighbours.
    func monoData(_ style: Font.TextStyle = .body) -> some View {
        font(Mono.font(style)).foregroundStyle(.secondary)
    }
}

// MARK: - Shapes

struct Squircle: Shape {
    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: min(rect.width, rect.height) * 0.2237, style: .continuous).path(in: rect)
    }
}

// MARK: - Buttons

/// The one lime action per screen: full-width capsule, 17 semibold, black text.
/// iOS 26: the system's prominent glass button tinted lime. 17 to 25: a solid lime capsule.
struct PrimaryButton: View {
    let title: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        if !enabled {
            // Inert on purpose: a flat neutral capsule, not lime glass with the colour drained out.
            Button(action: action) {
                Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(InertCapsuleStyle())
            .disabled(true)
        } else if #available(iOS 26, *) {
            Button(action: action) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Color.black)
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(Theme.lime)
            .disabled(!enabled)
        } else {
            Button(action: action) {
                Text(title)
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Capsule())
            }
            .buttonStyle(LimeCapsuleStyle(enabled: enabled))
            .disabled(!enabled)
        }
    }
}

struct InertCapsuleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.tertiary)
            .background(Theme.raised.opacity(0.7), in: Capsule())
    }
}

struct LimeCapsuleStyle: ButtonStyle {
    var enabled = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Color.black : Color.secondary)
            // Solid lime, not tinted glass: black text on lime must stay at full contrast (15.5:1).
            .background(Capsule().fill(enabled ? Theme.lime : Theme.raised))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Theme.snappy, value: configuration.isPressed)
    }
}

/// Row Get: 30pt capsule, about 74pt wide, 15 semibold, neutral fill (lime is reserved for the screen's primary).
struct RowButtonStyle: ButtonStyle {
    /// On a tinted surface (a category cover) the capsule is 13 % white, so it takes the tint instead of greying it.
    var onTint = false
    /// The screen's one lime fill (Library's first Update, or Replace): solid lime, black text.
    var lime = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        let fill: AnyShapeStyle = lime && isEnabled ? AnyShapeStyle(Theme.lime)
            : onTint ? AnyShapeStyle(Color.white.opacity(0.13)) : AnyShapeStyle(Theme.raised)
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(lime && isEnabled ? AnyShapeStyle(Color.black) : AnyShapeStyle(.primary))
            .frame(minWidth: 74, minHeight: 30)
            .padding(.horizontal, 4)
            .background(fill, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Theme.snappy, value: configuration.isPressed)
    }
}

/// Glass capsule for controls floating over artwork (Best Pick Get, close, share).
struct GlassCapsule: ViewModifier {
    var interactive = true
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: .capsule)
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
        }
    }
}

extension View {
    func glassCapsule(interactive: Bool = true) -> some View { modifier(GlassCapsule(interactive: interactive)) }
    func glassCircle(interactive: Bool = true) -> some View { modifier(GlassCircle(interactive: interactive)) }
}

struct GlassCircle: ViewModifier {
    var interactive = true
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: .circle)
        } else {
            content.background(.ultraThinMaterial, in: Circle())
        }
    }
}

/// A secondary capsule action: system glass on iOS 26, a quiet capsule before.
struct GlassAction: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            content.buttonStyle(LegacyGlassStyle())
        }
    }
}

private struct LegacyGlassStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 16)
            .frame(minHeight: 36)
            .background(.ultraThinMaterial, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Theme.snappy, value: configuration.isPressed)
    }
}

extension View {
    func glassAction() -> some View { modifier(GlassAction()) }
}

/// Toolbar close: the system xmark glass button on iOS 26.
struct CloseButton: View {
    var systemImage = "xmark"
    var label = "Close"
    let action: () -> Void
    var body: some View {
        if #available(iOS 26, *), systemImage == "xmark" {
            Button(role: .close, action: action)
        } else {
            Button(action: action) { Image(systemName: systemImage) }
                .accessibilityLabel(label)
        }
    }
}

// MARK: - Page header

/// Tab root header: the large title and the + share one row, so there's no empty bar above the title.
/// `extra` sits before the + as another 44 pt glass circle (Library's settings gear), 8 pt apart.
struct PageHeader<Extra: View>: View {
    let title: String
    @ViewBuilder var extra: () -> Extra
    @Environment(\.pageLayout) private var layout
    var body: some View {
        HStack(alignment: .center) {
            Text(title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                extra()
                AddMenu(style: .floating)
            }
        }
        .padding(.horizontal, layout.margin)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }
}

extension PageHeader where Extra == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

/// A 44 pt glass circle with one symbol, the same as the header's +.
struct HeaderCircleButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                // Not interactive: interactive glass inside a Button can swallow the first tap (the gear needed two).
                .glassCircle(interactive: false)
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(label)
    }
}

// MARK: - Section header

struct SectionHeader: View {
    let title: String
    var chevron = false
    @Environment(\.pageLayout) private var layout
    var body: some View {
        HStack(spacing: 4) {
            Text(title).font(.title2.bold())
            if chevron {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, layout.margin)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Formatting

enum Fmt {
    static func size(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "" }
        let mb = Double(bytes) / 1_000_000
        if mb >= 1000 { return String(format: "%.2f GB", mb / 1000) }
        if mb >= 100 { return String(format: "%.0f MB", mb) }
        if mb >= 10 { return String(format: "%.0f MB", mb) }
        return String(format: "%.1f MB", mb)
    }

    /// "88 of 146 MB": the unit once, at the end, in the total's unit.
    static func part(_ received: Int64, of total: Int64) -> String {
        let t = Double(total) / 1_000_000, r = Double(received) / 1_000_000
        if t >= 1000 { return String(format: "%.2f of %.2f GB", r / 1000, t / 1000) }
        if t >= 10 { return String(format: "%.0f of %.0f MB", r, t) }
        return String(format: "%.1f of %.1f MB", r, t)
    }

    static func seconds(_ s: Double) -> String {
        s < 10 ? String(format: "%.1f s", s) : String(format: "%.0f s", s)
    }

    static func days(until date: Date, from now: Date = .now) -> Int {
        max(0, Calendar.current.dateComponents([.day], from: now, to: date).day ?? 0)
    }

    static func count(_ n: Int) -> String {
        n.formatted(.number)
    }
}
