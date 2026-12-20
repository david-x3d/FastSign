import SwiftUI

/// Configure, "the print" (2026-12-19): the stacked icon, one tinted card that says what Get installs (which
/// build, where from, how big, which iOS), the build's tweaks folded under it, and one quiet Get.
struct ConfigurePage: View {
    let ctx: AppPageContext
    @State private var tweakSheet: TweakInfo?
    @State private var tweaksOpen = false
    @State private var picking = false
    /// Drives the card separately from `picking`: the sheet's binding only clears once it has fully gone, so the
    /// close button and a pick bring the card back as the sheet starts to leave.
    @State private var cardAway = false
    @Environment(\.pageLayout) private var layout
    @Environment(AppModel.self) private var model
    @Environment(\.tintedCard) private var card

    var body: some View {
        let choices = ConfigureChoices(ctx: ctx)
        let tweaks = ctx.tweaks(of: ctx.build)
        let tint = ctx.tint
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero(tweaks: tweaks, tint: tint)
                ConfigurePrint(ctx: ctx, choices: choices, tint: tint, open: { cardAway = true; picking = true })
                    .padding(.horizontal, layout.margin + 4)
                    .padding(.top, 28)
                    // Steps back while the picker is up (its edge would sit right on top of the card) and returns
                    // as the sheet leaves.
                    .opacity(cardAway ? 0 : 1)
                    .scaleEffect(cardAway ? 0.97 : 1, anchor: .top)
                    .blur(radius: cardAway ? 6 : 0)
                    .animation(.smooth(duration: cardAway ? 0.35 : 0.25), value: cardAway)
                if !tweaks.isEmpty {
                    tweakFold(tweaks)
                        .padding(.horizontal, layout.margin + 4 + ConfigurePrint.inset)
                        .padding(.top, 18)
                }
            }
            .padding(.bottom, 24)
            .animation(Theme.smooth, value: ctx.build.id)
        }
        .scrollIndicators(.never)
        .safeAreaInset(edge: .bottom, spacing: 0) { dock(tint: tint) }
        .sheet(item: $tweakSheet) { TweakDetailSheet(tweak: $0, tint: tint) }
        .sheet(isPresented: $picking) {
            ConfigurePicker(ctx: ctx, choices: choices, tint: tint, leaving: { cardAway = false })
        }
        .onChange(of: picking) { _, open in if !open { cardAway = false } }
        #if DEBUG
        .task { if UserDefaults.standard.integer(forKey: "FSPicker") > 0 { try? await Task.sleep(for: .seconds(1.5)); cardAway = true; picking = true } }
        .task {
            let defaults = UserDefaults.standard
            if defaults.bool(forKey: "FSTweaksOpen") {
                try? await Task.sleep(for: .seconds(1.5))
                withAnimation(.smooth(duration: 0.32)) { tweaksOpen = true }
                if let raw = defaults.string(forKey: "FSTweakDetail"), let index = Int(raw) {
                    try? await Task.sleep(for: .milliseconds(800))
                    let shown = ctx.tweaks(of: ctx.build).shown
                    if shown.indices.contains(index) { openTweak(shown[index]) }
                }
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
            .background(alignment: .top) {
                RadialGradient(colors: [tint.opacity(0.42), tint.opacity(0.12), .clear], center: .init(x: 0.5, y: 0.32),
                               startRadius: 0, endRadius: 230)
                    .frame(height: 360)
                    .offset(y: -90)
                    .allowsHitTesting(false)
            }
    }

    private var subtitle: Text {
        let version = Text(ctx.build.version).font(Mono.font(.subheadline))
        guard let age = ctx.age(of: ctx.build) else { return version }
        return version + Text("  ·  \(age)")
    }

    // MARK: Tweaks, folded

    private static let premiumTitle = "Premium unlocked"
    private static let blocksAdsTitle = "Blocks ads"
    private static let popupTitle = "Shows a popup from the uploader"
    private static let premiumSymbol = "lock.open"
    private static let blocksAdsSymbol = "nosign"
    private static let popupSymbol = "exclamationmark.bubble"

    private func tweakFold(_ tweaks: BuildTweaks) -> some View {
        let shown = tweaks.shown
        let tint = ctx.tint
        let variant = BuildTweaks.extrasVariant
        let premium = tweaks.premium
        let blocksAds = tweaks.blocksAds
        let uploaderPopup = tweaks.uploaderPopup
        let extraRows = variant == 1 ? (premium ? 1 : 0) + (blocksAds ? 1 : 0) : 0
        let total = shown.count + extraRows
        let extraNames = variant == 1 ? [premium ? Self.premiumTitle : nil, blocksAds ? Self.blocksAdsTitle : nil].compactMap { $0 } : []
        let foldedSummary: String = {
            if variant == 1, !extraNames.isEmpty { return Self.names(shown, plus: extraNames) }
            if variant == 2, premium {
                let named = Self.names(shown)
                return named.isEmpty ? Self.premiumTitle : "\(Self.premiumTitle), \(named)"
            }
            return shown.count == 1 ? (shown[0].features.first ?? shown[0].name) : Self.names(shown)
        }()
        return VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.smooth(duration: 0.32)) { tweaksOpen.toggle() } } label: {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(total == 1 ? "Includes 1 tweak" : "Includes \(total) tweaks")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(foldedSummary)
                            .font(.subheadline)
                            .foregroundStyle(Color.primary.opacity(0.6))
                            .lineLimit(1)
                            .modifier(FoldReveal(shown: !tweaksOpen))
                        if variant == 3 && (premium || blocksAds) {
                            HStack(spacing: 12) {
                                if premium { extraLabel(Self.premiumTitle, symbol: Self.premiumSymbol, tint: tint) }
                                if blocksAds { extraLabel(Self.blocksAdsTitle, symbol: Self.blocksAdsSymbol, tint: tint) }
                            }
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .rotationEffect(.degrees(tweaksOpen ? 180 : 0))
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: tweaksOpen)

            VStack(spacing: 0) {
                if variant == 2 && (premium || blocksAds) {
                    HStack(spacing: 6) {
                        Image(systemName: Self.premiumSymbol).font(.footnote.weight(.semibold))
                        Text([premium ? Self.premiumTitle : nil, blocksAds ? Self.blocksAdsTitle : nil].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(card.ink(tint))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 6)
                }
                ForEach(shown) { tweak in
                    if tweak.hasDetail {
                        Button { openTweak(tweak) } label: { tweakRow(tweak) }
                            .buttonStyle(.plain)
                    } else {
                        tweakRow(tweak)
                    }
                }
                if variant == 1 {
                    if premium { extraRow(Self.premiumTitle, symbol: Self.premiumSymbol, symbolColour: card.ink(tint)) }
                    if blocksAds { extraRow(Self.blocksAdsTitle, symbol: Self.blocksAdsSymbol, symbolColour: card.ink(tint)) }
                }
                if variant == 3 && uploaderPopup {
                    extraRow(Self.popupTitle, symbol: Self.popupSymbol, symbolColour: Theme.caution, titleColour: Theme.caution)
                }
                if uploaderPopup && (variant == 1 || variant == 2) {
                    HStack(spacing: 6) {
                        Image(systemName: Self.popupSymbol)
                        Text(Self.popupTitle)
                    }
                    .font(.footnote)
                    .foregroundStyle(Theme.caution)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                }
            }
            .padding(.top, 6)
            .modifier(FoldReveal(shown: tweaksOpen))
        }
    }

    private func extraLabel(_ title: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(card.ink(tint))
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color.primary.opacity(0.7))
        }
    }

    private func extraRow(_ title: String, symbol: String, symbolColour: Color, titleColour: Color = .primary) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(symbolColour)
                .frame(width: 18)
            Text(title).font(.system(size: 16, weight: .medium)).foregroundStyle(titleColour)
            Spacer(minLength: 8)
        }
        .padding(.vertical, 10)
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5) }
        .contentShape(Rectangle())
    }

    private func openTweak(_ tweak: TweakInfo) {
        guard tweak.hasDetail else { return }
        tweakSheet = tweak
    }

    private func tweakRow(_ tweak: TweakInfo) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(tweak.name).font(.system(size: 16, weight: .medium)).foregroundStyle(.primary)
                if let hint = tweak.features.first ?? (tweak.summary.isEmpty ? nil : tweak.summary) {
                    Text(hint).font(.footnote).foregroundStyle(Color.primary.opacity(0.55)).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if tweak.hasDetail {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.primary.opacity(0.3))
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5) }
        .contentShape(Rectangle())
    }

    /// "YTKACE, DontEatMyContent and 4 more".
    static func names(_ tweaks: [TweakInfo], plus extras: [String] = []) -> String {
        let n = tweaks.map(\.name) + extras
        switch n.count {
        case 0: return ""
        case 1: return n[0]
        case 2: return "\(n[0]) and \(n[1])"
        case 3: return "\(n[0]), \(n[1]) and \(n[2])"
        default: return "\(n[0]), \(n[1]) and \(n.count - 2) more"
        }
    }

    // MARK: Get

    private func dock(tint: Color) -> some View {
        VStack(spacing: 10) {
            if let check = ctx.attention.first(where: { $0.level == .blocker }) ?? ctx.attention.first(where: { $0.level == .warning }) {
                HStack(spacing: 6) {
                    Image(systemName: check.level == .blocker ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    Text(check.detail ?? "\(check.label): \(check.value)").lineLimit(2)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(check.level == .blocker ? Theme.failure : Theme.caution)
                .multilineTextAlignment(.center)
            }
            ConfigureGetButton(build: ctx.build, blocked: ctx.blocked, tint: tint)
        }
        .padding(.horizontal, layout.margin + 4)
        .padding(.top, 22)
        .padding(.bottom, 4)
        .background {
            LinearGradient(stops: [.init(color: Theme.canvas.opacity(0), location: 0), .init(color: Theme.canvas.opacity(0.92), location: 0.32),
                                   .init(color: Theme.canvas, location: 1)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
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

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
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
        let choosable = choices.flavours.count > 1 || choices.showsEditions
        if choosable {
            Button(action: open) { pickerLabel(flavour, chevron: true) }
                .buttonStyle(.plain)
                .sensoryFeedback(.selection, trigger: ctx.build.id)
        } else {
            pickerLabel(flavour, chevron: false)
        }
    }

    private func pickerLabel(_ flavour: ConfigureChoices.Flavour?, chevron: Bool) -> some View {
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
                if flavour?.isPick == true {
                    Image(systemName: "star.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ConfigureGold.star)
                        .accessibilityLabel("FastSign pick")
                }
                if chevron {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(card.ink(tint))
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
    @State private var float = false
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

    /// The same plane as the Configure mock-up: tipped back and turned a little.
    private static let plane = CGAffineTransform(a: 1.08, b: -0.28, c: 0.49, d: 0.67, tx: 0, ty: 0)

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
    @Environment(\.tintedCard) private var card

    var body: some View {
        let state = model.getState(bundleID: build.bundleID, version: build.version)
        ZStack {
            switch state {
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
            case .open where model.needsReapply(build.bundleID):
                face("Reinstall", symbol: "arrow.clockwise", enabled: !blocked) { model.get(build) }
            case .open:
                face("Open", symbol: nil, enabled: true) { model.open(build.bundleID) }
            case .update:
                face("Update", symbol: "arrow.clockwise", enabled: !blocked) { model.get(build) }
            case .get:
                face("Get", symbol: "icloud.and.arrow.down", enabled: !blocked) { model.get(build) }
            case .blocked:
                face("Another install is running", symbol: nil, enabled: false) {}
            }
        }
        .animation(Theme.morph, value: state)
    }

    private func face(_ title: String, symbol: String?, enabled: Bool, action: @escaping () -> Void) -> some View {
        let light = card.isLight
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(Theme.limeText) }
                Text(title).font(.headline)
            }
            .foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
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
        .opacity(enabled ? 1 : 0.45)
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
        GeometryReader { geo in
            let filled = max(54, geo.size.width * progress)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: light ? 0.9 : 0.16))
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: light ? 0.8 : 0.27)).frame(width: filled)
                content.foregroundStyle(Color.primary)
            }
            .animation(.linear(duration: 0.25), value: progress)
        }
        .frame(height: 54)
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

/// Opens and closes content by animating its measured height, so its text is laid out once at full size and never
/// squashed or slid under what sits above it. The edge being revealed is feathered rather than cut.
private struct FoldReveal: ViewModifier {
    let shown: Bool
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .frame(height: shown ? height : 0, alignment: .top)
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: shown ? 0 : min(28, height))
                }
            }
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
    }
}

// MARK: - Flavours and editions

/// The app's builds as people think of them: flavours (the tweak line, or the plain app), each with editions
/// told apart by what the uploader changed ("Bonus Tweaks · Drifty", "iOS 15+", "Not patched"), then by app
/// version and source when the names say nothing.
struct ConfigureChoices {
    struct Edition: Identifiable {
        let build: CatalogueBuild
        var label: String
        let detail: String
        var id: String { build.id }
    }
    struct Flavour: Identifiable {
        let id: String
        let title: String
        /// The title split for the card: "YTKACE" and "1.2.2" (nil when editions differ).
        let name: String
        let version: String?
        var editions: [Edition]
        let detail: String
        /// FastSign's hand-picked build for this app lives in this flavour.
        var isPick: Bool = false
        /// The hand-picked edition when there is one, else the newest this iPhone can run.
        var best: Edition { editions.first { $0.build.pickNote != nil } ?? preferred }
        /// The newest edition this iPhone can run, else the newest.
        var preferred: Edition { editions.first { AppGroup.runsHere($0.build) } ?? editions[0] }
    }

    var flavours: [Flavour] = []
    var currentFlavour: Flavour?
    var currentEdition: Edition?
    var anyTweaks = false
    var plainOnly = false

    var showsEditions: Bool { (currentFlavour?.editions.count ?? 0) > 1 }
    var showsCard: Bool { flavours.count > 1 || showsEditions }
    var editionTitle: String { plainOnly ? "Version" : "Edition" }

    init(ctx: AppPageContext) {
        let group = ctx.group
        var seen = Set<String>()
        var lines: [String: [CatalogueBuild]] = [:]
        var order: [String] = []
        var names: [String: NameCleaner.Label?] = [:]
        for build in group.builds {
            guard seen.insert("\(build.rawName)|\(build.version)|\(build.sourceName)".lowercased()).inserted else { continue }
            let label = NameCleaner.label(rawName: build.rawName, groupName: group.name, source: build.sourceName)
            let line = label?.name.lowercased() ?? ""
            if lines[line] == nil { order.append(line); names[line] = label }
            lines[line, default: []].append(build)
            if !anyTweaks, !BuildTweaks(build).isEmpty { anyTweaks = true }
        }
        plainOnly = order == [""]
        let currentKey = "\(ctx.build.rawName)|\(ctx.build.version)|\(ctx.build.sourceName)".lowercased()

        for line in order {
            let builds = lines[line] ?? []
            let label = names[line] ?? nil
            // One tweak version across the flavour: it goes in the flavour's name. Several: each edition says its own.
            let versions = Set(builds.map { NameCleaner.label(rawName: $0.rawName, groupName: group.name, source: $0.sourceName)?.version ?? "" })
            let sharedVersion = versions.count == 1 ? label?.version : nil
            var editions = builds.map { build -> Edition in
                let own = NameCleaner.label(rawName: build.rawName, groupName: group.name, source: build.sourceName)
                var parts = Self.marks(build.rawName)
                if sharedVersion == nil, let version = own?.version { parts.insert(version, at: 0) }
                if plainOnly { parts.insert(build.version, at: 0) }
                let detail = [group.name + " " + build.version, build.ageAndSource].joined(separator: " · ")
                return Edition(build: build, label: parts.isEmpty ? "Standard" : parts.joined(separator: " · "), detail: detail)
            }
            // Same name twice: the app version, then the source, tell them apart; true repeats keep the newest.
            for extra in [{ (b: CatalogueBuild) in b.version }, { (b: CatalogueBuild) in Self.source(b) }] {
                let counts = Dictionary(grouping: editions, by: \.label).mapValues(\.count)
                for i in editions.indices where (counts[editions[i].label] ?? 0) > 1 {
                    let add = extra(editions[i].build)
                    if !editions[i].label.contains(add) { editions[i].label += " · " + add }
                }
            }
            var labels = Set<String>()
            editions = editions.filter { edition in
                labels.insert(edition.label).inserted || edition.build.id == ctx.build.id
            }
            let title: String
            let name: String
            if let label {
                name = label.name
                title = sharedVersion.map { "\(label.name) \($0)" } ?? label.name
            } else {
                title = builds.contains { !BuildTweaks($0).isEmpty } ? "\(group.name), lightly tweaked" : "Original \(group.name)"
                name = title
            }
            let count = editions.count == 1 ? "1 edition" : "\(editions.count) editions"
            let detail = [count, Fmt.age(editions[0].build.date)].compactMap { $0 }.joined(separator: " · ")
            var flavour = Flavour(id: line, title: title, name: name, version: label == nil ? nil : sharedVersion, editions: editions, detail: detail)
            flavour.isPick = builds.contains { $0.pickNote != nil }
            flavours.append(flavour)
            if let edition = editions.first(where: { $0.build.id == ctx.build.id })
                ?? editions.first(where: { "\($0.build.rawName)|\($0.build.version)|\($0.build.sourceName)".lowercased() == currentKey }) {
                currentFlavour = flavour
                currentEdition = edition
            }
        }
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

