import SwiftUI

/// "Choose a build" (2026-12-20): every flavour as a small print, stacked so each
/// tucks under the next. Only facts every build has: its name and version, the tweaks it carries (or the app
/// version and date when it has none), how many versions exist, and whether this iPhone can run it.
/// Tapping a print picks it at once; Versions opens that flavour's uploads.
struct ConfigurePicker: View {
    let ctx: AppPageContext
    let choices: ConfigureChoices
    let tint: Color
    /// Called just before the sheet dismisses itself, so the page can bring its card back during the slide down.
    var leaving: () -> Void = {}
    @ViewState private var path: [String] = []
    @ViewState private var older = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Choose a build").font(.system(size: 24, weight: .bold))
                        Spacer()
                        closeButton
                    }
                    .padding(.top, 20)
                    .padding(.bottom, 14)
                    let current = choices.currentFlavour?.id
                    let lists = choices.split()
                    let shown = older ? lists.recent + lists.older : lists.recent
                    VStack(spacing: -ConfigurePickerCard.tuck) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { i, flavour in
                            let edition = choices.displayedEdition(for: flavour)
                            ConfigurePickerCard(ctx: ctx, flavour: flavour, edition: edition, tint: tint,
                                                selected: flavour.id == current,
                                                last: i == shown.count - 1,
                                                pick: { pick(edition.build) },
                                                versions: { path.append(flavour.id) })
                                .zIndex(Double(i))
                                .id(flavour.id)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    if !lists.older.isEmpty {
                        Button { withAnimation(Theme.smooth) { older.toggle() } } label: {
                            HStack(spacing: 5) {
                                Text(older ? "Hide older builds" : "Show \(lists.older.count) older builds")
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 12, weight: .bold))
                                    .rotationEffect(.degrees(older ? 180 : 0))
                                    .accessibilityHidden(true)
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.primary.opacity(0.6))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 6)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.never)
            .onAppear {
                let shown = choices.split().recent
                if let i = shown.firstIndex(where: { $0.id == choices.currentFlavour?.id }), i > 4 {
                    proxy.scrollTo(shown[i].id, anchor: .center)
                }
            }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                if let flavour = choices.flavours.first(where: { $0.id == id }) {
                    ConfigureVersions(ctx: ctx, choices: choices, flavour: flavour, tint: tint, pick: pick, back: { path.removeLast() })
                }
            }
            .background(ConfigureSheetBackground(tint: tint))
        }
        #if DEBUG
        .task {
            if UserDefaults.standard.integer(forKey: "FSPicker") == 2,
               let id = choices.flavours.first(where: { $0.editions.count > 1 || $0.hasMultipleSources })?.id {
                try? await Task.sleep(for: .seconds(1)); path = [id]
            }
        }
        #endif
        // Full height like Settings and Add Certificate: on iOS 26 only a full-height sheet sits flush to the screen
        // edges; partial heights float inset.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground { ConfigureSheetBackground(tint: tint) }
    }

    private var closeButton: some View {
        Button { leaving(); dismiss() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.8))
                .frame(width: 32, height: 32)
                .background(Color.primary.opacity(0.1), in: Circle())
        }
        .accessibilityLabel("Close")
    }

    private func pick(_ build: CatalogueBuild) {
        ctx.select(build)
        leaving()
        dismiss()
    }
}

// MARK: - One flavour

private struct ConfigurePickerCard: View {
    static let tuck: CGFloat = 11
    let ctx: AppPageContext
    let flavour: ConfigureChoices.Flavour
    let edition: ConfigureChoices.Edition
    let tint: Color
    let selected: Bool
    let last: Bool
    var pick: () -> Void
    var versions: () -> Void
    var showVersions = true
    /// Gold only for FastSign's exact recommended edition, the app's colour for everything else.
    private var isRecommended: Bool { flavour.isRecommended(edition) }
    private var hasVersions: Bool { showVersions && (flavour.editions.count > 1 || flavour.hasMultipleSources) }
    private var showsFooter: Bool { selected || hasVersions }
    private var accent: Color { isRecommended ? ConfigureGold.deep : tint }
    @Environment(\.tintedCard) private var card

    var body: some View {
        let light = card.isLight
        let build = edition.build
        let runs = AppGroup.runsHere(build)
        let shape = UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: last ? 18 : 0,
                                           bottomTrailingRadius: last ? 18 : 0, topTrailingRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: pick) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(flavour.name)
                            .font(.system(size: 17, weight: .semibold))
                            .lineLimit(1)
                        if let version = flavour.version ?? edition.nameLabel?.version {
                            Text(version)
                                .font(.custom(Mono.regular, size: 14, relativeTo: .body))
                                .foregroundStyle(Color.primary.opacity(0.8))
                                .lineLimit(1)
                        }
                        if isRecommended {
                            Image(systemName: "star.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(light ? ConfigureGold.deep : ConfigureGold.star)
                                .accessibilityLabel("FastSign pick")
                        }
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(card.ink(accent))
                                .accessibilityHidden(true)
                        }
                        Spacer(minLength: 0)
                    }
                    Text(subline(build, runs: runs))
                        .font(.footnote)
                        .foregroundStyle(runs ? Color.primary.opacity(0.62) : Theme.caution.opacity(0.9))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 15)
                .padding(.top, 11)
                .padding(.bottom, showsFooter ? 9 : 11 + (last ? 0 : Self.tuck))
                .contentShape(Rectangle())
            }
            .buttonStyle(ConfigureCardPress())

            if showsFooter {
                Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5).padding(.horizontal, 15)
                HStack(spacing: 6) {
                    if selected {
                        footer(build)
                            .font(.footnote)
                            .foregroundStyle(Color.primary.opacity(0.75))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                    } else {
                        Spacer(minLength: 0)
                    }
                    if hasVersions {
                        Button(action: versions) {
                            HStack(spacing: 3) {
                                Text(flavour.versionCountLabel)
                                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                                    .accessibilityHidden(true)
                            }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(card.ink(accent))
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 15)
                .padding(.top, 4)
                .padding(.bottom, 6 + (last ? 0 : Self.tuck))
            }
        }
        .background {
            ZStack {
                card.base
                LinearGradient(colors: [accent.opacity(card.wash(selected ? 0.34 : isRecommended ? 0.22 : 0.13)),
                                        accent.opacity(card.wash(selected ? 0.08 : isRecommended ? 0.05 : 0.02))],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
                LinearGradient(colors: [.white.opacity(0.05), .clear], startPoint: .leading, endPoint: .trailing)
                Color.clear.overlay(alignment: .topTrailing) {
                    ConfigureEtch(colour: card.ink(accent), strength: selected ? 0.42 : isRecommended ? 0.22 : 0)
                        .frame(width: 139, height: 129)
                        .offset(x: 30, y: -26)
                }
            }
            .clipShape(shape)
        }
        .tintedCardEdge(shape)
        .overlay {
            if isRecommended {
                shape.strokeBorder(LinearGradient(colors: [light ? ConfigureGold.deep : ConfigureGold.star.opacity(0.45),
                                                            Color.primary.opacity(0.02)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
            }
        }
        .opacity(runs ? 1 : 0.7)
        .animation(Theme.smooth, value: selected)
    }

    /// The tweaks it carries; with none, what it is and when it arrived.
    private func subline(_ build: CatalogueBuild, runs: Bool) -> String {
        if !runs, let os = build.minOS { return "Needs iOS \(ConfigurePrint.short(os)) or later" }
        let n = BuildTweaks(build).shown.count
        let what = n == 0 ? "\(ctx.group.name) \(build.version)" : n == 1 ? "1 tweak" : "\(n) tweaks"
        let source = ConfigureChoices.source(build)
        return [what, source.isEmpty ? nil : source, Fmt.age(build.date)].compactMap { $0 }.joined(separator: " · ")
    }

    private func footer(_ build: CatalogueBuild) -> Text {
        let size = build.size.flatMap { $0 > 0 ? Fmt.size($0) : nil }
        return Text(size ?? "")
    }
}

private struct ConfigureCardPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - A flavour's versions

private struct ConfigureVersions: View {
    let ctx: AppPageContext
    let choices: ConfigureChoices
    let flavour: ConfigureChoices.Flavour
    let tint: Color
    var pick: (CatalogueBuild) -> Void
    var back: () -> Void
    /// Versions whose other copies are showing. The one holding the build in use starts open.
    @ViewState private var open: Set<String> = []
    @Environment(\.tintedCard) private var card

    var body: some View {
        let groups = choices.versionGroups(for: flavour)
        let shown = flavour.editions.first { $0.builds.contains { $0.id == ctx.build.id } } ?? flavour.best
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    Text("Versions").font(.headline)
                    HStack {
                        Button(action: back) {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                                    .accessibilityHidden(true)
                                Text("Builds")
                            }
                            .foregroundStyle(card.ink(tint))
                        }
                        Spacer()
                    }
                }
                .padding(.top, 22)
                .padding(.bottom, 18)

                ConfigurePickerCard(ctx: ctx, flavour: flavour, edition: shown,
                                    tint: tint, selected: false, last: true, pick: {}, versions: {}, showVersions: false)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                VStack(spacing: 10) {
                    ForEach(groups) { group in versionCard(group) }
                }
                .padding(.top, 14)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
        .scrollIndicators(.never)
        .toolbar(.hidden, for: .navigationBar)
        .background(ConfigureSheetBackground(tint: tint))
        .onAppear { open = Set(groups.filter { $0.holdsCurrent || groups.count == 1 }.map(\.id)) }
    }

    /// One version: the copy to install, then the others folded behind a count.
    private func versionCard(_ group: ConfigureChoices.VersionGroup) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let isOpen = open.contains(group.id)
        return VStack(spacing: 0) {
            choice(group.lead, title: group.lead.appVersion, detail: group.leadDetail, isVersion: true)
            if !group.copies.isEmpty {
                line
                Button {
                    withAnimation(Theme.smooth) { if isOpen { open.remove(group.id) } else { open.insert(group.id) } }
                } label: {
                    HStack {
                        Text(group.copiesLabel)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .bold))
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(card.ink(tint))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isOpen ? "Showing" : "Hidden")
                if isOpen {
                    ForEach(group.copies) { copy in
                        line
                        choice(copy.row, title: copy.title, detail: copy.detail, isVersion: false)
                    }
                    .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, 15)
        .background(Color.primary.opacity(card.isLight ? 0.05 : 0.07), in: shape)
        .clipShape(shape)
    }

    private var line: some View { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5) }

    private func choice(_ row: ConfigureChoices.VersionRow, title: String, detail: String, isVersion: Bool) -> some View {
        Button { pick(row.edition.build) } label: { versionRow(row, title: title, detail: detail, isVersion: isVersion) }
            .buttonStyle(ConfigureCardPress())
            .contextMenu { detailsMenu(row) }
    }

    /// Two quiet lines: the version (or how a copy differs), optional pick star, size right; then what else it is and
    /// the tick.
    private func versionRow(_ row: ConfigureChoices.VersionRow, title: String, detail: String, isVersion: Bool) -> some View {
        let runs = row.incompatibleOS == nil
        let hasSecondLine = !detail.isEmpty || row.incompatibleOS != nil || row.isCurrent
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(isVersion ? .custom(Mono.regular, size: 18, relativeTo: .title3) : .body)
                    .foregroundStyle(Color.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(isVersion ? 1 : 2)
                    .minimumScaleFactor(isVersion ? 0.8 : 1)
                if row.isRecommended {
                    Image(systemName: "star.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(card.isLight ? ConfigureGold.deep : ConfigureGold.star)
                        .accessibilityLabel("FastSign pick")
                }
                Spacer(minLength: 8)
                if !row.size.isEmpty {
                    Text(row.size)
                        .font(Mono.font(.footnote, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.75))
                        .lineLimit(1)
                }
            }
            if hasSecondLine {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    HStack(spacing: 4) {
                        if !detail.isEmpty {
                            Text(detail)
                                .font(.footnote)
                                .foregroundStyle(Color.primary.opacity(0.55))
                                .lineLimit(1)
                        }
                        if let os = row.incompatibleOS {
                            if !detail.isEmpty {
                                Text("·").font(.footnote).foregroundStyle(Color.primary.opacity(0.55))
                            }
                            Text(os)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(Theme.caution)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    if row.isCurrent {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(card.ink(tint))
                            .accessibilityLabel("Current")
                    }
                }
            }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .opacity(runs ? 1 : 0.72)
    }

    /// A long press exposes the exact file facts and lets someone choose an alternate verified copy.
    @ViewBuilder private func detailsMenu(_ row: ConfigureChoices.VersionRow) -> some View {
        Section("Technical details") {
            ForEach(row.technical) { item in
                Text("\(item.label): \(item.value)")
            }
        }
        Section("Download source") {
            ForEach(row.sources) { source in
                if source.isCurrent {
                    Label(source.label, systemImage: "checkmark")
                } else {
                    Button { pick(source.build) } label: {
                        Text(source.label)
                    }
                }
            }
        }
    }
}

/// The sheet's canvas: near black in dark, grouped background in light, lit from the top by the icon's colour.
private struct ConfigureSheetBackground: View {
    let tint: Color
    @Environment(\.tintedCard) private var card
    var body: some View {
        let light = card.isLight
        ZStack(alignment: .top) {
            light ? Theme.sheet : Color(red: 0.045, green: 0.045, blue: 0.05)
            RadialGradient(colors: [tint.opacity(card.wash(0.3)), tint.opacity(card.wash(0.08)), .clear], center: .top, startRadius: 0, endRadius: 420)
                .frame(height: 520)
        }
        .ignoresSafeArea()
    }
}
