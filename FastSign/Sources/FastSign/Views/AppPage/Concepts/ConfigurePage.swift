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

/// The app's builds as people think of them: flavours (the tweak line, or the plain app), each with editions
/// told apart by what the uploader changed ("Bonus Tweaks · Drifty", "iOS 15+", "Not patched"), then by app
/// version and source when the names say nothing.
struct ConfigureChoices {
    struct Edition: Identifiable {
        /// The exact build the row installs: the selected upload when it belongs here, else a safe default.
        let build: CatalogueBuild
        var label: String
        let detail: String
        /// Cleaned name and tweak version, kept for catalogue version ordering.
        let nameLabel: NameCleaner.Label?
        /// Every upload in this row. More than one only when their full SHA-256 is valid and identical.
        let builds: [CatalogueBuild]
        var id: String { build.id }
        /// True when this row contains the exact upload FastSign marks as its pick.
        var isPick: Bool { builds.contains { $0.pickNote != nil } }
    }
    struct Flavour: Identifiable {
        let id: String
        /// The name on the card: "YTKACE" and "1.2.2" (nil when editions differ), or the app itself for the plain line.
        let name: String
        let version: String?
        var editions: [Edition]
        let detail: String
        /// FastSign's hand-picked build for this app lives in this flavour (keeps picked flavours first).
        var isPick: Bool = false
        /// FastSign's exact recommended edition in this flavour, if it has one.
        var recommended: Edition? { newest(editions.filter(\.isPick)) }
        /// Whether this is that exact edition, not just another build in the same flavour.
        func isRecommended(_ edition: Edition) -> Bool { recommended?.id == edition.id }
        /// True when any row carries more than one verified-identical download.
        var hasMultipleSources: Bool { editions.contains { $0.builds.count > 1 } }
        /// App versions, not uploads. With only one, how many copies of it there are.
        var versionCountLabel: String {
            let versions = Set(editions.map(\.build.version)).count
            if versions == 1, editions.count > 1 { return "\(editions.count) copies" }
            return versions == 1 ? "1 version" : "\(versions) versions"
        }
        /// The hand-picked edition when it runs here, else the newest runnable edition by catalogue version order.
        var best: Edition {
            let runnable = editions.filter { AppGroup.runsHere($0.build) }
            if let pick = newest(runnable.filter(\.isPick)) { return pick }
            if let newestRunnable = newest(runnable) { return newestRunnable }
            if let pick = newest(editions.filter(\.isPick)) { return pick }
            return newest(editions) ?? editions[0]
        }
        /// The newest edition this iPhone can run, else the newest by catalogue version order.
        var preferred: Edition { newest(editions.filter { AppGroup.runsHere($0.build) }) ?? newest(editions) ?? editions[0] }

        private static func system(_ build: CatalogueBuild) -> Int { namedSystem(build).flatMap { Int($0) } ?? .max }

        private func newest(_ list: [Edition]) -> Edition? {
            var result: Edition?
            for edition in list {
                if let best = result {
                    let ahead = AppGroup.fresher(edition.build, edition.nameLabel, than: best.build, best.nameLabel)
                    let behind = AppGroup.fresher(best.build, best.nameLabel, than: edition.build, edition.nameLabel)
                    // The same version, with one made for an older iOS: the ordinary one leaves nothing out.
                    if ahead || !behind && Self.system(edition.build) > Self.system(best.build) { result = edition }
                } else {
                    result = edition
                }
            }
            return result
        }
    }

    struct VersionSource: Identifiable {
        let build: CatalogueBuild
        let label: String
        let isCurrent: Bool
        var id: String { build.id }
    }
    struct TechnicalDetail: Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }
    struct VersionRow: Identifiable {
        let edition: Edition
        let appVersion: String
        let tweakVersion: String?
        let marks: [String]
        let source: String?
        let age: String?
        let incompatibleOS: String?
        let size: String
        let isRecommended: Bool
        let isCurrent: Bool
        let sources: [VersionSource]
        let technical: [TechnicalDetail]
        var id: String { edition.build.id }
        /// The quiet second line: tweak version, meaningful marks, source only when needed, then age.
        var secondaryLine: String {
            var parts: [String] = []
            if let tweakVersion, !tweakVersion.isEmpty { parts.append(tweakVersion) }
            parts.append(contentsOf: marks)
            if let source, !source.isEmpty { parts.append(source) }
            if let age, !age.isEmpty { parts.append(age) }
            return parts.joined(separator: " · ")
        }
        var technicalSummary: String { technical.map { "\($0.label): \($0.value)" }.joined(separator: "\n") }
    }
    private struct Draft {
        var edition: Edition
        var baseMarks: [String]
        var compatibility: String?
        var extraMarks: [String]
        var sourceShown: Bool
        var age: String?
        var incompatibleOS: String?
        var size: String
        var appVersion: String
        var source: String
        var tweakVersion: String?
        var signature: String {
            [appVersion, tweakVersion ?? "", baseMarks.joined(separator: "|"), extraMarks.joined(separator: "|"),
             sourceShown ? source : "", age ?? "", incompatibleOS ?? "", size].joined(separator: "\t")
        }
        func shows(_ value: String) -> Bool {
            let key = value.lowercased()
            let fields = [appVersion, tweakVersion ?? "", age ?? "", incompatibleOS ?? "", size] + baseMarks + extraMarks
                + (sourceShown ? [source] : [])
            return fields.contains { $0.lowercased() == key }
        }
    }

    var flavours: [Flavour] = []
    var currentFlavour: Flavour?
    var currentEdition: Edition?
    var anyTweaks = false
    var plainOnly = false
    /// The exact selected build ID, kept stable through grouping and refreshes.
    let selectedID: String
    private let versionNow: Date

    var showsEditions: Bool {
        guard let flavour = currentFlavour else { return false }
        return flavour.editions.count > 1 || flavour.hasMultipleSources
    }
    var showsCard: Bool { flavours.count > 1 || showsEditions }
    var editionTitle: String { plainOnly ? "Version" : "Edition" }

    init(ctx: AppPageContext, now: Date = .now) {
        let selected = ctx.build
        selectedID = selected.id
        versionNow = now
        let group = ctx.group
        var seen = Set<String>()
        var lines: [String: [CatalogueBuild]] = [:]
        var order: [String] = []
        var names: [String: NameCleaner.Label?] = [:]
        for build in group.builds {
            // Build IDs are the identity: uploader labels can repeat across distinct downloads.
            guard seen.insert(build.id).inserted else { continue }
            let label = NameCleaner.label(rawName: build.rawName, groupName: group.name, source: build.sourceName)
            let line = label?.name.lowercased() ?? ""
            if lines[line] == nil { order.append(line); names[line] = label }
            lines[line, default: []].append(build)
            if !anyTweaks, !BuildTweaks(build).isEmpty { anyTweaks = true }
        }
        plainOnly = order == [""]

        for line in order {
            let builds = lines[line] ?? []
            let label = names[line] ?? nil
            // One tweak version across the flavour: it goes in the flavour's name. Several: each edition says its own.
            let versions = Set(builds.map { NameCleaner.label(rawName: $0.rawName, groupName: group.name, source: $0.sourceName)?.version ?? "" })
            let sharedVersion = versions.count == 1 ? label?.version : nil
            var grouped: [[CatalogueBuild]] = []
            var byHash: [String: Int] = [:]
            for build in builds {
                let hash = Self.validSHA256(build)
                if let hash, let existing = byHash[hash] {
                    grouped[existing].append(build)
                } else {
                    if let hash { byHash[hash] = grouped.count }
                    grouped.append([build])
                }
            }
            var editions = grouped.map { members -> Edition in
                let build = Self.representative(members, selectedID: selected.id)
                let own = NameCleaner.label(rawName: build.rawName, groupName: group.name, source: build.sourceName)
                var parts = Self.marks(build.rawName)
                if sharedVersion == nil, let version = own?.version { parts.insert(version, at: 0) }
                if plainOnly { parts.insert(build.version, at: 0) }
                let detail = [group.name + " " + build.version, Self.source(build), Fmt.age(build.date, now: now)]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                return Edition(build: build, label: parts.isEmpty ? "Standard" : parts.joined(separator: " · "),
                               detail: detail, nameLabel: own, builds: members)
            }
            // Same name twice: app version, source, iOS, date and build number tell them apart.
            // Distinct build IDs are never dropped, only given a unique label.
            let extras: [(CatalogueBuild) -> String] = [
                { $0.version },
                { Self.source($0) },
                { $0.minOS.map { "iOS \($0)+" } ?? "" },
                { Fmt.age($0.date, now: now) == nil ? "" : $0.date },
                { $0.facts?.build ?? "" },
            ]
            for extra in extras {
                let counts = Dictionary(grouping: editions, by: \.label).mapValues(\.count)
                for i in editions.indices where (counts[editions[i].label] ?? 0) > 1 {
                    let add = extra(editions[i].build)
                    if !add.isEmpty, !editions[i].label.contains(add) { editions[i].label += " · " + add }
                }
            }
            var usedLabels = Set<String>()
            for i in editions.indices {
                var value = editions[i].label
                if usedLabels.contains(value) {
                    let build = editions[i].build
                    let candidates = [build.minOS.map { "iOS \($0)+" }, Fmt.age(build.date, now: now) == nil ? nil : build.date, build.facts?.build,
                                      build.version, Self.source(build)].compactMap { $0 }.filter { !$0.isEmpty }
                    for add in candidates where !value.contains(add) {
                        let next = value + " · " + add
                        if !usedLabels.contains(next) { value = next; break }
                    }
                    let base = value
                    var n = 2
                    while usedLabels.contains(value) { value = "\(base) · \(n)"; n += 1 }
                }
                editions[i].label = value
                usedLabels.insert(value)
            }
            let name = label?.name ?? group.name
            let count = editions.count == 1 ? "1 edition" : "\(editions.count) editions"
            let detail = [count, editions.first.flatMap { Fmt.age($0.build.date, now: now) }]
                .compactMap { $0 }.joined(separator: " · ")
            var flavour = Flavour(id: line, name: name, version: label == nil ? nil : sharedVersion, editions: editions, detail: detail)
            flavour.isPick = builds.contains { $0.pickNote != nil }
            flavours.append(flavour)
            if let edition = editions.first(where: { $0.builds.contains { $0.id == selected.id } }) {
                currentFlavour = flavour
                currentEdition = edition
            }
        }
    }

    /// The edition the picker shows and picks for a card: the selected edition on the current flavour, else its recommended default.
    func displayedEdition(for flavour: Flavour) -> Edition {
        if flavour.id == currentFlavour?.id, let currentEdition { return currentEdition }
        return flavour.best
    }

    /// Whether the page's selected build is the exact recommended edition in its flavour.
    var currentIsRecommended: Bool {
        guard let currentFlavour, let currentEdition else { return false }
        return currentFlavour.isRecommended(currentEdition)
    }

    /// A full, valid SHA-256 is the only proof two uploads are the same file. Anything else stays separate.
    static func validSHA256(_ build: CatalogueBuild) -> String? {
        guard let raw = build.facts?.sha256, raw.count == 64 else { return nil }
        let hex = Set("0123456789abcdefABCDEF")
        guard raw.allSatisfy({ hex.contains($0) }) else { return nil }
        return raw.lowercased()
    }

    /// The exact selected upload wins, then a runnable pick, then any runnable copy, then the pick, then the first.
    static func representative(_ members: [CatalogueBuild], selectedID: String) -> CatalogueBuild {
        if let chosen = members.first(where: { $0.id == selectedID }) { return chosen }
        if let pick = members.first(where: { $0.pickNote != nil && AppGroup.runsHere($0) }) { return pick }
        if let runnable = members.first(where: { AppGroup.runsHere($0) }) { return runnable }
        if let pick = members.first(where: { $0.pickNote != nil }) { return pick }
        return members[0]
    }

    static func shortOS(_ os: String) -> String { os.hasSuffix(".0") ? String(os.dropLast(2)) : os }

    static func incompatibleRequirement(for build: CatalogueBuild) -> String? {
        guard let raw = build.minOS?.trimmingCharacters(in: .whitespaces), !raw.isEmpty, !AppGroup.runsHere(build) else { return nil }
        return "Needs iOS \(shortOS(raw))+"
    }

    static func isCompatibilityMark(_ mark: String) -> Bool {
        guard mark.hasPrefix("iOS "), mark.hasSuffix("+") else { return false }
        let digits = mark.dropFirst(4).dropLast()
        return !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }

    static func technicalDetails(for edition: Edition) -> [TechnicalDetail] {
        let build = edition.build
        var items: [TechnicalDetail] = []
        func add(_ label: String, _ raw: String?) {
            guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
            items.append(TechnicalDetail(label: label, value: value))
        }
        add("App version", build.version)
        if let own = edition.nameLabel { add("Tweak", own.text) }
        add("Build number", build.facts?.build)
        add("Build ID", build.id)
        add("SHA-256", build.facts?.sha256)
        add("Source", build.sourceName)
        add("Size", build.size.flatMap { $0 > 0 ? Fmt.size($0) : nil })
        add("Minimum iOS", build.minOS)
        add("Uploaded", build.date)
        add("Download URL", build.downloadURL.absoluteString)
        return items
    }

    static func sources(for edition: Edition, selectedID: String) -> [VersionSource] {
        let ordered = [edition.build] + edition.builds.filter { $0.id != edition.build.id }
        let bases = ordered.map { build -> String in
            let value = source(build).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? "Unknown" : value
        }
        var labels = bases
        let buckets = Dictionary(grouping: ordered.indices, by: { bases[$0].lowercased() })
        for indices in buckets.values where indices.count > 1 {
            for i in indices {
                let link = ordered[i].downloadURL
                var suffix = link.host() ?? ""
                if suffix.isEmpty { suffix = link.lastPathComponent }
                labels[i] = suffix.isEmpty ? "\(bases[i]) \(i + 1)" : "\(bases[i]) · \(suffix)"
            }
        }
        var used = Set<String>()
        for i in labels.indices {
            var value = labels[i]
            if used.contains(value.lowercased()) {
                let file = ordered[i].downloadURL.lastPathComponent
                let candidate = file.isEmpty ? value + " \(i + 1)" : value + " · " + file
                value = candidate
                var n = 2
                while used.contains(value.lowercased()) { value = "\(candidate) \(n)"; n += 1 }
                labels[i] = value
            }
            used.insert(value.lowercased())
        }
        return zip(ordered, labels).map { build, label in
            VersionSource(build: build, label: label, isCurrent: build.id == selectedID)
        }
    }

    /// One clean row per version group: app version and size first, then tweak version, marks, source only when
    /// it tells rows apart, and age. Compatible OS requirements stay hidden; only an incompatible one shows.
    func versionRows(for flavour: Flavour) -> [VersionRow] {
        var drafts: [Draft] = flavour.editions.map { edition in
            let build = edition.build
            let source = Self.source(build)
            let allMarks = Self.marks(build.rawName)
            let compatibility = allMarks.first { Self.isCompatibilityMark($0) }
            var meaningful = allMarks.filter { !Self.isCompatibilityMark($0) }
            if !source.isEmpty {
                meaningful = meaningful.filter { $0.caseInsensitiveCompare(source) != .orderedSame }
            }
            let version = edition.nameLabel?.version?.trimmingCharacters(in: .whitespaces)
            let app = build.version.trimmingCharacters(in: .whitespaces)
            let size = build.size.flatMap { $0 > 0 ? Fmt.size($0) : nil } ?? ""
            return Draft(edition: edition, baseMarks: meaningful, compatibility: compatibility, extraMarks: [],
                         sourceShown: false, age: Fmt.age(build.date, now: versionNow),
                         incompatibleOS: Self.incompatibleRequirement(for: build),
                         size: size, appVersion: app.isEmpty ? "Unknown version" : app, source: source,
                         tweakVersion: (version?.isEmpty == false) ? version : nil)
        }

        for _ in 0..<12 {
            let groups = Dictionary(grouping: drafts.indices, by: { drafts[$0].signature })
            let collisions = groups.values.filter { $0.count > 1 }
            if collisions.isEmpty { break }
            var changed = false
            for indices in collisions {
                let kinds: [(Draft) -> String] = [
                    { $0.source },
                    { $0.compatibility ?? "" },
                    { draft in
                        let value = (draft.edition.build.facts?.build ?? "").trimmingCharacters(in: .whitespaces)
                        return value.isEmpty ? "" : "Build " + value
                    },
                    { $0.edition.build.downloadURL.host() ?? "" },
                    { $0.edition.build.downloadURL.lastPathComponent },
                    { draft in Self.validSHA256(draft.edition.build).map { String($0.prefix(8)) } ?? "" },
                    { $0.edition.build.id },
                ]
                var applied = false
                for (kindIndex, kind) in kinds.enumerated() {
                    let values = indices.map { kind(drafts[$0]).trimmingCharacters(in: .whitespaces) }
                    let nonEmpty = values.filter { !$0.isEmpty }
                    guard !nonEmpty.isEmpty else { continue }
                    guard Set(values.map { $0.lowercased() }).count > 1 else { continue }
                    var additions: [(Int, String)] = []
                    for (position, index) in indices.enumerated() {
                        let value = values[position]
                        guard !value.isEmpty else { continue }
                        if kindIndex == 0 {
                            if !drafts[index].sourceShown { additions.append((index, value)) }
                        } else if !drafts[index].shows(value) {
                            additions.append((index, value))
                        }
                    }
                    guard !additions.isEmpty else { continue }
                    for (index, value) in additions {
                        if kindIndex == 0 { drafts[index].sourceShown = true }
                        else { drafts[index].extraMarks.append(value) }
                    }
                    applied = true
                    changed = true
                    break
                }
                if !applied {
                    for (position, index) in indices.enumerated() {
                        let value = "Option \(position + 1)"
                        if !drafts[index].shows(value) { drafts[index].extraMarks.append(value) }
                    }
                    changed = true
                }
            }
            if !changed { break }
        }

        return drafts.map { draft in
            let edition = draft.edition
            return VersionRow(edition: edition, appVersion: draft.appVersion, tweakVersion: draft.tweakVersion,
                              marks: draft.baseMarks + draft.extraMarks,
                              source: draft.sourceShown && !draft.source.isEmpty ? draft.source : nil,
                              age: draft.age, incompatibleOS: draft.incompatibleOS, size: draft.size,
                              isRecommended: flavour.isRecommended(edition),
                              isCurrent: edition.builds.contains { $0.id == selectedID },
                              sources: Self.sources(for: edition, selectedID: selectedID),
                              technical: Self.technicalDetails(for: edition))
        }
    }

    /// One app version in the list: the copy to install, and any others by how they differ from it.
    struct VersionGroup: Identifiable {
        struct Copy: Identifiable {
            let row: VersionRow
            /// "For iOS 16", "Without FLEXing", "From ipavault".
            var title: String
            var detail: String
            var id: String { row.id }
        }
        let lead: VersionRow
        let leadDetail: String
        let copies: [Copy]
        var id: String { lead.appVersion }
        var holdsCurrent: Bool { copies.contains { $0.row.isCurrent } }
        var copiesLabel: String { copies.count == 1 ? "1 other copy" : "\(copies.count) other copies" }
    }

    /// The versions, newest app version first, each led by the copy the picker would choose of it.
    func versionGroups(for flavour: Flavour) -> [VersionGroup] {
        var order: [String] = []
        var byVersion: [String: [VersionRow]] = [:]
        for row in versionRows(for: flavour) {
            if byVersion[row.appVersion] == nil { order.append(row.appVersion) }
            byVersion[row.appVersion, default: []].append(row)
        }
        // Not by upload: an old version posted again yesterday isn't the newest.
        order = order.enumerated().sorted { a, b in
            let compared = VersionOrder.compare(a.element, b.element)
            return compared != 0 ? compared > 0 : a.offset < b.offset
        }.map(\.element)
        return order.map { version in
            let rows = byVersion[version] ?? []
            var same = flavour
            same.editions = rows.map(\.edition)
            let best = same.best.id
            let lead = rows.first { $0.edition.id == best } ?? rows[0]
            let leadMarks = Self.marks(lead.edition.build.rawName).filter {
                !Self.isCompatibilityMark($0) && $0.caseInsensitiveCompare(Self.source(lead.edition.build)) != .orderedSame
            }
            let detail = [lead.tweakVersion].compactMap { $0 } + leadMarks + [Self.source(lead.edition.build), lead.age ?? ""]
            var copies = rows.filter { $0.id != lead.id }.map { row -> VersionGroup.Copy in
                let build = row.edition.build
                let source = Self.source(build)
                let parts = Self.differences(row.edition, from: lead.edition, tweak: flavour.name)
                var title = parts.prefix(2).joined(separator: ", ")
                var rest = Array(parts.dropFirst(2))
                if title.isEmpty {
                    title = source.isEmpty || source == Self.source(lead.edition.build) ? "Another copy" : "From \(source)"
                }
                if !source.isEmpty, !title.hasSuffix(source) { rest.append(source) }
                if let age = row.age, age != lead.age { rest.append(age) }
                return .init(row: row, title: title, detail: rest.joined(separator: " \u{00B7} "))
            }
            // Two that still read alike get what versionRows found to tell them apart (a build number, a host).
            func alike() -> [[Int]] {
                Dictionary(grouping: copies.indices) { "\(copies[$0].title)\t\(copies[$0].detail)\t\(copies[$0].row.size)" }
                    .values.filter { $0.count > 1 }
            }
            for i in alike().joined() {
                let told = (copies[i].title + copies[i].detail).lowercased()
                let extra = copies[i].row.marks.filter { !told.contains($0.lowercased()) }
                copies[i].detail = ([copies[i].detail].filter { !$0.isEmpty } + extra).joined(separator: " \u{00B7} ")
            }
            for same in alike() {
                for (n, i) in same.sorted().enumerated() { copies[i].title += " \(n + 1)" }
            }
            return VersionGroup(lead: lead, leadDetail: detail.filter { !$0.isEmpty }.joined(separator: " \u{00B7} "), copies: copies)
        }
    }

    /// What sets a copy apart from the one listed above it, most telling first. Empty when nothing known does.
    static func differences(_ edition: Edition, from lead: Edition, tweak: String) -> [String] {
        let build = edition.build, other = lead.build
        var parts: [String] = []
        if let version = edition.nameLabel?.version, !version.isEmpty, version != lead.nameLabel?.version {
            parts.append("\(tweak) \(version)")
        }
        let system = namedSystem(build)
        if let system, system != namedSystem(other) { parts.append("for iOS \(system)") }
        if isCutDown(build), !isCutDown(other) { parts.append("no extensions") }
        if let mine = build.facts?.tweaks, let theirs = other.facts?.tweaks {
            func missing(_ a: [String], from b: [String]) -> [String] {
                let have = Set(b.map { $0.lowercased() })
                return a.filter { !have.contains($0.lowercased()) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            }
            func listed(_ names: [String]) -> String { names.count > 2 ? "\(names.count) tweaks" : names.joined(separator: " and ") }
            let without = missing(theirs, from: mine), adds = missing(mine, from: theirs)
            if !without.isEmpty { parts.append("without \(listed(without))") }
            if !adds.isEmpty { parts.append("adds \(listed(adds))") }
        }
        let theirMarks = marks(other.rawName)
        for mark in marks(build.rawName) where !theirMarks.contains(mark) && !isCompatibilityMark(mark) && mark != "No plugins" {
            if mark.caseInsensitiveCompare(source(build)) == .orderedSame { continue }
            // A count of tweaks says it better.
            if mark == "Bonus Tweaks", build.facts?.tweaks != nil, other.facts?.tweaks != nil { continue }
            parts.append(mark == "Patched" || mark == "Not patched" || mark == "Bonus Tweaks" ? mark.lowercased() : mark)
        }
        // Its lowest iOS, when that's all there is to go on: a lower one doesn't mean it was made for it.
        if parts.count < 2, system == nil, let mine = minimum(build), let theirs = minimum(other), mine != theirs {
            parts.append("works from iOS \(mine)")
        }
        if parts.isEmpty, theirMarks.contains("Patched"), !marks(build.rawName).contains("Not patched") { parts.append("not marked as patched") }
        // Uploaders post some apps twice, under the old name and the new one ("Twitter", "X").
        if parts.isEmpty {
            let mine = NameCleaner.base(build.rawName), theirs = NameCleaner.base(other.rawName)
            let names = [mine, theirs].map { $0.lowercased() }
            if names[0] != names[1], !names.contains(tweak.lowercased()), !names.contains(""), mine.count <= 20 { parts.append("named \(mine)") }
        }
        // A tweak's own name keeps its spelling; everything else starts the line.
        if let first = parts.first, !first.hasPrefix(tweak) { parts[0] = first.prefix(1).uppercased() + first.dropFirst() }
        return parts
    }

    /// The iOS an uploader says a copy is for: "RyukGram (iOS 15)".
    static func namedSystem(_ build: CatalogueBuild) -> String? {
        let text = build.rawName
        guard let range = text.range(of: #"(?i)(?<![a-z])ios ?\d{2}(?![\d.])"#, options: .regularExpression) else { return nil }
        return String(text[range].filter(\.isNumber))
    }

    private static func minimum(_ build: CatalogueBuild) -> String? {
        build.minOS?.split(separator: ".").first.map(String.init)
    }

    private static func isCutDown(_ build: CatalogueBuild) -> Bool {
        build.rawName.range(of: #"(?i)(?<![a-z])no[ ._-]?(?:plugins?|extensions?)(?![a-z])"#, options: .regularExpression) != nil
    }

    /// The quiet line for one edition: tweak version, meaningful marks and age. Compatible OS text, source,
    /// size, build numbers and repeated labels stay out; the sheet adds a source only when it tells rows apart.
    static func versionDetails(for edition: Edition, now: Date = .now) -> String {
        let build = edition.build
        let source = Self.source(build)
        let all = marks(build.rawName)
        var parts: [String] = []
        if let version = edition.nameLabel?.version?.trimmingCharacters(in: .whitespaces), !version.isEmpty {
            parts.append(version)
        }
        for mark in all where !isCompatibilityMark(mark) {
            if !source.isEmpty, mark.caseInsensitiveCompare(source) == .orderedSame { continue }
            if !parts.contains(where: { $0.caseInsensitiveCompare(mark) == .orderedSame }) { parts.append(mark) }
        }
        if let age = Fmt.age(build.date, now: now) { parts.append(age) }
        return parts.joined(separator: " · ")
    }

    /// FastSign's pick first, then the freshest few (anything from the last week, four to six of them, and the
    /// current one always); the rest wait behind "Show older builds".
    func split(now: Date = .now, calendar: Calendar = .current) -> (recent: [Flavour], older: [Flavour]) {
        let pick = flavours.filter(\.isPick)
        let rest = flavours.filter { !$0.isPick }
        let cutoff = calendar.date(byAdding: .day, value: -7, to: now).map { date -> String in
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.locale = Locale(identifier: "en_GB_POSIX")
            return formatter.string(from: date)
        } ?? ""
        let fresh = rest.filter { ($0.editions.first?.build.date ?? "") >= cutoff }.count
        let keep = min(max(fresh, 4), 6)
        var recent = pick + rest.prefix(keep)
        var older = Array(rest.dropFirst(keep))
        if let current = currentFlavour?.id, older.contains(where: { $0.id == current }) {
            if older.count == 2 {
                // Folding the remaining hidden entry must not move the current one past it.
                recent += older
                older = []
            } else if let i = older.firstIndex(where: { $0.id == current }) {
                recent.append(older.remove(at: i))
                if older.count == 1 { recent += older; older = [] }
            }
        } else if older.count == 1 {
            recent += older
            older = []
        }
        return (recent, older)
    }

    /// What an uploader changed, from the raw title.
    static func marks(_ raw: String) -> [String] {
        let text = raw.lowercased()
        var parts: [String] = []
        if text.contains("bonus") { parts.append("Bonus Tweaks") }
        if text.contains("not patched") { parts.append("Not patched") } else if text.contains("patched") { parts.append("Patched") }
        if text.contains("no plugins") { parts.append("No plugins") }
        if let range = text.range(of: #"ios\s?\d+\+"#, options: .regularExpression) {
            let digits = text[range].filter(\.isNumber)
            parts.append("iOS \(digits)+")
        }
        for (key, name) in [("drifty", "Drifty"), ("mrdrvt", "mrdrvt99"), ("itzzace", "itzzace")] where text.contains(key) {
            parts.append(name)
        }
        if text.contains("ipavault"), !parts.contains("Patched"), !parts.contains("Not patched") { parts.append("IPAVault") }
        return parts
    }

    static func source(_ build: CatalogueBuild) -> String {
        build.sourceName.components(separatedBy: " / ").first?.trimmingCharacters(in: .whitespaces) ?? build.sourceName
    }
}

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

