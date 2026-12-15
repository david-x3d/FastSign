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

/// The one lime action per screen: 50pt capsule, 17 semibold, black text.
struct PrimaryButton: View {
    let title: String
    var systemImage: String? = nil
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(title)
            } icon: {
                if let systemImage { Image(systemName: systemImage) }
            }
            .labelStyle(.titleOnly)
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(Capsule())
        }
        .buttonStyle(LimeCapsuleStyle(enabled: enabled))
        .disabled(!enabled)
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
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(minWidth: 74, minHeight: 30)
            .padding(.horizontal, 4)
            .background(Theme.raised, in: Capsule())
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

struct GlassCircle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content.background(.ultraThinMaterial, in: Circle())
        }
    }
}

extension View {
    func glassCapsule(interactive: Bool = true) -> some View { modifier(GlassCapsule(interactive: interactive)) }
    func glassCircle() -> some View { modifier(GlassCircle()) }
}

/// Glass controls that sit together merge and morph as one layer on iOS 26.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content
    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

/// A round glass icon button (close, back, share) for full-screen surfaces without a navigation bar.
struct GlassIconButton: View {
    let systemImage: String
    var label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassCircle()
        .accessibilityLabel(label)
    }
}

// MARK: - Section header

struct SectionHeader: View {
    let title: String
    var chevron = false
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
        .padding(.horizontal, Theme.margin)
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
