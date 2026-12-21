import SwiftUI
import UIKit
import CoreText

/// FastSign design tokens. Midnight base: native components on #0a0a0a, lime only on the primary action
/// and live progress, black text on lime, Plex Mono only for machine data.
/// The accent in use, observed so every view that reads Theme.lime redraws when Settings changes it.
@MainActor @Observable
final class AccentState {
    static let shared = AccentState()
    var accent: Preferences.Accent = .lime
}

extension Preferences.Accent {
    // Fills stay light enough for black text (all over 11:1); deep shades are the light-mode text colour.
    var fillUI: UIColor {
        switch self {
        case .lime: UIColor(red: 196 / 255, green: 245 / 255, blue: 66 / 255, alpha: 1)
        case .mint: UIColor(red: 94 / 255, green: 234 / 255, blue: 212 / 255, alpha: 1)
        case .sky: UIColor(red: 125 / 255, green: 211 / 255, blue: 252 / 255, alpha: 1)
        case .lilac: UIColor(red: 196 / 255, green: 181 / 255, blue: 253 / 255, alpha: 1)
        case .pink: UIColor(red: 249 / 255, green: 168 / 255, blue: 212 / 255, alpha: 1)
        case .peach: UIColor(red: 253 / 255, green: 186 / 255, blue: 116 / 255, alpha: 1)
        }
    }
    var deepUI: UIColor {
        switch self {
        case .lime: UIColor(red: 79 / 255, green: 107 / 255, blue: 0, alpha: 1)
        case .mint: UIColor(red: 15 / 255, green: 118 / 255, blue: 110 / 255, alpha: 1)
        case .sky: UIColor(red: 3 / 255, green: 105 / 255, blue: 161 / 255, alpha: 1)
        case .lilac: UIColor(red: 109 / 255, green: 40 / 255, blue: 217 / 255, alpha: 1)
        case .pink: UIColor(red: 190 / 255, green: 24 / 255, blue: 93 / 255, alpha: 1)
        case .peach: UIColor(red: 194 / 255, green: 65 / 255, blue: 12 / 255, alpha: 1)
        }
    }
    var fill: Color { Color(uiColor: fillUI) }
}

enum Theme {
    /// The accent fill: brand lime unless the person picked another in Settings. Fill only (black text on it).
    /// Never as text on light backgrounds. Views reading it redraw when the accent changes (AccentState).
    @MainActor static var lime: Color { AccentState.shared.accent.fill }

    /// The accent as a foreground (ticks, small accents): the fill in dark, a deep shade in light (4.5:1 or
    /// more on white).
    @MainActor static var limeText: Color {
        let accent = AccentState.shared.accent
        return adaptive(dark: accent.fillUI, light: accent.deepUI)
    }

    /// Canvas: #0a0a0a in dark, grouped background in light.
    static var canvas: Color {
        adaptive(dark: UIColor(white: 10 / 255, alpha: 1), light: .systemGroupedBackground)
    }

    /// Cards and grouped rows: #1c1c1e in dark, white in light.
    static var card: Color {
        adaptive(dark: UIColor(red: 28 / 255, green: 28 / 255, blue: 30 / 255, alpha: 1),
                 light: .secondarySystemGroupedBackground)
    }

    /// Best Pick cards: a step above the canvas so the glow has somewhere to fade (#141414), in both appearances.
    static let pickCard = Color(white: 20 / 255)

    /// Quiet blocks on the canvas (Library's empty card): #141414 in dark, white in light.
    static var quietCard: Color {
        adaptive(dark: UIColor(white: 20 / 255, alpha: 1), light: .secondarySystemGroupedBackground)
    }

    /// Sheets (settings, certificates): grouped background, which iOS lifts to #1c1c1e in a dark sheet.
    static var sheet: Color { Color(UIColor.systemGroupedBackground) }

    /// Cards inside a sheet: white in light, a step above the sheet in dark, where Theme.card would vanish.
    static var sheetCard: Color { Color(UIColor.secondarySystemGroupedBackground) }

    /// Raised controls on cards (#2c2c2e).
    static var raised: Color {
        adaptive(dark: UIColor(red: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1), light: .tertiarySystemFill)
    }

    /// Hairlines and leaders only.
    static var hairline: Color {
        adaptive(dark: UIColor(white: 0.29, alpha: 1), light: UIColor(white: 0.78, alpha: 1))
    }

    /// iOS system red (dark), #FF453A.
    static let failure = Color(red: 1, green: 69 / 255, blue: 58 / 255)
    /// A warm amber for "worth knowing before you go on": stands apart from failure red and the lime action.
    /// Deepened in light mode, where the bright amber is unreadable on white (#B45309, 5:1).
    static var caution: Color {
        adaptive(dark: UIColor(red: 1, green: 200 / 255, blue: 60 / 255, alpha: 1),
                 light: UIColor(red: 180 / 255, green: 83 / 255, blue: 9 / 255, alpha: 1))
    }

    // Spacing
    static let margin: CGFloat = 16
    static let cardRadius: CGFloat = 26
    static let groupGap: CGFloat = 32

    // Springs
    static let smooth = Animation.smooth(duration: 0.5)
    static let snappy = Animation.snappy(duration: 0.35, extraBounce: 0.15)
    static let morph = Animation.bouncy(duration: 0.35)

    static func adaptive(dark: UIColor, light: UIColor) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

// MARK: - IBM Plex Mono (machine data only)

enum Mono {
    static let regular = "FastSignMono-Regular"
    static let medium = "FastSignMono-Medium"

    /// Registers the bundled Plex Mono files for this process. Call once at launch.
    static func registerFonts() {
        for name in [regular, medium] {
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
}

// MARK: - Shapes and surfaces

struct Squircle: Shape {
    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: min(rect.width, rect.height) * 0.2237, style: .continuous).path(in: rect)
    }
}

extension View {
    /// A grouped block's fill at the standard card radius.
    func cardBackground(_ fill: Color = Theme.card) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

/// The hairline between rows in a list or card.
struct RowSeparator: View {
    var leadingInset: CGFloat = 0

    var body: some View {
        Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5).padding(.leading, leadingInset)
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
        } else {
            Button(action: action) {
                Text(title)
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Capsule())
            }
            .buttonStyle(LimeCapsuleStyle())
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
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.black)
            // Solid lime, not tinted glass: black text on lime must stay at full contrast (15.5:1).
            .background(Capsule().fill(Theme.lime))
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

/// A slight shrink while pressed, for cards and other custom buttons.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Theme.snappy, value: configuration.isPressed)
    }
}

/// Glass for controls floating over artwork: system glass on iOS 26, thin material before.
private struct FloatingGlass<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

/// A secondary capsule action: system glass on iOS 26, a quiet capsule before.
private struct GlassAction: ViewModifier {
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
    /// Glass capsule for controls floating over artwork (Best Pick Get, close, share).
    func glassCapsule(interactive: Bool = true) -> some View {
        modifier(FloatingGlass(shape: Capsule(), interactive: interactive))
    }

    func glassCircle(interactive: Bool = true) -> some View {
        modifier(FloatingGlass(shape: Circle(), interactive: interactive))
    }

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

// MARK: - Headers

/// Tab root header: the large title and the + share one row, so there's no empty bar above the title.
/// `extra` sits before the + as another 44 pt glass circle (Library's settings gear), 8 pt apart. With `side`
/// the title is Discover's switch between its two halves instead. On Search, a glass X takes the +'s place and
/// leaves search for the last other tab.
struct PageHeader<Extra: View>: View {
    let title: String
    var side: Binding<DiscoverSide>? = nil
    var closesSearch = false
    @ViewBuilder var extra: () -> Extra
    @Environment(\.pageLayout) private var layout
    @Environment(AppModel.self) private var model
    @Environment(\.dismissSearch) private var dismissSearch

    var body: some View {
        HStack(alignment: .center) {
            if let side {
                TitleSwitch(side: side)
            } else {
                Text(title)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                extra()
                // On FastSign's half search takes the +'s place; sources and the other tabs keep the +.
                if closesSearch {
                    HeaderCircleButton(systemImage: "xmark", label: "Close search") {
                        dismissSearch()
                        model.leaveSearch()
                    }
                    .transition(.opacity)
                } else if side?.wrappedValue == .fastSign {
                    HeaderCircleButton(systemImage: "magnifyingglass", label: "Search") { model.tab = .search }
                        .transition(.opacity)
                } else {
                    AddMenu(style: .floating)
                        .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, layout.margin)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }
}

extension PageHeader where Extra == EmptyView {
    init(title: String, side: Binding<DiscoverSide>? = nil, closesSearch: Bool = false) {
        self.init(title: title, side: side, closesSearch: closesSearch) { EmptyView() }
    }
}

/// "FastSign  Sources": the bold word is the half on show, the regular grey one is a tap away. Weight carries the
/// state, so the grey word reads as somewhere to go rather than a disabled title. No swipe, so it never
/// fights the page's own sideways gestures. The start page chosen in Settings is named first.
struct TitleSwitch: View {
    @Binding var side: DiscoverSide
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Stacked in reading order from the accessibility sizes (or whenever one line won't fit beside the +), so
        // the order and meaning never change.
        if typeSize.isAccessibilitySize {
            stacked
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 18) { words }
                stacked
            }
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 0) { words }
    }

    @ViewBuilder private var words: some View {
        let first = model.prefs.startPage
        ForEach([first, first == .fastSign ? .sources : .fastSign], id: \.self) { word($0.title, $0) }
    }

    private func word(_ title: String, _ value: DiscoverSide) -> some View {
        let active = side == value
        return Button {
            guard !active else { return }
            withAnimation(Theme.snappy) { side = value }
        } label: {
            Text(title)
                .font(.largeTitle)
                .fontWeight(active ? .bold : .regular)
                .foregroundStyle(Color.primary.opacity(active ? 1 : 0.4))
                .contentTransition(.interpolate)
                .lineLimit(1)
                .fixedSize()
                // 8 pt of extra target on each side, at least 44 tall, without moving the word.
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .padding(.horizontal, -8)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? [.isSelected, .isHeader] : [])
        .accessibilityHint("Switches Discover between the FastSign catalogue and your sources")
    }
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
                // Not interactive: interactive glass inside a Button can swallow the first tap.
                .glassCircle(interactive: false)
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(label)
    }
}

struct SectionHeader: View {
    let title: String
    var chevron = false
    /// A quiet line on the right, on the title's baseline: what the section is, when the title alone doesn't say.
    var detail: String? = nil
    @Environment(\.pageLayout) private var layout

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title).font(.title2.bold())
            if chevron {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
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
        if mb >= 10 { return String(format: "%.0f MB", mb) }
        return String(format: "%.1f MB", mb)
    }

    /// "88 of 146 MB": the unit once, at the end, in the total's unit.
    static func part(_ received: Int64, of total: Int64) -> String {
        let totalMB = Double(total) / 1_000_000, receivedMB = Double(received) / 1_000_000
        if totalMB >= 1000 { return String(format: "%.2f of %.2f GB", receivedMB / 1000, totalMB / 1000) }
        if totalMB >= 10 { return String(format: "%.0f of %.0f MB", receivedMB, totalMB) }
        return String(format: "%.1f of %.1f MB", receivedMB, totalMB)
    }

    static func seconds(_ seconds: Double) -> String {
        String(format: seconds < 10 ? "%.1f s" : "%.0f s", seconds)
    }

    /// A build's age from its feed day ("2026-12-16"): "today", "yesterday", "3 days ago" for a week, then "12 Nov"
    /// this year and "Mar 2025" before it. The day is UTC on the server and read as a plain calendar day here, so
    /// it never shifts by a time zone. nil when the day is missing or unreadable.
    static func age(_ day: String, now: Date = .now) -> String? {
        let prefix = String(day.prefix(10))
        guard prefix.utf8.count == 10, prefix.components(separatedBy: "-").map({ $0.count }) == [4, 2, 2] else { return nil }
        let parts = prefix.split(separator: "-", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard parts.count == 3, parts[0] > 0, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let then = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day], from: then)
        guard check.year == parts[0], check.month == parts[1], check.day == parts[2] else { return nil }
        let today = calendar.startOfDay(for: now)
        guard then <= today else { return nil }
        let days = calendar.dateComponents([.day], from: then, to: today).day ?? 0
        switch days {
        case 0: return "today"
        case 1: return "yesterday"
        case 2..<7: return "\(days) days ago"
        default:
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_GB")
            format.timeZone = calendar.timeZone
            format.dateFormat = calendar.component(.year, from: then) == calendar.component(.year, from: today) ? "d MMM" : "MMM yyyy"
            return format.string(from: then)
        }
    }

    static func days(until date: Date, from now: Date = .now) -> Int {
        max(0, Calendar.current.dateComponents([.day], from: now, to: date).day ?? 0)
    }

    static func count(_ n: Int) -> String {
        n.formatted(.number)
    }
}
