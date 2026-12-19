import SwiftUI

/// Configure (2026-12-19): the app's real icon as a floating stack that gains a glass layer when the build adds
/// tweaks, two plain choices (flavour, then edition), what the build adds, and one Get in the icon's colour.
/// The choices already say what Get installs, so the button carries no label beside it.
struct ConfigurePage: View {
    let ctx: AppPageContext
    @State private var tweakSheet: TweakInfo?
    @State private var finding = false
    @State private var allTweaks = false
    @Environment(\.pageLayout) private var layout

    var body: some View {
        let choices = ConfigureChoices(ctx: ctx)
        let tweaks = ctx.tweaks(of: ctx.build)
        let tint = ctx.tint
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero(tweaks: tweaks, tint: tint)
                if choices.showsCard {
                    choiceCard(choices, tint: tint)
                        .padding(.horizontal, layout.margin)
                        .padding(.top, 26)
                }
                adds(tweaks, choices: choices, tint: tint)
                    .padding(.top, Theme.groupGap)
                let about = AppDescription(about: ctx.about.about, aboutSource: ctx.about.aboutSource,
                                           note: tweaks.isEmpty ? nil : ctx.about.note)
                if !about.isEmpty {
                    AppDescriptionView(description: about).padding(.top, Theme.groupGap)
                }
                information
                    .padding(.top, Theme.groupGap)
            }
            .padding(.bottom, 24)
            .animation(Theme.smooth, value: ctx.build.id)
        }
        .scrollIndicators(.never)
        .safeAreaInset(edge: .bottom, spacing: 0) { dock(tint: tint) }
        .sheet(item: $tweakSheet) { TweakDetailSheet(tweak: $0, tint: tint) }
        .sheet(isPresented: $finding) {
            ConfigureFinder(ctx: ctx, choices: choices, tint: tint, open: { tweakSheet = $0 })
                .presentationDetents([.large])
        }
    }

    // MARK: Hero

    private func hero(tweaks: BuildTweaks, tint: Color) -> some View {
        VStack(spacing: 0) {
            IconStack(url: ctx.iconURL, data: ctx.iconPNG, tint: tint, layers: tweaks.shown.count >= 2 ? 2 : 1)
                .padding(.top, 6)
            Text(ctx.appName)
                .font(.system(size: 34, weight: .bold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.top, 2)
            subtitle
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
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

    // MARK: Flavour and edition

    private func choiceCard(_ choices: ConfigureChoices, tint: Color) -> some View {
        VStack(spacing: 0) {
            if choices.flavours.count > 1, let current = choices.currentFlavour {
                Menu {
                    ForEach(choices.flavours) { flavour in
                        Button { ctx.select(flavour.preferred.build) } label: {
                            Label {
                                Text(flavour.title)
                                Text(flavour.detail)
                            } icon: {
                                if flavour.id == current.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    choiceRow("Flavour", value: current.title, tint: tint)
                }
                if choices.showsEditions { RowSeparator(leadingInset: 18) }
            }
            if choices.showsEditions, let flavour = choices.currentFlavour, let edition = choices.currentEdition {
                Menu {
                    ForEach(flavour.editions) { option in
                        Button { ctx.select(option.build) } label: {
                            Label {
                                Text(option.label)
                                Text(option.detail)
                            } icon: {
                                if option.id == edition.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    choiceRow(choices.editionTitle, value: edition.label, tint: tint)
                }
            }
        }
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
        }
    }

    private func choiceRow(_ title: String, value: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: "chevron.up.chevron.down")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ConfigureColour.lift(tint, 0.45))
        }
        .font(.body)
        .padding(.horizontal, 18)
        .frame(height: 52)
        .contentShape(Rectangle())
    }

    // MARK: What the build adds

    @ViewBuilder private func adds(_ tweaks: BuildTweaks, choices: ConfigureChoices, tint: Color) -> some View {
        let link = ConfigureColour.lift(tint, 0.45)
        let anyTweaks = choices.anyTweaks
        if !tweaks.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                header("Tweaks", link: link, find: anyTweaks)
                let shown = allTweaks ? tweaks.shown : Array(tweaks.shown.prefix(6))
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, tweak in
                        Button { tweakSheet = tweak } label: { tweakRow(tweak) }
                            .buttonStyle(.plain)
                        if i < shown.count - 1 { RowSeparator() }
                    }
                }
                .padding(.horizontal, layout.margin + 4)
                if tweaks.shown.count > 6, !allTweaks {
                    Button { withAnimation(Theme.smooth) { allTweaks = true } } label: {
                        Text("Show all \(tweaks.shown.count) tweaks").font(.subheadline.weight(.semibold)).foregroundStyle(link)
                    }
                    .padding(.horizontal, layout.margin + 4)
                    .padding(.top, 8)
                }
                if tweaks.fixes > 0 {
                    Text(tweaks.fixes == 1 ? "Plus 1 sideloading fix" : "Plus \(tweaks.fixes) sideloading fixes")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, layout.margin + 4)
                        .padding(.top, 10)
                }
            }
        } else if let note = ctx.about.note, !note.isEmpty {
            // No recognised tweaks: the uploader's own words take the tweaks' place.
            VStack(alignment: .leading, spacing: 10) {
                header("From the uploader", link: link, find: anyTweaks)
                ConfigureClamp(text: note, link: link)
                    .padding(.horizontal, layout.margin + 4)
            }
        } else if anyTweaks {
            header("Tweaks", link: link, find: true)
            Text("No tweak details for this build yet.")
                .font(.body).foregroundStyle(.secondary)
                .padding(.horizontal, layout.margin + 4)
                .padding(.top, 6)
        }
    }

    private func header(_ title: String, link: Color, find: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.weight(.bold))
            Spacer()
            if find {
                Button { finding = true } label: {
                    Label("Find by tweak", systemImage: "magnifyingglass")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(link)
                }
            }
        }
        .padding(.horizontal, layout.margin + 4)
        .padding(.bottom, 4)
    }

    private func tweakRow(_ tweak: TweakInfo) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(tweak.name).font(.body.weight(.semibold)).foregroundStyle(.primary)
                if !tweak.summary.isEmpty {
                    Text(tweak.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    // MARK: Information

    private var information: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Information")
                .font(.title2.weight(.bold))
                .padding(.horizontal, layout.margin + 4)
                .padding(.bottom, 4)
            VStack(spacing: 0) {
                let facts = ctx.facts + (ctx.age(of: ctx.build).map { [FactStrip.Fact(label: "Added", value: $0, mono: false)] } ?? [])
                ForEach(Array(facts.enumerated()), id: \.element.id) { i, fact in
                    HStack {
                        Text(fact.label).foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        Text(fact.value)
                            .font(fact.mono ? Mono.font(.body) : .body)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 12)
                    if i < facts.count - 1 { RowSeparator() }
                }
            }
            .padding(.horizontal, layout.margin + 4)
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
            LinearGradient(stops: [.init(color: .black.opacity(0), location: 0), .init(color: .black.opacity(0.92), location: 0.32),
                                   .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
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
    @State private var float = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let side: CGFloat = 118
    /// The same plane as the Configure mock-up: tipped back and turned a little.
    private var tilt: CGAffineTransform {
        let half = side / 2
        return CGAffineTransform(translationX: -half, y: -half)
            .concatenating(CGAffineTransform(a: 1.08, b: -0.28, c: 0.49, d: 0.67, tx: 0, ty: 0))
            .concatenating(CGAffineTransform(translationX: half, y: half))
    }

    var body: some View {
        ZStack {
            // Light pooled under the stack.
            Ellipse()
                .fill(tint.opacity(0.55))
                .frame(width: 190, height: 70)
                .blur(radius: 30)
                .position(x: 130, y: 128)

            ForEach(0..<2, id: \.self) { i in
                let shown = i >= 2 - layers
                plate(y: 116 - CGFloat(i) * 19)
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown ? 0 : 14)
            }

            Group {
                ForEach(0..<7, id: \.self) { i in
                    AppIcon(url: url, data: data, size: side)
                        .brightness(-0.18 - Double(i) * 0.03)
                        .saturation(0.9)
                        .transformEffect(tilt)
                        .position(x: 130, y: 82 - CGFloat(i))
                }
                AppIcon(url: url, data: data, size: side)
                    .overlay { Squircle().stroke(.white.opacity(0.55), lineWidth: 1) }
                    .overlay {
                        Squircle().fill(LinearGradient(colors: [.white.opacity(0.22), .clear], startPoint: .topLeading,
                                                       endPoint: .center))
                    }
                    .transformEffect(tilt)
                    .position(x: 130, y: 74)
            }
            .offset(y: float ? -4 : 3)
        }
        .frame(width: 260, height: 176)
        .animation(.spring(duration: 0.55, bounce: 0.3), value: layers)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true)) { float = true }
        }
        .accessibilityHidden(true)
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

// MARK: - Get, in the icon's colour

struct ConfigureGetButton: View {
    @Environment(AppModel.self) private var model
    let build: CatalogueBuild
    var blocked: Bool
    let tint: Color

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
                face("Get", symbol: "arrow.down", enabled: !blocked) { model.get(build) }
            case .blocked:
                face("Another install is running", symbol: nil, enabled: false) {}
            }
        }
        .animation(Theme.morph, value: state)
    }

    private func face(_ title: String, symbol: String?, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).font(.body.weight(.bold)) }
                Text(title).font(.headline)
            }
            .foregroundStyle(ConfigureColour.deep(tint, 0.55))
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background {
                Capsule().fill(LinearGradient(colors: [ConfigureColour.lift(tint, 0.9), ConfigureColour.lift(tint, 0.74)],
                                              startPoint: .top, endPoint: .bottom))
            }
            .overlay { Capsule().strokeBorder(.white.opacity(0.6), lineWidth: 0.5) }
            .shadow(color: tint.opacity(0.45), radius: 18, y: 6)
            .contentShape(Capsule())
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

/// The Get capsule filling up in place: the same pale colour sweeps across a dark glass track.
private struct ConfigureProgress: View {
    var progress: Double
    var label: String
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let filled = max(54, geo.size.width * progress)
            ZStack(alignment: .leading) {
                Capsule().fill(ConfigureColour.deep(tint, 0.55).opacity(0.7))
                    .overlay { Capsule().strokeBorder(ConfigureColour.lift(tint, 0.6).opacity(0.5), lineWidth: 0.5) }
                content.foregroundStyle(.white)
                Capsule().fill(LinearGradient(colors: [ConfigureColour.lift(tint, 0.9), ConfigureColour.lift(tint, 0.74)],
                                              startPoint: .top, endPoint: .bottom))
                    .frame(width: filled)
                content.foregroundStyle(ConfigureColour.deep(tint, 0.55))
                    .mask(alignment: .leading) { Capsule().frame(width: filled) }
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
        var editions: [Edition]
        let detail: String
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
            if let label {
                title = sharedVersion.map { "\(label.name) \($0)" } ?? label.name
            } else {
                title = builds.contains { !BuildTweaks($0).isEmpty } ? "\(group.name), lightly tweaked" : "Original \(group.name)"
            }
            let count = editions.count == 1 ? "1 edition" : "\(editions.count) editions"
            let detail = [count, Fmt.age(editions[0].build.date)].compactMap { $0 }.joined(separator: " · ")
            let flavour = Flavour(id: line, title: title, editions: editions, detail: detail)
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

// MARK: - Find by tweak

private struct ConfigureFinder: View {
    let ctx: AppPageContext
    let choices: ConfigureChoices
    let tint: Color
    var open: (TweakInfo) -> Void
    @State private var query = ""
    @State private var picked: TweakInfo?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let editions = choices.flavours.flatMap { flavour in flavour.editions.map { (flavour, $0, BuildTweaks($0.build)) } }
        let all = TweakFinder.union(editions.map(\.2))
        NavigationStack {
            List {
                if let picked {
                    Section {
                        Button { open(picked) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(picked.name).font(.headline)
                                Text(picked.summary.isEmpty ? "No description yet" : picked.summary)
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .tint(.primary)
                    }
                    let matches = editions.filter { $0.2.shown.contains { $0.id == picked.id } }
                    let byFlavour = Dictionary(grouping: matches, by: { $0.0.id })
                    ForEach(choices.flavours.filter { byFlavour[$0.id] != nil }) { flavour in
                        Section(flavour.title) {
                            ForEach(byFlavour[flavour.id] ?? [], id: \.1.id) { item in
                                let edition = item.1
                                Button {
                                    ctx.select(edition.build)
                                    dismiss()
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(edition.label).foregroundStyle(.primary)
                                            Text(edition.detail).font(.footnote).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if edition.id == ctx.build.id {
                                            Image(systemName: "checkmark").foregroundStyle(ConfigureColour.lift(tint, 0.45))
                                        }
                                    }
                                }
                            }
                        }
                    }
                } else {
                    let found = query.isEmpty ? all : all.filter {
                        $0.name.localizedCaseInsensitiveContains(query) || $0.summary.localizedCaseInsensitiveContains(query)
                            || $0.features.contains { $0.localizedCaseInsensitiveContains(query) }
                    }
                    ForEach(found) { tweak in
                        let count = editions.filter { $0.2.shown.contains { $0.id == tweak.id } }.count
                        Button { withAnimation(Theme.smooth) { picked = tweak } } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(tweak.name).foregroundStyle(.primary)
                                    if !tweak.summary.isEmpty {
                                        Text(tweak.summary).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text(count == 1 ? "1 build" : "\(count) builds").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(picked == nil ? "Find by tweak" : "Builds with \(picked!.name)")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Downloads, PiP, no ads…")
            .toolbar {
                if picked != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { withAnimation(Theme.smooth) { picked = nil } } label: { Image(systemName: "chevron.left") }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
    }
}

// MARK: - Small pieces

/// The uploader's note, four lines with a More.
private struct ConfigureClamp: View {
    let text: String
    let link: Color
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).font(.body).foregroundStyle(.primary.opacity(0.85)).lineLimit(open ? nil : 4)
            if !open, text.count > 160 {
                Button("More") { withAnimation(Theme.smooth) { open = true } }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(link)
            }
        }
    }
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
