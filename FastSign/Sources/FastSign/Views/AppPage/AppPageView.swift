import SwiftUI

/// TestFlight-style app page: icon-tinted hero, one Get, fact strip, pre-flight table, other builds.
struct AppPageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.dismiss) private var dismiss
    let route: AppRoute

    @State private var selectedID: String?
    @State private var checks: [PreflightCheck] = []
    @State private var checked = false
    @State private var showAllBuilds = false
    @State private var showTitle = false
    /// Customise: the page itself becomes the editor while this is set.
    @State private var draft: CustomiseDraft?
    @State private var moreOpen = false
    @State private var tweakSheet: TweakInfo?
    @State private var buildsSheet = false
    @State private var find: String?
    @Namespace private var hero

    /// An IPA opened from a file: the page reads it instead of the catalogue.
    private var imported: ImportedApp? { model.importedApp(route.local) }
    private var group: AppGroup? {
        route.local == nil ? model.catalogue.group(for: route.groupKey) : imported?.group
    }
    private var iconPNG: Data? { imported?.inspection.iconPNG }

    /// A build picked under Other builds is installed exactly. A build the route names (a trending row, a pick,
    /// Latest, a link) moves to the newest on its line, so a fresh Get is never a version behind the update check.
    private var build: CatalogueBuild? {
        guard let group else { return nil }
        if let selectedID, let picked = group.builds.first(where: { $0.id == selectedID }) { return picked }
        if let wanted = route.buildID, let named = group.builds.first(where: { $0.id == wanted }) {
            return group.freshest(like: named)
        }
        return group.rowBuild
    }

    var body: some View {
        Group {
            if let group, let build {
                if AppPageStyle.chosen.isConcept, draft == nil {
                    concept(group: group, build: build)
                } else {
                    page(group: group, build: build)
                }
            } else if route.local == nil, model.catalogue.groupsComplete {
                // groupsComplete, not fullyLoaded: builds arrive a moment before they're grouped, and in that gap
                // the page would say the app isn't in your sources.
                EmptyState(title: "Not in your sources")
                    .frame(maxHeight: .infinity)
            } else {
                heroSkeleton
            }
        }
        .background {
            PaletteReader(url: group?.iconURL ?? build?.iconURL, data: iconPNG) { palette in
                IconGlow(palette: palette)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(draft != nil)
        // Every screen we can pop back to also asks for .visible. Leaving it implicit can strand
        // the bar hidden after an interactive swipe back from Configure.
        .toolbar(draft != nil || AppPageStyle.chosen == .configure ? .hidden : .visible, for: .tabBar)
        .toolbar {
            if draft != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { cancelEditing() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { finishEditing() }
                        .fontWeight(.semibold)
                        .disabled(!draftValid)
                }
            }
            // The name joins the bar once the hero has scrolled away (iOS 18+).
            ToolbarItem(placement: .principal) {
                if let group, draft == nil {
                    HStack(spacing: 8) {
                        AppIcon(url: group.iconURL ?? build?.iconURL, data: iconPNG, size: 24)
                        Text(group.name).font(.headline).lineLimit(1)
                    }
                    .opacity(showTitle ? 1 : 0)
                    .accessibilityHidden(!showTitle)
                }
            }
            if draft == nil, let group, let build {
                ToolbarItem(placement: .topBarTrailing) {
                    moreMenu(group: group, build: build)
                }
            }
        }
        .task(id: route.local) {
            if let key = route.local { await model.readImport(key) }
        }
        // A file that couldn't be read: back to where it was opened from, and the alert says why.
        .onChange(of: route.local.flatMap { model.imports[$0] } == .failed) { _, failed in
            if failed { dismiss() }
        }
        #if DEBUG
        .task(id: build?.id) { await customiseLens() }
        #endif
    }

    // MARK: More menu and Customise

    private func moreMenu(group: AppGroup, build: CatalogueBuild) -> some View {
        Menu {
            Button("Customise", systemImage: "paintbrush") { startEditing(group: group, build: build, copy: false) }
            Button("Install a Copy", systemImage: "plus.square.on.square") { startEditing(group: group, build: build, copy: true) }
            if let url = build.appURL {
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            if model.isCustomised(build.bundleID) {
                Divider()
                Button("Reset to Original", systemImage: "arrow.uturn.backward") {
                    withAnimation(Theme.smooth) { model.resetCustomisation(build.bundleID) }
                }
            }
        } label: {
            // A pen, not "...": Customise is the reason to open this menu, and dots never said so.
            Image(systemName: "pencil")
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Customise")
    }

    private func startEditing(group: AppGroup, build: CatalogueBuild, copy: Bool) {
        let newCopy = copy ? model.newCopy(of: build.bundleID, name: group.name) : nil
        let remembered = newCopy.map { $0.remembered ?? SignOptions() } ?? model.customisation(for: build.bundleID)
        var started = CustomiseDraft(originalID: build.bundleID, originalName: group.name,
                                     originalVersion: build.version, remembered: remembered)
        if let newCopy {
            started.bundleID = newCopy.bundleID
            started.name = newCopy.name
            started.suggestedCopyName = newCopy.name
        }
        withAnimation(Theme.smooth) { draft = started }
    }

    private var draftValid: Bool {
        guard let draft else { return false }
        return model.isValid(draft)
    }

    private func cancelEditing() {
        if let draft { model.discardIcon(draft.iconID) }
        closeEditor()
    }

    private func finishEditing() {
        guard let draft, draftValid else { return }
        model.commit(draft)
        closeEditor()
    }

    private func editorGet(build: CatalogueBuild) {
        guard let draft, draftValid else { return }
        model.get(build, draft: draft)
        closeEditor()
    }

    private func closeEditor() {
        withAnimation(Theme.smooth) { draft = nil; moreOpen = false }
    }

    @ViewBuilder private func editor(group: AppGroup, build: CatalogueBuild, margin: CGFloat) -> some View {
        // Not Binding($draft): that force-unwraps, and the editor still renders while it fades out after Get or Done
        // has cleared the draft. Fall back to the last value so the fading editor reads something real.
        if let current = draft {
            let binding = Binding(get: { draft ?? current }, set: { if draft != nil { draft = $0 } })
            CustomiseEditor(draft: binding, build: build, iconURL: group.iconURL ?? build.iconURL, iconData: iconPNG,
                            extensions: (imported?.inspection ?? build.inspection)?.extensions ?? [], moreOpen: $moreOpen, hero: hero,
                            get: { editorGet(build: build) })
                .padding(.horizontal, margin)
                .padding(.top, 8)
                .transition(.opacity)
        }
    }

    #if DEBUG
    /// `-FSLens customise`, `customise-more`, `customise-copy`, `customise-notifs-off` (AppModel.openCustomiseLens).
    private func customiseLens() async {
        guard let lens = model.customiseLens, draft == nil, let group, let build else { return }
        model.customiseLens = nil
        try? await Task.sleep(for: .milliseconds(700))
        let copy = lens == "customise-copy" || lens == "customise-notifs-off"
        startEditing(group: group, build: build, copy: copy)
        if lens == "customise-more" || lens == "customise-notifs-off" {
            try? await Task.sleep(for: .milliseconds(500))
            withAnimation(Theme.smooth) { moreOpen = true }
        }
    }
    #endif

    private func page(group: AppGroup, build: CatalogueBuild) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                let pick: (CatalogueBuild) -> Void = { picked in
                    withAnimation(Theme.smooth) {
                        selectedID = picked.id
                        proxy.scrollTo("top", anchor: .top)
                    }
                }
                Group {
                    if draft != nil {
                        // iPad too: one centred column, the editor needs no details beside it.
                        editor(group: group, build: build, margin: layout.margin)
                            .frame(maxWidth: layout.columns ? 560 : .infinity)
                            .frame(maxWidth: .infinity)
                    } else if layout.columns {
                        columns(group: group, build: build, pick: pick)
                    } else {
                        PaletteReader(url: group.iconURL ?? build.iconURL, data: iconPNG) { palette in
                            phone(group: group, build: build, tint: Self.tint(palette), pick: pick)
                        }
                    }
                }
                .padding(.bottom, 40)
            }
            #if DEBUG
            .task(id: build.id) { await pageLens(proxy: proxy, build: build) }
            #endif
            .scrollIndicators(.never)
            .scrollDismissesKeyboard(.interactively)
            .modifier(TitleOnScroll(show: $showTitle, threshold: 200))
            .onChange(of: moreOpen) { _, open in
                guard open else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(120))
                    withAnimation(Theme.smooth) { proxy.scrollTo("more", anchor: .top) }
                }
            }
        }
        .task(id: "\(build.id)|\(model.activeCertificate?.id ?? "-")") { await runChecks(build: build) }
    }

    /// A whole-page concept (AppPageStyle.isConcept): the page hands it everything it knows.
    private func concept(group: AppGroup, build: CatalogueBuild) -> some View {
        PaletteReader(url: group.iconURL ?? build.iconURL, data: iconPNG) { palette in
            let ctx = AppPageContext(
                group: group, build: build, builds: group.allDistinctBuilds(), iconURL: group.iconURL ?? build.iconURL,
                iconPNG: iconPNG, palette: palette, about: description(group: group, build: build),
                facts: facts(build, group: group), attention: attention, checked: checked,
                blocked: checks.worst == .blocker, imported: imported != nil,
                select: { picked in withAnimation(Theme.smooth) { selectedID = picked.id } })
            switch AppPageStyle.chosen {
            case .stage: StagePage(ctx: ctx)
            case .configure: ConfigurePage(ctx: ctx)
            case .deck: DeckPage(ctx: ctx)
            case .index: IndexPage(ctx: ctx)
            default: SheetPage(ctx: ctx)
            }
        }
        .task(id: "\(build.id)|\(model.activeCertificate?.id ?? "-")") { await runChecks(build: build) }
    }

    private func runChecks(build: CatalogueBuild) async {
        checked = false
        // Feed facts (encryption, extensions, tweaks) let the checks run before anything downloads. An
        // imported app has the real inspection already.
        let inspection = imported?.inspection ?? build.inspection
        var result = model.withLibraryChecks(await model.engine.preflight(inspection, sizeBytes: build.size,
                                                  minimumOS: build.minOS, bundleID: build.bundleID),
                                             bundleID: build.bundleID)
        // Without a certificate the engine stops before the app's own checks, but an encrypted file is worth
        // saying now: adding a certificate won't make it installable.
        if let inspection, imported != nil, inspection.blockedByEncryption,
           !result.contains(where: { $0.id == "app.encrypted" }) {
            result.insert(PreflightCheck(id: "app.encrypted", label: "Encrypted", value: "App Store copy",
                                         level: .blocker, detail: "Only decrypted IPAs can be signed."), at: 0)
        }
        withAnimation(Theme.smooth) {
            checks = result
            checked = true
        }
    }

    /// The page's lead: hero, Get, pre-flight (when `preflightHere`) and facts. One column on the phone; the left
    /// column on its own in the iPad's two columns.
    @ViewBuilder private func lead(group: AppGroup, build: CatalogueBuild, preflightHere: Bool, margin: CGFloat) -> some View {
        hero(group: group, build: build, margin: margin)
            .id("top")
        PrimaryGetButton(build: build, blocked: checks.worst == .blocker)
            .padding(.horizontal, margin + 8)
            .padding(.top, 20)

        if preflightHere {
            preflight
                .padding(.horizontal, margin + 8)
                .padding(.top, 12)
        }

        // No card behind the facts: a rounded rect under the Get capsule reads as two clashing shapes.
        FactStrip(facts: facts(build, group: group), fill: .clear)
            .padding(.horizontal, margin)
            .padding(.top, 24)
    }

    /// iPad, wide: hero and Get on the left (400), the details on the right, 48 apart. Inside each column the page
    /// margin is the column's edge.
    private func columns(group: AppGroup, build: CatalogueBuild, pick: @escaping (CatalogueBuild) -> Void) -> some View {
        let inColumn = PageLayout(margin: 0, width: layout.width, regular: true)
        let others = group.distinctBuilds(excluding: build)
        return HStack(alignment: .top, spacing: PageLayout.panelGap) {
            VStack(spacing: 0) {
                lead(group: group, build: build, preflightHere: false, margin: 0)
            }
            .frame(width: PageLayout.leadColumn)

            VStack(alignment: .leading, spacing: Theme.groupGap) {
                preflight
                let about = description(group: group, build: build)
                if !about.isEmpty { AppDescriptionView(description: about) }
                if !others.isEmpty {
                    otherBuilds(others, group: group, margin: 0, select: pick)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            // Level with the hero's icon, under the bar.
            .padding(.top, 8)
        }
        .environment(\.pageLayout, inColumn)
        .padding(.horizontal, layout.margin)
    }

    // MARK: Phone layouts

    static func tint(_ palette: IconPalette?) -> Color {
        guard let palette, palette.dominant.saturation > 0.15 else { return Color(white: 0.32) }
        return palette.dominant.field(maxBrightness: 0.8).color
    }

    /// The phone page in the chosen style (AppPageStyle, DEBUG `-FSPageStyle`).
    @ViewBuilder private func phone(group: AppGroup, build: CatalogueBuild, tint: Color,
                                    pick: @escaping (CatalogueBuild) -> Void) -> some View {
        let margin = layout.margin
        let quiet: (CatalogueBuild) -> Void = { picked in withAnimation(Theme.smooth) { selectedID = picked.id } }
        let open: (TweakInfo) -> Void = { if $0.hasDetail { tweakSheet = $0 } }
        let tweaks = BuildTweaks(build)
        let manyBuilds = group.allDistinctBuilds().count > 1
        Group {
            switch AppPageStyle.chosen {
            case .current, .stage, .configure, .deck, .index, .sheet:
                VStack(spacing: 0) {
                    lead(group: group, build: build, preflightHere: true, margin: margin)
                    aboutSection(group: group, build: build)
                    let others = group.distinctBuilds(excluding: build)
                    if !others.isEmpty {
                        otherBuilds(others, group: group, margin: margin, select: pick)
                            .padding(.top, Theme.groupGap)
                    }
                }
            case .shelf:
                VStack(spacing: 0) {
                    hero(group: group, build: build, margin: margin).id("top")
                    if manyBuilds {
                        BuildShelf(group: group, current: build, tint: tint, select: quiet)
                            .padding(.top, 22)
                    }
                    getAndFacts(group: group, build: build, margin: margin, top: manyBuilds ? 16 : 20)
                    if !tweaks.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeader(title: "Tweaks")
                            TweakRowsCard(tweaks: tweaks, tint: tint, open: open).padding(.horizontal, margin)
                        }
                        .padding(.top, Theme.groupGap)
                        .id("tweaks")
                    }
                    aboutSection(group: group, build: build)
                }
            case .menu:
                VStack(spacing: 0) {
                    hero(group: group, build: build, margin: margin,
                         chooseBuild: manyBuilds ? { buildsSheet = true } : nil).id("top")
                    getAndFacts(group: group, build: build, margin: margin, top: 20)
                    if !tweaks.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeader(title: "Tweaks")
                            TweakTiles(tweaks: tweaks, tint: tint, open: open).padding(.horizontal, margin)
                        }
                        .padding(.top, Theme.groupGap)
                        .id("tweaks")
                    }
                    aboutSection(group: group, build: build)
                }
            case .list:
                VStack(spacing: 0) {
                    compactHero(group: group, build: build, margin: margin).id("top")
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "Builds")
                        buildAccordion(group: group, current: build, tint: tint, margin: margin, select: quiet, open: open)
                    }
                    .padding(.top, 26)
                    .id("builds")
                    aboutSection(group: group, build: build)
                }
            case .find:
                VStack(spacing: 0) {
                    hero(group: group, build: build, margin: margin).id("top")
                    getAndFacts(group: group, build: build, margin: margin, top: 20)
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "Tweaks")
                        TweakFinder(group: group, current: build, tint: tint, find: $find, select: quiet, open: open)
                    }
                    .padding(.top, Theme.groupGap)
                    .id("tweaks")
                    aboutSection(group: group, build: build)
                }
            case .grid:
                VStack(spacing: 0) {
                    hero(group: group, build: build, margin: margin).id("top")
                    getAndFacts(group: group, build: build, margin: margin, top: 20)
                    if manyBuilds {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeader(title: "Compare builds")
                            BuildCompareGrid(group: group, current: build, tint: tint, select: quiet, open: open)
                        }
                        .padding(.top, Theme.groupGap)
                        .id("tweaks")
                    } else if !tweaks.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeader(title: "Tweaks")
                            TweakRowsCard(tweaks: tweaks, tint: tint, open: open).padding(.horizontal, margin)
                        }
                        .padding(.top, Theme.groupGap)
                        .id("tweaks")
                    }
                    aboutSection(group: group, build: build)
                }
            }
        }
        .sheet(item: $tweakSheet) { TweakDetailSheet(tweak: $0, tint: tint) }
        .sheet(isPresented: $buildsSheet) {
            BuildPickerSheet(group: group, current: build, tint: tint, select: quiet)
        }
    }

    @ViewBuilder private func getAndFacts(group: AppGroup, build: CatalogueBuild, margin: CGFloat, top: CGFloat) -> some View {
        PrimaryGetButton(build: build, blocked: checks.worst == .blocker)
            .padding(.horizontal, margin + 8)
            .padding(.top, top)
        preflight
            .padding(.horizontal, margin + 8)
            .padding(.top, 12)
        FactStrip(facts: facts(build, group: group), fill: .clear)
            .padding(.horizontal, margin)
            .padding(.top, 24)
    }

    @ViewBuilder private func aboutSection(group: AppGroup, build: CatalogueBuild) -> some View {
        let about = description(group: group, build: build)
        if !about.isEmpty {
            AppDescriptionView(description: about)
                .padding(.top, Theme.groupGap)
        }
    }

    /// List style: icon beside the name, so the builds start high on the screen.
    private func compactHero(group: AppGroup, build: CatalogueBuild, margin: CGFloat) -> some View {
        HStack(spacing: 16) {
            AppIcon(url: group.iconURL ?? build.iconURL, data: iconPNG, size: 88)
            VStack(alignment: .leading, spacing: 3) {
                Text(group.name).font(.title.bold()).lineLimit(1).minimumScaleFactor(0.8)
                Text([build.version.isEmpty ? nil : "Version \(build.version)", build.size.map { Fmt.size($0) }]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, margin + 4)
        .padding(.top, 8)
    }

    /// List style: every build as its own card; the chosen one opens with Get, facts and its tweaks.
    private func buildAccordion(group: AppGroup, current: CatalogueBuild, tint: Color, margin: CGFloat,
                                select: @escaping (CatalogueBuild) -> Void,
                                open: @escaping (TweakInfo) -> Void) -> some View {
        // The chosen build first, open; the rest below it, newest first.
        let everything = group.allDistinctBuilds()
        let all = everything.filter { group.isSameBuild($0, current) } + everything.filter { !group.isSameBuild($0, current) }
        let shown = showAllBuilds ? all : Array(all.prefix(8))
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(shown) { build in
                let on = group.isSameBuild(build, current)
                VStack(spacing: 0) {
                    Button { if !on { select(build) } } label: {
                        BuildListRow(group: group, build: build, on: on, tint: tint)
                    }
                    .buttonStyle(.plain)
                    if on {
                        PrimaryGetButton(build: current, blocked: checks.worst == .blocker)
                            .padding(.horizontal, 14)
                            .padding(.top, 4)
                        preflight.padding(.horizontal, 14).padding(.top, 10)
                        FactStrip(facts: facts(current, group: group), fill: .clear)
                            .padding(.top, 18)
                            .padding(.bottom, BuildTweaks(current).isEmpty ? 16 : 6)
                        let tweaks = BuildTweaks(current)
                        if !tweaks.isEmpty {
                            RowSeparator().padding(.top, 10)
                            TweakRowsCard(tweaks: tweaks, tint: tint, limit: 4, card: false, open: open)
                                .padding(.bottom, 6)
                        }
                    }
                }
                .background(on ? Theme.raised : Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                .padding(.horizontal, margin)
            }
            if all.count > shown.count {
                Button("Show all \(all.count)") { withAnimation(Theme.smooth) { showAllBuilds = true } }
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, margin + 20)
            }
        }
    }

    #if DEBUG
    /// `-FSPageScroll tweaks|builds` scrolls there, `-FSPageSheet tweak|builds` opens a sheet, `-FSPageFind <id>`
    /// picks a tweak in the Find style: for screenshots of each style.
    private func pageLens(proxy: ScrollViewProxy, build: CatalogueBuild) async {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: "FSPageFind"), find == nil { find = id }
        try? await Task.sleep(for: .milliseconds(900))
        if let anchor = defaults.string(forKey: "FSPageScroll") { proxy.scrollTo(anchor, anchor: .top) }
        switch defaults.string(forKey: "FSPageSheet") {
        case "tweak": tweakSheet = BuildTweaks(build).shown.first(where: \.hasDetail)
        case "builds": buildsSheet = true
        default: break
        }
    }
    #endif

    // MARK: Hero

    private func hero(group: AppGroup, build: CatalogueBuild, margin: CGFloat, chooseBuild: (() -> Void)? = nil) -> some View {
        let custom = model.customisation(for: build.bundleID)
        return VStack(spacing: 6) {
            AppIcon(url: custom.iconID == nil ? group.iconURL ?? build.iconURL : nil,
                    data: AppModel.iconPreview(custom.iconID) ?? iconPNG, size: 112)
                .id(custom.iconID ?? "original")
                .matchedGeometryEffect(id: "icon", in: hero)
                .padding(.bottom, 10)
            Text(custom.displayName ?? group.name)
                .font(.title.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let chooseBuild {
                Button(action: chooseBuild) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        subtitle(build: build, groupName: group.name)
                        Image(systemName: "chevron.down").font(.subheadline.weight(.semibold))
                    }
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                subtitle(build: build, groupName: group.name)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, margin)
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .contentTransition(.opacity)
    }

    @ViewBuilder private func subtitle(build: CatalogueBuild, groupName: String) -> some View {
        // The build and how old it is, on one line; a customised app says so in words. Nothing is cut: a long
        // build name wraps, and non-breaking spaces keep the date in one piece at the end of the last line.
        let variant = variant(of: build)
        let name = model.isCustomised(build.bundleID) ? (variant.map { "\($0), customised" } ?? "Customised") : variant
        let when = (imported == nil ? Fmt.age(build.date) : nil)?.replacingOccurrences(of: " ", with: "\u{00A0}")
        if let name {
            Text(when.map { "\(name)\u{00A0}·\u{00A0}\($0)" } ?? name).lineLimit(3).multilineTextAlignment(.center)
        } else if let when {
            Text("Added \(when)")
        }
    }

    private func facts(_ build: CatalogueBuild, group: AppGroup) -> [FactStrip.Fact] {
        var facts: [FactStrip.Fact] = []
        // Under "YTKACE 1.2.2" a bare "Version" would read as the tweak's: name the app it belongs to.
        let versionLabel = variant(of: build) == nil ? "Version" : group.name
        if !build.version.isEmpty { facts.append(.init(label: versionLabel, value: build.version)) }
        if let size = build.size, size > 0 { facts.append(.init(label: "Size", value: Fmt.size(size))) }
        if let minOS = build.minOS, !minOS.isEmpty { facts.append(.init(label: "Needs iOS", value: minOS)) }
        // Aggregated repos list every uploader ("AppDB / DPixel / ..."): the first one is enough here.
        let source = build.sourceName.components(separatedBy: " / ").first?.trimmingCharacters(in: .whitespaces) ?? ""
        if !source.isEmpty { facts.append(.init(label: "Source", value: source, mono: false)) }
        return facts
    }

    /// About (the App Store's words, or the app's own repo text when the App Store doesn't have it) and this
    /// build's note. DEBUG `-FSDescFixture 1` shows fixed text for layout checks.
    private func description(group: AppGroup, build: CatalogueBuild) -> AppDescription {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "FSDescFixture") {
            return AppDescription(
                about: "Get the official YouTube app on iPhones and iPads. See what the world is watching, from the hottest music videos to what's popular in gaming, fashion, beauty, news, learning and more. Subscribe to channels you love, create content of your own, share with friends and watch on any device.",
                aboutSource: "From the App Store",
                note: "YTLite 6.0.2. Adds DontEatMyContent, YouTubeNativeShare, Return YouTube Dislike and the Open in YouTube Safari extension.")
        }
        #endif
        let about = model.catalogue.about(for: group)
        return AppDescription(about: about?.text, aboutSource: about?.sourceLabel, note: model.catalogue.buildNote(build))
    }

    /// An imported file has no build line, whatever a source carrying the same bundle ID calls its builds.
    private func variant(of build: CatalogueBuild) -> String? {
        imported == nil ? model.catalogue.variant(of: build) : nil
    }

    // MARK: Pre-flight

    /// Checks that need the user: warnings and blockers only. Everything fine collapses to one line.
    private var attention: [PreflightCheck] {
        checks.filter { $0.level == .warning || $0.level == .blocker }
    }

    @ViewBuilder private var preflight: some View {
        Group {
            if checked, !attention.isEmpty {
                PreflightTable(checks: attention)
                    .transition(.opacity)
            }
        }
        .sensoryFeedback(trigger: checks.worst == .blocker && checked) { _, blocked in blocked ? .warning : nil }
    }

    private var heroSkeleton: some View {
        VStack(spacing: 6) {
            Squircle().fill(Theme.raised).frame(width: 112, height: 112).padding(.bottom, 10)
            Text("App name").font(.title.bold())
            Text("Build 1.0").font(.body).foregroundStyle(.secondary)
            Capsule().fill(Theme.raised).frame(height: 50)
                .padding(.horizontal, 8)
                .padding(.top, 20)
            Spacer()
        }
        .padding(.horizontal, layout.margin)
        .padding(.top, 8)
        .redacted(reason: .placeholder)
        .accessibilityLabel("Loading")
    }

    // MARK: Other builds

    /// One row per distinct build: its own cleaned name and version ("YTKACE 1.2.2"), or the app and its version
    /// for a plain build. Duplicates (same build from several uploaders, older iOS ports) are collapsed upstream.
    private func otherBuilds(_ others: [CatalogueBuild], group: AppGroup, margin: CGFloat,
                             select: @escaping (CatalogueBuild) -> Void) -> some View {
        let shown = showAllBuilds ? others : Array(others.prefix(8))
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Other builds")
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, other in
                    Button { select(other) } label: {
                        HStack(spacing: 12) {
                            Text(group.variant(of: other) ?? "\(group.name) \(other.version)")
                                .font(.body)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.forward")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .bottom) {
                        if i < shown.count - 1 { RowSeparator(leadingInset: 20) }
                    }
                }
            }
            .cardBackground()
            .padding(.horizontal, margin)
            if others.count > shown.count {
                Button("Show all \(others.count)") { withAnimation(Theme.smooth) { showAllBuilds = true } }
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, margin + 20)
                    .padding(.top, 4)
            }
        }
    }
}

/// The page's one lime action. Get becomes live progress in place, then Open.
struct PrimaryGetButton: View {
    @Environment(AppModel.self) private var model
    let build: CatalogueBuild
    var blocked = false

    var body: some View {
        let state = model.getState(bundleID: build.bundleID, version: build.version)
        ZStack {
            switch state {
            case .progress:
                Group {
                    if let session = model.session(for: build.bundleID) {
                        LiveProgressCapsule(session: session)
                    } else {
                        ProgressCapsule(progress: 0, label: "")
                    }
                }
                .onTapGesture { model.showInstallSheet = true }
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            case .open where model.needsReapply(build.bundleID):
                // Customised since it was installed: Reinstall re-signs it with the new choices.
                PrimaryButton(title: "Reinstall", enabled: !blocked) { model.get(build) }
            case .open:
                PrimaryButton(title: "Open") { model.open(build.bundleID) }
            case .update:
                PrimaryButton(title: "Update", enabled: !blocked) { model.get(build) }
            case .get:
                PrimaryButton(title: "Get", enabled: !blocked) { model.get(build) }
            case .blocked:
                VStack(spacing: 8) {
                    PrimaryButton(title: "Get", enabled: false) {}
                    Text("Another install is running").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .animation(Theme.morph, value: state)
    }
}

/// ProgressCapsule following a running session. Reads the stage and progress here, not in the page.
struct LiveProgressCapsule: View {
    let session: InstallSession

    var body: some View {
        ProgressCapsule(progress: session.progress, label: label)
    }

    private var label: String {
        for step in InstallSession.Step.allCases where session.state(of: step) == .active {
            return session.label(for: step)
        }
        return session.label(for: .sign)
    }
}

/// A 50pt capsule that fills with lime. Text is black over lime and primary over the track.
/// The track is the same glass as the Get button it replaces, so Get reads as filling up in place.
struct ProgressCapsule: View {
    var progress: Double
    var label: String

    var body: some View {
        GeometryReader { geo in
            let filled = max(50, geo.size.width * progress)
            ZStack(alignment: .leading) {
                Color.clear.glassCapsule(interactive: false)
                content.foregroundStyle(.primary)
                Capsule().fill(Theme.lime).frame(width: filled)
                content.foregroundStyle(.black)
                    .mask(alignment: .leading) { Capsule().frame(width: filled) }
            }
            .animation(.linear(duration: 0.25), value: progress)
        }
        .frame(height: 50)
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

/// Flips `show` once the scroll offset passes `threshold`, so a page can put its title in the bar. iOS 18+;
/// earlier systems keep the bar empty.
struct TitleOnScroll: ViewModifier {
    @Binding var show: Bool
    var threshold: CGFloat
    var animation: Animation? = .smooth(duration: 0.25)

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top > threshold
            } action: { _, past in
                if let animation {
                    withAnimation(animation) { show = past }
                } else {
                    show = past
                }
            }
        } else {
            content
        }
    }
}
