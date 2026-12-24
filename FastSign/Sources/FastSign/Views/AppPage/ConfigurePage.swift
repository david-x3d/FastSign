import SwiftUI

/// Configure, "the print": the stacked icon, one tinted card that says what Get installs (which build, where from,
/// how big, which iOS), what else the build carries and what it is, and one quiet Get.
struct ConfigurePage: View {
    let ctx: AppPageContext
    let suggestion: CertificateIDChoice?
    @Binding var selectedCertificateID: CertificateIDChoice?
    @ViewState private var tweakSheet: TweakInfo?
    @ViewState private var picking = false
    /// Drives the card separately from `picking`: the sheet's binding only clears once it has fully gone, so the
    /// close button and a pick bring the card back as the sheet starts to leave.
    @ViewState private var cardAway = false
    @Environment(\.pageLayout) private var layout
    @Environment(AppModel.self) private var model

    var body: some View {
        let choices = ConfigureChoices(ctx: ctx)
        let info = BuildInfo(ctx: ctx)
        let tint = ctx.tint
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero(tweaks: info.tweaks, tint: tint)
                ConfigurePrint(ctx: ctx, choices: choices, tint: tint, open: { cardAway = true; picking = true })
                    .padding(.horizontal, layout.margin + 4)
                    .padding(.top, 28)
                    // Steps back while the picker is up (its edge would sit right on top of the card) and returns
                    // as the sheet leaves.
                    .opacity(cardAway ? 0 : 1)
                    .scaleEffect(cardAway ? 0.97 : 1, anchor: .top)
                    .blur(radius: cardAway ? 6 : 0)
                    .animation(.smooth(duration: cardAway ? 0.35 : 0.25), value: cardAway)
                if let suggestion {
                    CertificateIDCard(choice: suggestion, selection: $selectedCertificateID)
                        .padding(.horizontal, layout.margin + 4)
                        .padding(.top, 18)
                }
                ConfigureInfo(info: info, tint: tint, open: openTweak)
                    .padding(.horizontal, layout.margin + 4)
                    .padding(.top, 18)
            }
            .padding(.bottom, 24)
            .animation(Theme.smooth, value: ctx.build.id)
        }
        .scrollIndicators(.never)
        // The bar's scroll-edge effect blurs the glow behind it into a flat band with a hard bottom edge.
        .toolbarBackground(.hidden, for: .navigationBar)
        .modifier(NoTopEdgeEffect())
        #if DEBUG
        // `-FSScrollEnd YES` opens the page scrolled to the bottom, for screenshots of the full page.
        .defaultScrollAnchor(UserDefaults.standard.bool(forKey: "FSScrollEnd") ? .bottom : nil)
        #endif
        .safeAreaInset(edge: .bottom, spacing: 0) {
            dock(tint: tint, attention: info.attention)
        }
        .sheet(item: $tweakSheet) { TweakDetailSheet(tweak: $0, tint: tint) }
        .sheet(isPresented: $picking) {
            ConfigurePicker(ctx: ctx, choices: choices, tint: tint, leaving: { cardAway = false })
        }
        .onChange(of: picking) { _, open in if !open { cardAway = false } }
        #if DEBUG
        .task { if UserDefaults.standard.integer(forKey: "FSPicker") > 0 { try? await Task.sleep(for: .seconds(1.5)); cardAway = true; picking = true } }
        .task {
            // `-FSTweakDetail <index>` opens one tweak's sheet after launch, for screenshots.
            let defaults = UserDefaults.standard
            if let raw = defaults.string(forKey: "FSTweakDetail"), let index = Int(raw) {
                try? await Task.sleep(for: .seconds(1.5))
                let shown = ctx.tweaks(of: ctx.build).shown
                if shown.indices.contains(index) { openTweak(shown[index]) }
            }
        }
        #endif
    }

    // MARK: Hero

    private func hero(tweaks: BuildTweaks, tint: Color) -> some View {
        var style = model.prefs.heroStyle
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "FSHero"),
           let forced = Preferences.HeroStyle(rawValue: raw) {
            style = forced
        }
        #endif
        return ConfigureHero(style: style, url: ctx.iconURL, data: ctx.iconPNG, tint: tint,
                             name: ctx.appName, subtitle: subtitle, layers: tweaks.shown.count >= 2 ? 2 : 1)
            .padding(.horizontal, layout.margin)
            .background(alignment: .top) { ConfigureHeroGlow(tint: tint) }
    }

    private var subtitle: Text {
        let version = Text(ctx.build.version).font(Mono.font(.subheadline))
        guard let age = ctx.age(of: ctx.build) else { return version }
        return version + Text("  ·  \(age)")
    }

    private func openTweak(_ tweak: TweakInfo) {
        guard tweak.hasDetail else { return }
        tweakSheet = tweak
    }

    // MARK: Get

    private func dock(tint: Color, attention: [PreflightCheck]) -> some View {
        ConfigureGetBar {
            ConfigureAttention(checks: attention)
            ConfigureGetButton(build: ctx.build, blocked: ctx.blocked, tint: tint,
                               choice: selectedCertificateID == suggestion ? suggestion : nil)
        }
    }
}

/// The app's colour pooled behind the icon, on top of the page's own wash.
struct ConfigureHeroGlow: View {
    let tint: Color

    var body: some View {
        // The frame spans the whole radius both ways, so the glow has faded out before any edge: a shorter frame
        // cut it off in a hard line just under the status bar.
        let reach: CGFloat = 230
        RadialGradient(colors: [tint.opacity(0.42), tint.opacity(0.12), .clear], center: .center,
                       startRadius: 0, endRadius: reach)
            .frame(height: reach * 2)
            .offset(y: 25 - reach)
            .allowsHitTesting(false)
    }
}

/// The one line above Get: what stops it, or else what to know first.
struct ConfigureAttention: View {
    let checks: [PreflightCheck]

    var body: some View {
        if let check = checks.first(where: { $0.level == .blocker }) ?? checks.first(where: { $0.level == .warning }) {
            HStack(spacing: 6) {
                Image(systemName: check.level == .blocker ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
                Text(check.detail ?? "\(check.label): \(check.value)").lineLimit(2)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(check.level == .blocker ? Theme.failure : Theme.caution)
            .multilineTextAlignment(.center)
        }
    }
}

/// The bar pinned to the bottom of the page: Get, with the content fading out behind it.
struct ConfigureGetBar<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.pageLayout) private var layout

    var body: some View {
        VStack(spacing: 10) { content }
            .padding(.horizontal, layout.margin + 4)
            .padding(.top, 22)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity)
            .background {
                LinearGradient(stops: [.init(color: Theme.canvas.opacity(0), location: 0), .init(color: Theme.canvas.opacity(0.92), location: 0.32),
                                       .init(color: Theme.canvas, location: 0.6)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
    }
}

/// iOS 26+: no scroll-edge effect under the bar; the floating glass buttons need nothing behind them.
struct NoTopEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

// MARK: - The print

/// One tinted card: which build (a menu when there is a choice), then where it comes from, its size and the
/// iOS it needs. Fine outlines in the corner echo the icon's glass plates.
struct ConfigurePrint: View {
    let ctx: AppPageContext
    let choices: ConfigureChoices
    let tint: Color
    var open: () -> Void = {}
    @Environment(\.tintedCard) private var card
    /// The card's text inset; the tweaks below line up with it rather than with the card's outer edge.
    static let inset: CGFloat = 18
    static let radius: CGFloat = 18

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        let light = card.isLight
        VStack(alignment: .leading, spacing: 0) {
            picker
                .padding(.horizontal, Self.inset)
                .padding(.top, 16)
                .padding(.bottom, 15)
            Rectangle().fill(Color.primary.opacity(0.13)).frame(height: 0.5).padding(.horizontal, Self.inset)
            facts
                .padding(.horizontal, Self.inset)
                .padding(.vertical, 14)
        }
        .background {
            ZStack {
                card.base
                LinearGradient(colors: [tint.opacity(card.wash(0.26)), tint.opacity(card.wash(0.04))], startPoint: .topTrailing, endPoint: .bottomLeading)
                LinearGradient(colors: [.white.opacity(0.05), .clear], startPoint: .leading, endPoint: .trailing)
                Color.clear.overlay(alignment: .topTrailing) {
                    ConfigureEtch(colour: card.ink(tint).opacity(light ? 0.6 : 1))
                        .frame(width: 139, height: 129)
                        .offset(x: 26, y: -20)
                }
            }
            .clipShape(shape)
        }
        .tintedCardEdge(shape)
    }

    // MARK: Which build

    @ViewBuilder private var picker: some View {
        let flavour = choices.currentFlavour
        let pick = choices.currentIsRecommended
        let choosable = choices.flavours.count > 1 || choices.showsEditions
        if choosable {
            Button(action: open) { pickerLabel(flavour, chevron: true, pick: pick) }
                .buttonStyle(.plain)
                .sensoryFeedback(.selection, trigger: ctx.build.id)
        } else {
            pickerLabel(flavour, chevron: false, pick: pick)
        }
    }

    private func pickerLabel(_ flavour: ConfigureChoices.Flavour?, chevron: Bool, pick: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Build")
                .font(.subheadline)
                .foregroundStyle(Color.primary.opacity(0.7))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(flavour?.name ?? ctx.title(of: ctx.build))
                    .font(.system(size: 25, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let version = flavour?.version ?? ownVersion {
                    Text(version)
                        .font(.custom(Mono.regular, size: 18, relativeTo: .title3))
                        .foregroundStyle(Color.primary.opacity(0.85))
                        .lineLimit(1)
                }
                if pick {
                    Image(systemName: "star.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(card.isLight ? ConfigureGold.deep : ConfigureGold.star)
                        .accessibilityLabel("FastSign pick")
                }
                if chevron {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(card.ink(tint))
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
            }
            if choices.showsEditions, let extra = extraLine {
                Text(extra)
                    .font(.subheadline)
                    .foregroundStyle(Color.primary.opacity(0.6))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// This build's own tweak version ("1.2.2"), from its title.
    private var ownVersion: String? {
        NameCleaner.label(rawName: ctx.build.rawName, groupName: ctx.group.name, source: ctx.build.sourceName)?.version
    }

    /// What sets this edition apart in words a person cares about; uploader names and iOS (shown below) stay out.
    private var extraLine: String? {
        let raw = ctx.build.rawName.lowercased()
        var parts: [String] = []
        if raw.contains("bonus") { parts.append("Bonus tweaks") }
        if raw.contains("no plugins") { parts.append("No plugins") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Facts

    private var facts: some View {
        let b = ctx.build
        let source = ConfigureChoices.source(b)
        let cells: [(String, String)] = [
            ("From", source.isEmpty ? "Unknown" : source),
            ("Size", b.size.flatMap { $0 > 0 ? Fmt.size($0) : nil } ?? "Unknown"),
            ("Needs", b.minOS.flatMap { $0.isEmpty ? nil : "iOS \(Self.short($0))+" } ?? "Any iOS"),
        ]
        return HStack(alignment: .top, spacing: 8) {
            ForEach(Array(cells.enumerated()), id: \.offset) { i, cell in
                VStack(alignment: i == 0 ? .leading : i == 1 ? .center : .trailing, spacing: 2) {
                    Text(cell.0).font(.footnote).foregroundStyle(Color.primary.opacity(0.6))
                    Text(cell.1).font(.system(size: 15.5, weight: .medium)).foregroundStyle(Color.primary.opacity(0.95)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: i == 0 ? .leading : i == 1 ? .center : .trailing)
            }
        }
    }

    /// "17.0" reads as "17", "16.1" stays.
    static func short(_ os: String) -> String { os.hasSuffix(".0") ? String(os.dropLast(2)) : os }
}

/// Fine rounded outlines fanned like the hero's plates.
struct ConfigureEtch: View {
    let colour: Color
    var strength: Double = 0.42
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<19, id: \.self) { i in
                let k = CGFloat(i)
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(colour, lineWidth: 0.9)
                    .frame(width: 81, height: 81)
                    .rotationEffect(.degrees(Double(k) * 2.7 - 22))
                    .offset(x: 54 - k * 1.9, y: k * 2.1)
                    .opacity(1 - Double(k) * 0.033)
            }
        }
        .frame(width: 139, height: 129, alignment: .topLeading)
        .opacity(strength)
        .drawingGroup()
        .allowsHitTesting(false)
    }
}

// MARK: - The stacked icon

/// The real icon, tilted and lifted off the page with a thickness made of itself, over one or two glass plates in
/// the icon's colour. It floats gently; a second plate slides in when the build adds more than one tweak.
struct IconStack: View {
    let url: URL?
    var data: Data?
    let tint: Color
    let layers: Int
    var pressed: Bool = false
    /// The groundhog easter egg, when it is out: its body behind the icon's back edge and its claws over it.
    var peek: GroundhogPeek?
    @ViewState private var float = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let side: CGFloat = 118
    /// Tipped onto `plane` about the icon's centre.
    private var tilt: CGAffineTransform {
        let half = side / 2
        return CGAffineTransform(translationX: -half, y: -half)
            .concatenating(Self.plane)
            .concatenating(CGAffineTransform(translationX: half, y: half))
    }

    /// Press-in snaps; the release springs back, without overshoot when Reduce Motion is on.
    private var pressAnimation: Animation {
        if pressed { return .snappy(duration: 0.09) }
        return reduceMotion ? .smooth(duration: 0.18) : .spring(duration: 0.3, bounce: 0.3)
    }

    var body: some View {
        // Pressed like a key: the lowest plate stays put and the gaps above it close, so the icon travels furthest
        // and the plate under it about half as far.
        let spread: CGFloat = pressed ? 0.7 : 1
        let plateBottom: CGFloat = 116
        let plateGap: CGFloat = pressed ? 13 : 19
        let topPlateY = layers >= 2 ? plateBottom - plateGap : plateBottom - 19
        let frontY: CGFloat = topPlateY - (pressed ? 16 : 23)
        ZStack {
            // Light pooled under the stack tightens and brightens as the plates close.
            Ellipse()
                .fill(tint.opacity(pressed ? 0.72 : 0.55))
                .frame(width: pressed ? 162 : 190, height: pressed ? 58 : 70)
                .blur(radius: pressed ? 26 : 30)
                .position(x: 130, y: pressed ? 130 : 128)

            ForEach(0..<2, id: \.self) { i in
                let shown = i >= 2 - layers
                plate(y: i == 0 ? plateBottom : topPlateY)
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown ? 0 : 14)
            }

            Group {
                if let peek { groundhogBody(peek, frontY: frontY) }
                ForEach(0..<7, id: \.self) { i in
                    AppIcon(url: url, data: data, size: side)
                        .brightness(-0.18 - Double(i) * 0.03)
                        .saturation(0.9)
                        .transformEffect(tilt)
                        .position(x: 130, y: frontY + 2 + CGFloat(6 - i) * spread)
                }
                AppIcon(url: url, data: data, size: side)
                    .overlay { Squircle().stroke(.white.opacity(0.55), lineWidth: 1) }
                    .overlay {
                        Squircle().fill(LinearGradient(colors: [.white.opacity(0.22), .clear], startPoint: .topLeading,
                                                       endPoint: .center))
                    }
                    .transformEffect(tilt)
                    .position(x: 130, y: frontY)
                if let peek { groundhogPaws(peek, frontY: frontY) }
            }
            .offset(y: float ? -4 : 3)
        }
        .frame(width: 260, height: 176)
        .animation(.spring(duration: 0.55, bounce: 0.3), value: layers)
        .animation(pressAnimation, value: pressed)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true)) { float = true }
        }
        .accessibilityHidden(true)
    }

    /// Tipped back and turned a little. The signing screen lays its picture on the same one.
    nonisolated static let plane = CGAffineTransform(a: 1.08, b: -0.28, c: 0.49, d: 0.67, tx: 0, ty: 0)

    // MARK: Groundhog

    /// Where along the icon's back (top-left) edge it climbs, 0 at the left corner to 1 at the top corner, and how
    /// far inside that edge its paws land, past the squircle's rounding.
    private static let groundhogAlong: CGFloat = 0.5
    private static let groundhogInset: CGFloat = 2

    /// That point on the back edge in this view's space, and the edge's slope.
    private func backEdge(frontY: CGFloat) -> (point: CGPoint, angle: Angle) {
        let half = side / 2
        let a = CGPoint(x: -half, y: -half).applying(Self.plane), b = CGPoint(x: half, y: -half).applying(Self.plane)
        let t = Self.groundhogAlong
        let point = CGPoint(x: 130 + a.x + (b.x - a.x) * t, y: frontY + a.y + (b.y - a.y) * t + Self.groundhogInset)
        return (point, .radians(atan2(b.y - a.y, b.x - a.x)))
    }

    private func groundhogBody(_ peek: GroundhogPeek, frontY: CGFloat) -> some View {
        let edge = backEdge(frontY: frontY)
        return GroundhogBody(peek: peek)
            .rotationEffect(edge.angle, anchor: .bottom)
            .position(x: edge.point.x, y: edge.point.y - GroundhogBody.window.height / 2)
    }

    private func groundhogPaws(_ peek: GroundhogPeek, frontY: CGFloat) -> some View {
        let edge = backEdge(frontY: frontY)
        // Lined up with the body: the picture's edge line on the icon's edge, turned about that same point.
        return GroundhogPaws(peek: peek)
            .rotationEffect(edge.angle, anchor: GroundhogPaws.grip)
            .position(x: edge.point.x, y: edge.point.y + GroundhogPaws.height * (0.5 - GroundhogPaws.grip.y))
    }

    private func plate(y: CGFloat) -> some View {
        let rim = LinearGradient(colors: [ConfigureColour.lift(tint, 0.6), tint, ConfigureColour.lift(tint, 0.75), tint.opacity(0.6)],
                                 startPoint: .leading, endPoint: .trailing)
        return ZStack {
            Squircle()
                .fill(LinearGradient(colors: [tint.opacity(0.95), ConfigureColour.deep(tint, 0.45).opacity(0.9), tint.opacity(0.85)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { Squircle().stroke(rim, lineWidth: 0.8) }
                .offset(y: 3)
            Squircle()
                .fill(ConfigureColour.deep(tint, 0.8).opacity(0.55))
                .overlay { Squircle().stroke(rim, lineWidth: 1.3) }
        }
        .frame(width: side, height: side)
        .transformEffect(tilt)
        .position(x: 130, y: y)
    }
}

// MARK: - Get: graphite, the one lime glyph

struct ConfigureGetButton: View {
    @Environment(AppModel.self) private var model
    let build: CatalogueBuild
    var blocked: Bool
    let tint: Color
    let choice: CertificateIDChoice?

    var body: some View {
        let action = model.pageAction(for: build, choice: choice)
        let failed = model.session(for: build.bundleID)?.failure != nil && !model.showInstallSheet
        ZStack {
            switch action {
            case _ where failed:
                // It failed while its screen was hidden: this is the way to the reason and Try Again.
                face("Didn't install. See why", symbol: "exclamationmark.circle", enabled: true) { model.showInstallSheet = true }
            case .progress:
                Group {
                    if let session = model.session(for: build.bundleID) {
                        ConfigureLiveProgress(session: session, tint: tint)
                    } else {
                        ConfigureProgress(progress: 0, label: "Preparing", tint: tint)
                    }
                }
                .onTapGesture { model.showInstallSheet = true }
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            case .reinstall:
                face("Reinstall", symbol: "arrow.clockwise", enabled: !blocked) { model.get(build, using: choice) }
            case .open:
                face("Open", symbol: nil, enabled: true) {
                    if let choice, let app = model.certificateRecord(choice.id) { model.open(app) }
                    else { model.open(build.bundleID) }
                }
            case .update:
                face("Update", symbol: "arrow.clockwise", enabled: !blocked) { model.get(build, using: choice) }
            case .get:
                face("Get", symbol: "icloud.and.arrow.down", enabled: !blocked) { model.get(build, using: choice) }
            case .blocked:
                face("Another install is running", symbol: nil, enabled: false) {}
            }
        }
        .animation(Theme.morph, value: action)
    }

    private func face(_ title: String, symbol: String?, enabled: Bool, action: @escaping () -> Void) -> some View {
        ConfigureGetFace(title: title, symbol: symbol, enabled: enabled, action: action)
    }
}

/// The button itself, wherever it's pinned.
struct ConfigureGetFace: View {
    let title: String
    let symbol: String?
    let enabled: Bool
    let action: () -> Void
    @Environment(\.tintedCard) private var card

    var body: some View {
        let light = card.isLight
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.limeText)
                        .accessibilityHidden(true)
                }
                Text(title).font(.headline).multilineTextAlignment(.center)
            }
            .foregroundStyle(Color.primary)
            // Only the words dim: a see-through button would show the page scrolling behind it.
            .opacity(enabled ? 1 : 0.45)
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background {
                shape
                    .fill(light
                          ? LinearGradient(colors: [.white, .white], startPoint: .top, endPoint: .bottom)
                          : LinearGradient(colors: [Color(white: 0.215), Color(white: 0.19)], startPoint: .top, endPoint: .bottom))
            }
            .tintedCardEdge(shape)
            .contentShape(shape)
        }
        .buttonStyle(ConfigurePress())
        .disabled(!enabled)
        .sensoryFeedback(.impact(weight: .light), trigger: title)
    }
}

private struct ConfigurePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

private struct ConfigureLiveProgress: View {
    let session: InstallSession
    let tint: Color

    var body: some View {
        ConfigureProgress(progress: session.progress, label: label, tint: tint)
    }

    private var label: String {
        for step in InstallSession.Step.allCases where session.state(of: step) == .active {
            return session.label(for: step)
        }
        return session.label(for: .sign)
    }
}

/// Get filling up in place: a lighter graphite sweeps across the button.
private struct ConfigureProgress: View {
    var progress: Double
    var label: String
    let tint: Color
    @Environment(\.tintedCard) private var card

    var body: some View {
        let light = card.isLight
        content
            .foregroundStyle(Color.primary)
            // Get's own padding and height, so the button doesn't change size when it starts.
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: light ? 0.9 : 0.16))
                        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: light ? 0.8 : 0.27))
                            .frame(width: max(54, geo.size.width * progress))
                    }
                    .animation(.linear(duration: 0.25), value: progress)
                }
            }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(progress * 100)) percent")
    }

    private var content: some View {
        HStack(spacing: 8) {
            Text(label).font(.headline)
            Text("\(Int((progress * 100).rounded()))%")
                .font(Mono.font(.headline, weight: .medium))
                .contentTransition(.numericText(value: progress))
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Flavours and editions

// MARK: - Small pieces

/// FastSign's pick: a warm gold used only for the hand-picked build.
enum ConfigureGold {
    static let star = Color(red: 0.98, green: 0.80, blue: 0.38)
    static let deep = Color(red: 0.80, green: 0.56, blue: 0.16)
}

enum ConfigureColour {
    /// Towards white by `amount` (0...1).
    static func lift(_ colour: Color, _ amount: CGFloat) -> Color { mix(colour, with: .white, amount) }
    /// Towards black by `amount` (0...1).
    static func deep(_ colour: Color, _ amount: CGFloat) -> Color { mix(colour, with: .black, amount) }

    private static func mix(_ colour: Color, with other: UIColor, _ amount: CGFloat) -> Color {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        UIColor(colour).getRed(&r, green: &g, blue: &b, alpha: &a)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return Color(red: r + (r2 - r) * amount, green: g + (g2 - g) * amount, blue: b + (b2 - b) * amount)
    }
}

