import SwiftUI

/// The app page: Configure, with the Customise editor in its place while editing.
struct AppPageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.dismiss) private var dismiss
    let route: AppRoute

    @ViewState private var selectedCertificateID: CertificateIDChoice?
    @ViewState private var selectedID: String?
    @ViewState private var checks: [PreflightCheck] = []
    // Feed refreshes can change compatibility without changing a build's identifier.
    private struct CheckInputs: Equatable {
        let build: CatalogueBuild
        let localInspection: AppInspection?
        let certificate: Certificate?
        let targetID: String?
    }
    @ViewState private var checkedKey: CheckInputs?
    /// What an imported app would be signed with; a change signs it again.
    private struct SignAheadInputs: Equatable {
        let build: CatalogueBuild?
        let options: SignOptions?
        let draft: SignOptions?
        let certificate: String?
    }
    /// Customise: the page itself becomes the editor while this is set.
    @ViewState private var draft: CustomiseDraft?
    /// The certificate ID selected when Customise opened, for Cancel to put back.
    @ViewState private var certificateIDBefore: CertificateIDChoice?
    @ViewState private var pageID = UUID()

    /// An IPA opened from a file: the page reads it instead of the catalogue.
    private var imported: ImportedApp? { model.importedApp(route.local) }
    private var group: AppGroup? {
        route.local == nil ? model.catalogue.group(for: route.groupKey) : imported?.group
    }
    private var iconPNG: Data? { imported?.inspection.iconPNG }

    /// A row with its own Get action must open the very same edition, even far down Latest.
    /// Only unpinned links follow the newest release on their line.
    private var build: CatalogueBuild? {
        guard let group else { return nil }
        if let id = selectedID ?? (route.exactEdition ? route.buildID : nil) {
            if let exact = group.builds.first(where: { $0.id == id }) { return exact }
            // A Latest row can be replaced during a background refresh: fall back instead of stranding the page.
            if route.exactEdition { return group.rowBuild }
            return nil
        }
        if let wanted = route.buildID, let named = group.builds.first(where: { $0.id == wanted }) {
            return group.freshest(like: named)
        }
        return group.rowBuild
    }

    var body: some View {
        PaletteReader(url: group?.iconURL ?? build?.iconURL, data: iconPNG) { palette in
            page(palette)
                .background { IconGlow(palette: palette) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(draft != nil)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if draft != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { cancelEditing() }
                }
                ToolbarItem(placement: .principal) {
                    Text("Customise").font(.headline).accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { finishEditing() }
                        .fontWeight(.semibold)
                        .disabled(!draftValid)
                }
            }
            if draft == nil, let group, let build {
                ToolbarItem(placement: .topBarTrailing) {
                    moreMenu(group: group, build: build)
                }
            }
        }
        .onAppear { model.openAppPages.insert(pageID) }
        .onDisappear {
            // Its button already said Open: no bar afterwards to say it again.
            if let build, model.session(for: build.bundleID)?.isDone == true, !model.showInstallSheet { model.endedSessionClosed() }
            model.openAppPages.remove(pageID)
        }
        .task(id: route.local) {
            if let key = route.local { await model.readImport(key) }
        }
        .task(id: SignAheadInputs(build: build, options: build.map { model.rememberedOptions(for: $0.bundleID) },
                                  draft: draftValid ? draft?.signOptions() : nil, certificate: build.flatMap(signing)?.id)) {
            if let build { await model.signAhead(build, draft: draftValid ? draft?.signOptions() : nil) }
        }
        // A file that couldn't be read: back to where it was opened from, and the alert says why.
        .onChange(of: route.local.flatMap { model.imports[$0] } == .failed) { _, failed in
            if failed { dismiss() }
        }
        // On from the start when that's the copy on the iPhone.
        .onChange(of: build.flatMap(suggestion), initial: true) { _, _ in
            selectedCertificateID = build.flatMap { model.installedChoice(for: $0, options: draft?.options) }
            certificateIDBefore = selectedCertificateID
        }
        #if DEBUG
        .task(id: build?.id) { await customiseLens() }
        #endif
    }

    @ViewBuilder private func page(_ palette: IconPalette?) -> some View {
        if let group, let build {
            let key = checkInputs(build)
            Group {
                if let draft {
                    editor(draft, group: group, build: build, palette: palette)
                } else {
                    configure(group: group, build: build, palette: palette)
                }
            }
            .task(id: key) { await runChecks(key) }
        } else if route.local == nil, model.catalogue.groupsComplete {
            // groupsComplete, not fullyLoaded: builds arrive a moment before they're grouped, and in that gap
            // the page would say the app isn't in your sources.
            EmptyState(title: "Not in your sources")
                .frame(maxHeight: .infinity)
        } else {
            heroSkeleton
        }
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
        // A duplicate starts plain, whatever the original was customised with.
        var started = CustomiseDraft(originalID: build.bundleID, originalName: group.name, originalVersion: build.version,
                                     remembered: copy ? SignOptions() : model.customisation(for: build.bundleID))
        if copy { model.duplicate(&started) }
        certificateIDBefore = selectedCertificateID
        withAnimation(Theme.smooth) { draft = started }
    }

    private var draftValid: Bool {
        guard let draft else { return false }
        return model.isValid(draft)
    }

    private func cancelEditing() {
        if let draft { model.discardIcons(draft) }
        selectedCertificateID = certificateIDBefore
        closeEditor()
    }

    private func finishEditing() {
        guard let draft, draftValid else { return }
        model.commit(draft)
        closeEditor()
    }

    private func editorGet(build: CatalogueBuild) {
        guard let draft, draftValid else { return }
        if let selectedCertificateID, !draft.isCopy {
            model.commit(draft)
            model.get(build, using: selectedCertificateID)
        } else {
            model.get(build, draft: draft)
        }
        closeEditor()
    }

    private func closeEditor() {
        withAnimation(Theme.smooth) { draft = nil }
    }

    private func editor(_ current: CustomiseDraft, group: AppGroup, build: CatalogueBuild, palette: IconPalette?) -> some View {
        // Not Binding($draft): that force-unwraps, and the editor still renders while it fades out after Get or Done
        // has cleared the draft. Fall back to the last value so the fading editor reads something real.
        let binding = Binding(get: { draft ?? current }, set: { if draft != nil { draft = $0 } })
        return CustomiseEditor(draft: binding, build: build, iconURL: group.iconURL ?? build.iconURL, iconData: iconPNG,
                               extensions: (imported?.inspection ?? build.inspection)?.extensions ?? [],
                               tint: Self.tint(palette), suggestion: suggestion(build),
                               selectedCertificateID: $selectedCertificateID,
                               attention: editorAttention(current, build: build), get: { editorGet(build: build) })
            .transition(.opacity)
    }

    #if DEBUG
    /// `-FSLens customise*` (AppModel.openCustomiseLens).
    /// The editor scrolls itself to what the lens is about.
    private func customiseLens() async {
        guard let lens = model.customiseLens, draft == nil, let group, let build else { return }
        model.customiseLens = nil
        try? await Task.sleep(for: .milliseconds(700))
        let copy = lens == "customise-copy" || lens == "customise-notifs-off"
        startEditing(group: group, build: build, copy: copy)
    }
    #endif

    // MARK: Configure

    /// Configure, the page in both debug and release builds.
    private func configure(group: AppGroup, build: CatalogueBuild, palette: IconPalette?) -> some View {
        let suggestion = suggestion(build)
        let selected = suggestion == selectedCertificateID ? suggestion : nil
        let current = checkedKey == checkInputs(build)
        // Library changes are synchronous and do not require another network check.
        let latest = current ? model.withLibraryChecks(checks, bundleID: selected?.id ?? build.bundleID, certificate: signing(build)) : []
        let attention = latest.filter { $0.level == .warning || $0.level == .blocker }
        let ctx = AppPageContext(
            group: group, build: build, builds: group.allDistinctBuilds(), iconURL: group.iconURL ?? build.iconURL,
            iconPNG: iconPNG, palette: palette, about: description(group: group, build: build),
            facts: facts(build, group: group), attention: attention, checked: current,
            blocked: !current || latest.worst == .blocker, imported: imported != nil,
            select: { picked in withAnimation(Theme.smooth) { selectedID = picked.id } })
        return ConfigurePage(ctx: ctx, suggestion: suggestion, selectedCertificateID: $selectedCertificateID)
    }

    /// The certificate Get would sign this build with: the choice being made in Customise, else the remembered one.
    private func signing(_ build: CatalogueBuild) -> Certificate? {
        model.certificate(for: draft?.options ?? model.customisation(for: build.bundleID))
    }

    private func suggestion(_ build: CatalogueBuild) -> CertificateIDChoice? {
        model.certificateChoice(for: build, options: draft?.options)
    }

    private func checkInputs(_ build: CatalogueBuild) -> CheckInputs {
        let suggestion = suggestion(build)
        return CheckInputs(build: build, localInspection: imported?.inspection, certificate: signing(build),
                           targetID: suggestion == selectedCertificateID ? suggestion?.id : nil)
    }

    /// What the editor says above its Get. A warning about the copy already installed isn't about a duplicate.
    private func editorAttention(_ draft: CustomiseDraft, build: CatalogueBuild) -> [PreflightCheck] {
        guard let checkedKey, checkedKey.build == build, checkedKey.certificate == signing(build) else { return [] }
        if draft.isCopy { return checks.filter { $0.level == .blocker } }
        return model.withLibraryChecks(checks, bundleID: checkInputs(build).targetID ?? build.bundleID, certificate: signing(build))
    }

    private func runChecks(_ key: CheckInputs) async {
        let build = key.build
        // Feed facts (encryption, extensions, tweaks) let the checks run before anything downloads. An
        // imported app has the real inspection already.
        var inspection = key.localInspection ?? build.inspection
        if let target = key.targetID { inspection?.bundleID = target }
        var result = await model.engine.preflight(inspection, sizeBytes: build.size,
                                                  minimumOS: build.minOS, bundleID: key.targetID ?? build.bundleID,
                                                  certificateID: key.certificate?.id)
        // Without a certificate the engine stops before the app's own checks, but an encrypted file is worth
        // saying now: adding a certificate won't make it installable.
        if let inspection = key.localInspection, inspection.blockedByEncryption,
           !result.contains(where: { $0.id == "app.encrypted" }) {
            result.insert(PreflightCheck(id: "app.encrypted", label: "Encrypted", value: "App Store copy",
                                         level: .blocker, detail: "Only decrypted IPAs can be signed."), at: 0)
        }
        // A previous edition or certificate can finish checking after the new one.
        guard !Task.isCancelled else { return }
        withAnimation(Theme.smooth) {
            checks = result
            checkedKey = key
        }
    }

    static func tint(_ palette: IconPalette?) -> Color {
        guard let palette, palette.dominant.saturation > 0.15 else { return Color(white: 0.32) }
        return palette.dominant.field(maxBrightness: 0.8).color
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
        let buildOverview = build.overview.flatMap { $0.isEmpty ? nil : $0 }
        let about = model.catalogue.about(for: group)
        let customOverview = buildOverview ?? (about?.isCustom == true ? about?.text : nil)
        return AppDescription(overview: customOverview, about: about?.text, aboutSource: about?.sourceLabel,
                              note: model.catalogue.buildNote(build))
    }

    /// An imported file has no build line, whatever a source carrying the same bundle ID calls its builds.
    private func variant(of build: CatalogueBuild) -> String? {
        imported == nil ? model.catalogue.variant(of: build) : nil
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
