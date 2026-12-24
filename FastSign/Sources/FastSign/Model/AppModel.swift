import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct Preferences: Codable, Sendable {
    var hasInstalledOnce = false             // explain "fastsign.dev" in Apple's prompt the first time
    var skippedCertificate = false
    var appearance: Appearance = .dark
    var options: [String: SignOptions] = [:] // remembered per bundle ID it installs as
    var installStyle: InstallStyle = .fullColour   // Library > Appearance > Install screen
    var heroStyle: HeroStyle = .stack               // the app page hero's icon treatment
    var accent: Accent = .lime                      // the colour Theme.lime stands for: Get, progress, ticks
    var startPage: DiscoverSide = .fastSign         // the half Discover opens on, and the word named first

    enum InstallStyle: String, Codable, CaseIterable, Sendable {
        case fullColour, ring
        var title: String {
            switch self { case .fullColour: "Full colour"; case .ring: "Ring" }
        }
    }

    enum HeroStyle: String, Codable, CaseIterable, Sendable {
        case stack, flat, glow, reflection, compact
        var title: String {
            switch self {
            case .stack: "3D stack"
            case .flat: "Flat"
            case .glow: "Glow"
            case .reflection: "Reflection"
            case .compact: "Compact"
            }
        }
    }

    enum Accent: String, Codable, CaseIterable, Sendable {
        case lime, mint, sky, lilac, pink, peach
        var title: String {
            switch self {
            case .lime: "Lime"
            case .mint: "Mint"
            case .sky: "Sky"
            case .lilac: "Lilac"
            case .pink: "Pink"
            case .peach: "Peach"
            }
        }
    }

    init() {}

    /// Every key is optional, so a field added later never resets the rest of someone's preferences.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasInstalledOnce = try container.decodeIfPresent(Bool.self, forKey: .hasInstalledOnce) ?? false
        skippedCertificate = try container.decodeIfPresent(Bool.self, forKey: .skippedCertificate) ?? false
        appearance = (try? container.decodeIfPresent(Appearance.self, forKey: .appearance)) ?? .dark
        options = (try? container.decodeIfPresent([String: SignOptions].self, forKey: .options)) ?? [:]
        installStyle = (try? container.decodeIfPresent(InstallStyle.self, forKey: .installStyle)) ?? .fullColour
        heroStyle = (try? container.decodeIfPresent(HeroStyle.self, forKey: .heroStyle)) ?? .stack
        accent = (try? container.decodeIfPresent(Accent.self, forKey: .accent)) ?? .lime
        startPage = (try? container.decodeIfPresent(DiscoverSide.self, forKey: .startPage)) ?? .fastSign
    }

    enum Appearance: String, Codable, CaseIterable, Sendable {
        case dark, light, system
        var title: String {
            switch self { case .dark: "Dark"; case .light: "Light"; case .system: "Match iPhone" }
        }
        var scheme: ColorScheme? {
            switch self { case .dark: .dark; case .light: .light; case .system: nil }
        }
    }
}

/// Something that arrived from outside (Files, share sheet, a link).
enum Inbound: Identifiable {
    case certificate(files: [URL])
    var id: String {
        switch self {
        case .certificate(let files): "cert:" + files.map { $0.path() }.joined(separator: ",")
        }
    }
}

enum AppTab: Hashable {
    case browse, library, search
    /// A category in the iPad sidebar (regular width only). The phone never selects one.
    case category(String)
}

/// Library's own sheets (certificates switch in place, in the Library's fan).
enum LibrarySheet: String, Identifiable {
    case settings
    case saveSetup
    var id: String { rawValue }
}

/// The app's single source of truth. Wraps the engine (obtained only via EngineFactory.make()).
@MainActor
@Observable
final class AppModel {
    let engine: any SigningEngine
    let catalogue = CatalogueStore()
    /// Keeps `catalogue` current while FastSign is on screen (RootView starts and stops it).
    @ObservationIgnored private(set) lazy var keeper = CatalogueKeeper(catalogue: catalogue) { [weak self] in self?.isBusy == true }

    /// The tab Search returns to: the most recent non-search tab, Discover until another is chosen.
    private(set) var lastNonSearchTab: AppTab = .browse
    var tab: AppTab = .browse {
        didSet {
            if tab != .search { lastNonSearchTab = tab }
        }
    }
    /// The search field's text. On iOS 26 the field lives in the tab bar (RootView), so it's held here, not in the page.
    var searchQuery = ""
    let recentSearches = RecentSearches()
    /// Discover's navigation, kept here so the iPad can hand a sidebar category's page to Discover when the window
    /// narrows to compact (RootView).
    var browsePath = NavigationPath()
    /// Library's navigation, kept here so Spotlight and imports can push onto it.
    var libraryPath = NavigationPath()
    /// A source link waiting for Add Source's confirmation.
    var sourceLink: SourceLinkRequest?
    /// Each iPad sidebar category's own stack of app pages, by slug.
    var categoryPaths: [String: [AppRoute]] = [:]
    private(set) var certificates: [Certificate] = []
    private(set) var activeCertificate: Certificate?
    private(set) var library: [InstalledApp] = [] { didSet { indexLibrary(); spotlightLibrary() } }
    /// record(for:) without a scan per row: lower-cased original bundle ID to the first primary (not second copy)
    /// record, in library order.
    private(set) var recordByBundleID: [String: InstalledApp] = [:]
    private(set) var prefs: Preferences

    /// The Get in flight (one at a time: the engine has a single cancel()).
    private(set) var session: InstallSession?
    var showInstallSheet = false
    /// App pages on screen. Their own button shows the install, so the bar for a hidden install stays away.
    var openAppPages: Set<UUID> = []
    var showsInstallBar: Bool { session != nil && !showInstallSheet && openAppPages.isEmpty }
    var inbound: Inbound?
    var showCertificateSheet = false
    var librarySheet: LibrarySheet?
    var showOnboarding = false
    /// The early access note, once, for a copy that never shows the welcome screen (EarlyAccess.swift).
    var showEarlyAccess = false
    var certificateIDError: String?
    var importError: String?
    /// IPAs opened from files, by AppRoute.local.
    var imports: [String: ImportState] = [:]
    /// Set when an import opens while Search is showing; SearchView pushes it (its path is its own).
    var pendingSearchRoute: AppRoute?
    var installedBundles: Set<String> = []
    /// Reinstall all in progress or just finished (ReinstallAll.swift).
    var reinstallRun: ReinstallRun?
    /// FastSign came back signed by another certificate since the last launch, and not every app has moved yet.
    var selfResigned = false
    /// Certificates whose "move your apps over" offer was turned down with Not now.
    var reinstallDismissed = Set(UserDefaults.standard.stringArray(forKey: AppModel.reinstallDismissedKey) ?? [])

    /// Bumped to drive .sensoryFeedback.
    private(set) var getTaps = 0
    private(set) var successes = 0
    private(set) var warnings = 0

    @ObservationIgnored private var installTask: Task<Void, Never>?

    /// Leave Search for the tab it was opened from. The query stays, so reopening Search keeps its results.
    func leaveSearch() {
        tab = lastNonSearchTab
    }

    /// Compact iPad windows drop sidebar-only category tabs, so Search must fall back to Discover instead.
    func clearSidebarCategoryReturn() {
        if case .category = lastNonSearchTab { lastNonSearchTab = .browse }
    }

    /// A Get was still running when FastSign last closed (iOS ended it in the background, or a crash).
    /// Said once at the next launch so it never just vanishes.
    var interruptedNotice: String?
    @ObservationIgnored private static let inFlightKey = "install.inFlight"

    /// The one-time offer of Faster signing, while it's up (FasterSigningOffer).
    var fasterSigningOffer: (title: String, message: String)?
    /// What "FastSign updated" would have said, kept for the offer to say along with its own.
    @ObservationIgnored var updatedLine: String?

    /// What the Settings row offers, and what the last self-update came to (said once at launch).
    let selfUpdate = SelfUpdateModel()


    init(engine: any SigningEngine = EngineFactory.make()) {
        self.engine = engine
        prefs = Disk.load(Preferences.self, "preferences.json") ?? Preferences()
        #if DEBUG
        // Screenshot switches, for this launch only (never saved): -FSAccent pink, -FSStartPage sources, -FSAppearance dark.
        if let raw = UserDefaults.standard.string(forKey: "FSAppearance"), let look = Preferences.Appearance(rawValue: raw) {
            prefs.appearance = look
        }
        if let raw = UserDefaults.standard.string(forKey: "FSAccent"), let accent = Preferences.Accent(rawValue: raw) {
            prefs.accent = accent
        }
        if let raw = UserDefaults.standard.string(forKey: "FSStartPage"), let page = DiscoverSide(rawValue: raw) {
            prefs.startPage = page
        }
        #endif
        AccentState.shared.accent = prefs.accent
        // Discover opens on the start page each launch; switching sides still holds until the app is closed.
        UserDefaults.standard.set(prefs.startPage.rawValue, forKey: DiscoverSide.storageKey)
        library = Disk.loadList(InstalledApp.self, "library.json") ?? []
        indexLibrary()
        engine.keepImports(keptImportFolders)
        LibrarySpotlight.index(library)
        refreshEngine()
        noteSelfSigner()
        BackgroundRefresh.run = { [weak self] in
            guard let self, !self.isBusy else { return true }
            let reached = await self.catalogue.revalidate()
            await self.catalogue.settled()
            return reached
        }
        // Certificates pre-loaded into this copy by a seller: the welcome screen waits for them (it asks for
        // exactly what they provide) and shows only if none of them could be added. Their repos follow, and a
        // repo that couldn't be reached (offline on first launch) is tried again on later launches.
        let bundled = BundledCertificates.pending()
        let welcome = certificates.isEmpty && !prefs.skippedCertificate
        showOnboarding = welcome && !bundled.contains(where: \.hasCertificate)
        if !bundled.isEmpty || UserDefaults.standard.data(forKey: Self.pendingReposKey) != nil {
            Task { await importBundled(bundled, welcome: welcome) }
        }
        let defaults = UserDefaults.standard
        Self.dropPersistedLaunchKeys(defaults)
        #if DEBUG
        // `-FSForgetFasterSigning YES`: as if the setting had never been touched, for testing its offer.
        if defaults.bool(forKey: "FSForgetFasterSigning") { defaults.removeObject(forKey: FlashSigner.defaultsKey) }
        let lens = defaults.string(forKey: "FSLens") != nil
        #else
        let lens = false
        #endif
        AttemptLog.store.closeInterrupted()
        // iOS can finish an update after FastSign has gone: Library already has it right, so say nothing.
        let newest = AttemptLog.store.all().first?.id
        let landed = noteLateLandings().contains { attempt in
            attempt.id == newest && library.contains { $0.checkScheme == attempt.checkScheme }
        }
        // A self-update ends with FastSign closing; this launch says how it went (instead of the notice below).
        let selfUpdated = selfUpdate.readPendingAtLaunch()
        if let title = defaults.string(forKey: Self.inFlightKey) {
            defaults.removeObject(forKey: Self.inFlightKey)
            if !lens, !selfUpdated, !landed {
                interruptedNotice = "FastSign closed before \(title.isEmpty ? "the app" : title) finished installing. Tap Get to start again."
            }
        }
        // The welcome cover is this launch's one presentation. Presented alongside a launch alert, the cover never
        // shows yet stays "up", and every sheet after it (Add Certificate) does nothing until FastSign is reopened.
        // These notices are about certificates and apps a welcome screen has none of.
        if welcome {
            selfUpdate.notice = nil
            interruptedNotice = nil
        } else if !hasSeenEarlyAccess, selfUpdate.notice?.succeeded == true {
            // The early access note follows; two things to dismiss in a row is one too many.
            selfUpdate.notice = nil
        }
        if welcome {
            FasterSigningOffer().settle()
        } else if FasterSigningOffer().due, selfUpdate.updated, let notice = selfUpdate.notice {
            // One alert says both, once FastSign is on screen (offerFasterSigning).
            updatedLine = notice.message
            selfUpdate.notice = nil
        }
        // A "ready to install" notification tapped: bring the install screen back for Apple's prompt.
        Notify.opened = { [weak self] in
            guard let self, self.session != nil else { return }
            self.showInstallSheet = true
        }
    }

    private func importBundled(_ groups: [BundledCertificates.Group], welcome: Bool) async {
        for group in groups where group.hasCertificate {
            let result = await engine.importCertificate(CertificateImportRequest(files: group.files, passwords: group.passwords))
            BundledCertificates.markSeen(group)
            switch result {
            case .ready(let cert, let report):
                FSLog.engine.notice("pre-loaded \(group.name, privacy: .public): \(report.outcome.rawValue, privacy: .public), \(report.alsoAdded.count) more, \(cert.kind.rawValue, privacy: .public)")
            case .choose:
                FSLog.engine.notice("pre-loaded \(group.name, privacy: .public): several certificates, none chosen")
            case .problem(let problem):
                FSLog.engine.error("pre-loaded \(group.name, privacy: .public): \(problem.kind.rawValue, privacy: .public)")
            }
        }
        for group in groups {
            if let setup = group.setup {
                let parsed = PreloadedSetup.parse(setup)
                let result = applyPreloadedSetup(parsed.patch)
                let ignored = parsed.ignored + result.ignored
                if let reason = parsed.reason {
                    FSLog.engine.notice("pre-loaded setup \(group.name, privacy: .public) skipped: \(reason, privacy: .public)")
                } else {
                    FSLog.engine.notice("pre-loaded setup \(group.name, privacy: .public): applied [\(result.applied.joined(separator: ", "), privacy: .public)] ignored [\(ignored.joined(separator: ", "), privacy: .public)]")
                }
            }
            BundledCertificates.markSeen(group)
        }
        if groups.contains(where: \.hasCertificate) {
            refreshEngine()
            if welcome && certificates.isEmpty && !prefs.skippedCertificate { showOnboarding = true }
        }
        await addBundledRepos(groups.flatMap(\.repos))
    }

    private func applyPreloadedSetup(_ patch: PreloadedSetup.Patch) -> (applied: [String], ignored: [String]) {
        var appearance: Preferences.Appearance?
        var installStyle: Preferences.InstallStyle?
        var heroStyle: Preferences.HeroStyle?
        var accent: Preferences.Accent?
        var startPage: DiscoverSide?
        var applied: [String] = []
        var ignored: [String] = []
        if let raw = patch.appearance {
            if let value = Preferences.Appearance(rawValue: raw) {
                appearance = value
                applied.append("appearance=\(raw)")
            } else { ignored.append("appearance") }
        }
        if let raw = patch.installStyle {
            if let value = Preferences.InstallStyle(rawValue: raw) {
                installStyle = value
                applied.append("installScreen=\(raw)")
            } else { ignored.append("installScreen") }
        }
        if let raw = patch.heroStyle {
            if let value = Preferences.HeroStyle(rawValue: raw) {
                heroStyle = value
                applied.append("iconStyle=\(raw)")
            } else { ignored.append("iconStyle") }
        }
        if let raw = patch.accent {
            if let value = Preferences.Accent(rawValue: raw) {
                accent = value
                applied.append("accent=\(raw)")
            } else { ignored.append("accent") }
        }
        if let raw = patch.startPage {
            if let value = DiscoverSide(rawValue: raw) {
                startPage = value
                applied.append("startPage=\(raw)")
            } else { ignored.append("startPage") }
        }
        if appearance != nil || installStyle != nil || heroStyle != nil || accent != nil || startPage != nil {
            if let startPage { UserDefaults.standard.set(startPage.rawValue, forKey: DiscoverSide.storageKey) }
            updatePrefs { prefs in
                if let startPage { prefs.startPage = startPage }
                if let accent { prefs.accent = accent }
                if let appearance { prefs.appearance = appearance }
                if let installStyle { prefs.installStyle = installStyle }
                if let heroStyle { prefs.heroStyle = heroStyle }
            }
        }
        return (applied, ignored)
    }

    /// Pre-loaded repos still to add, saved so one that couldn't be reached is tried on the next launches.
    private struct PendingRepo: Codable { var link: String; var triesLeft: Int }
    private static let pendingReposKey = "sources.bundledPending"

    private func addBundledRepos(_ new: [URL]) async {
        let defaults = UserDefaults.standard
        var pending = defaults.data(forKey: Self.pendingReposKey)
            .flatMap { try? JSONDecoder().decode([PendingRepo].self, from: $0) } ?? []
        for url in new where !pending.contains(where: { $0.link == url.absoluteString }) {
            pending.append(PendingRepo(link: url.absoluteString, triesLeft: 5))
        }
        var still: [PendingRepo] = []
        for var repo in pending {
            switch await catalogue.checkSource(repo.link) {
            case .success(let candidate):
                catalogue.addSources([candidate])
                FSLog.engine.notice("pre-loaded repo added: \(candidate.parsed.appCount) apps")
            case .failure(let problem):
                let retry: Bool
                switch problem {
                case .offline, .unreachable, .timedOut: retry = true
                case .status(let code): retry = code >= 500
                default: retry = false   // already added, not a repo, no apps: nothing to try again
                }
                repo.triesLeft -= 1
                if retry && repo.triesLeft > 0 { still.append(repo) }
                FSLog.engine.notice("pre-loaded repo not added: \(String(describing: problem), privacy: .public)")
            }
        }
        if still.isEmpty { defaults.removeObject(forKey: Self.pendingReposKey) }
        else if let data = try? JSONEncoder().encode(still) { defaults.set(data, forKey: Self.pendingReposKey) }
    }

    /// The DEBUG launch keys (`-FSOpenURL`, `-FSLens`...) belong to one launch's arguments. If one lands in the
    /// app's saved defaults (a tool writing the plist, an old build), every later launch would replay it, e.g.
    /// opening an app page with no taps. Saved copies are removed; launch arguments still work.
    private static func dropPersistedLaunchKeys(_ defaults: UserDefaults) {
        guard let id = Bundle.main.bundleIdentifier, var saved = defaults.persistentDomain(forName: id) else { return }
        let stale = ["FSOpenURL", "FSLens", "FSLensApp", "FSLensNotify", "FSSteps", "FSInstallStyle", "FSSelfUpdate",
                     "FSSelfUpdateBeta", "FSSelfUpdateAuto", "FSSelfUpdateAllowSame", "FSSelfUpdateSHA256", "FSSelfUpdateHandOff",
                     "FSSelfUpdateSettle", "FSSelfUpdateExitDelay", "FSSelfUpdateByBrowser", "FSDescFixture",
                     "FSForgetFasterSigning", "FSSigning", "FSWave", "FSFrames", "FSNotFirst", "FSSize", "FSPrompt", "FSNoPicture", "FSStalls"].filter { saved[$0] != nil }
        guard !stale.isEmpty else { return }
        for key in stale { saved[key] = nil }
        defaults.setPersistentDomain(saved, forName: id)
        FSLog.engine.notice("removed saved launch keys: \(stale.joined(separator: ","), privacy: .public)")
    }

    // MARK: Engine mirrors

    func refreshEngine() {
        #if DEBUG
        if lensFixture { return }
        #endif
        certificates = engine.certificates
        activeCertificate = engine.activeCertificate
        adoptLegacyScheme()
        installedBundles = Set(library.filter(probeInstalled).map(\.installedBundleID))
    }

    /// Installs that landed after FastSign stopped watching. Library follows the copy that is on the phone now, and an
    /// install screen still saying it failed says it's done.
    @discardableResult
    func noteLateLandings() -> [InstallAttempt] {
        guard !isBusy else { return [] }
        let landed = engine.lateLandings()
        for attempt in landed.reversed() {
            if let updated = LateRecords.landed(attempt, waiting: waitingRecords(), library: library) {
                library = updated
                Disk.save(library, "library.json")
                installedBundles.insert(attempt.bundleID)
            }
            forgetLanding(attempt.bundleID)
            if let run = reinstallRun {
                for i in run.items.indices where run.items[i].state == .failed
                    && run.items[i].app.installedBundleID.caseInsensitiveCompare(attempt.bundleID) == .orderedSame {
                    run.items[i].state = .done
                }
            }
            if let session, session.failure != nil, engine.lastAttempt?.id == attempt.id {
                session.receive(.done(seconds: Date().timeIntervalSince(session.startedAt), notes: engine.lastReceipt?.notes ?? []))
                successes += 1
                updatePrefs { $0.hasInstalledOnce = true }
            }
        }
        return landed
    }

    private func waitingRecords() -> [InstalledApp] {
        LateRecords.current(Disk.loadList(InstalledApp.self, LateRecords.file) ?? [])
    }

    private func forgetLanding(_ bundleID: String) {
        let waiting = waitingRecords()
        guard !waiting.isEmpty else { return }
        Disk.save(LateRecords.removing(bundleID, from: waiting), LateRecords.file)
    }

    @ObservationIgnored private var landingWatch: Task<Void, Never>?

    /// iOS may still finish an install FastSign has given up on. Asks for half an hour, while FastSign is open; after
    /// that, coming back to FastSign asks.
    private func watchForLateLanding() {
        landingWatch?.cancel()
        landingWatch = Task { [weak self] in
            for _ in 0..<360 {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                if !self.noteLateLandings().isEmpty { return }
            }
        }
    }

    /// Whether this copy is on the phone right now. Its check scheme answering is public API and proof; records
    /// from before the scheme was saved ask the engine (LSApplicationWorkspace: private, and not always right).
    private func probeInstalled(_ app: InstalledApp) -> Bool {
        if let scheme = app.checkScheme { return CheckScheme.answers(scheme) }
        return engine.isInstalled(bundleID: app.installedBundleID)
    }

    /// Records from before schemes were saved that the engine can't see, and exactly one check scheme that answers
    /// with no record holding it (only FastSign adds fsck schemes, one per installed copy). The scheme goes to the
    /// newest such record: an older one is the likelier to have been deleted. A wrong guess undoes itself once that
    /// scheme stops answering.
    private func adoptLegacyScheme() {
        let unseen = library.indices.filter {
            library[$0].checkScheme == nil && !engine.isInstalled(bundleID: library[$0].installedBundleID)
        }
        guard let newest = unseen.max(by: { library[$0].installedAt < library[$1].installedAt }) else { return }
        let held = Set(library.compactMap(\.checkScheme))
        let free = SelfUpdate.checkSchemes.filter { !held.contains($0) && CheckScheme.answers($0) }
        guard free.count == 1 else { return }
        library[newest].checkScheme = free[0]
        saveLibrary()
    }

    /// The Imports/<folder> each record's kept IPA lives in (ImportedIPA.relativePath).
    private var keptImportFolders: Set<String> {
        Set((library + waitingRecords()).compactMap { $0.importedIPA?.split(separator: "/").first.map(String.init) })
    }

    private func saveLibrary() {
        engine.keepImports(keptImportFolders)
        #if DEBUG
        if lensFixture { return }
        #endif
        Disk.save(library, "library.json")
    }

    /// The import. A `.ready` certificate is saved by the engine, but Library keeps showing the old
    /// pass until the sheet's Done lands the new one on top (`land`), so the print happens in front of the old card.
    func importCertificate(_ request: CertificateImportRequest) async -> CertificateImportResult {
        await engine.importCertificate(request)
    }

    /// A certificate that just printed on the Add Certificate sheet. Library flies its pass up from `from`
    /// (the sheet's pass, in global coordinates) onto the stack.
    struct Landing: Equatable {
        var id: String
        var from: CGRect?
        var stamp = UUID()
    }
    private(set) var landing: Landing?
    /// The Add Certificate sheet is up: files shared into FastSign join it instead of opening another sheet.
    var certificateImportOpen = false
    var incomingCertificateFiles: [URL] = []
    /// Certificate links opened from outside (Safari, Messages), for the sheet to run like a pasted one.
    var incomingCertificateLinks: [URL] = []

    /// fastsign://import-certificate?p12=...: Add Certificate opens (or the open one takes it) and checks the link,
    /// with the same checking, ready and problem steps as Paste It. The link carries the files; nothing is fetched.
    /// On first launch the welcome screen takes it instead (WelcomeView opens its own Add Certificate).
    func openCertificateLink(_ url: URL) {
        if !certificateImportOpen { incomingCertificateLinks = [] }
        incomingCertificateLinks.append(url)
        if !certificateImportOpen && !showOnboarding { inbound = .certificate(files: []) }
    }

    /// Certificate files from outside: the open Add Certificate takes them, else it opens with them. On first launch
    /// the welcome screen does that itself, because a sheet can't open over it.
    func openCertificateFiles(_ urls: [URL]) {
        if certificateImportOpen || showOnboarding {
            incomingCertificateFiles.append(contentsOf: urls)
        } else {
            inbound = .certificate(files: urls)
        }
    }

    /// Done on Add Certificate: the new pass becomes active and sits on top of the stack.
    func land(_ cert: Certificate, from frame: CGRect?) {
        engine.setActive(cert)
        refreshEngine()
        landing = Landing(id: cert.id, from: frame)
    }

    func setActive(_ certificate: Certificate) {
        #if DEBUG
        if lensFixture { activeCertificate = certificate; return }
        #endif
        engine.setActive(certificate)
        refreshEngine()
    }

    func remove(_ certificate: Certificate) {
        #if DEBUG
        if lensFixture {
            certificates.removeAll { $0.id == certificate.id }
            if activeCertificate?.id == certificate.id { activeCertificate = certificates.first }
            return
        }
        #endif
        engine.remove(certificate)
        refreshEngine()
    }

    /// Asks Apple about one certificate (the active one by default).
    func checkRevocation(_ certificate: Certificate? = nil) async {
        guard let certificate = certificate ?? activeCertificate else { return }
        #if DEBUG
        if lensFixture { return }   // a lens's certificates are fake; Apple never hears about them
        #endif
        _ = await engine.checkRevocation(certificate)
        refreshEngine()
    }

    // MARK: Preferences

    func updatePrefs(_ change: (inout Preferences) -> Void) {
        change(&prefs)
        if AccentState.shared.accent != prefs.accent { AccentState.shared.accent = prefs.accent }
        #if DEBUG
        if lensFixture { return }
        #endif
        Disk.save(prefs, "preferences.json")
    }

    func skipCertificate() {
        updatePrefs { $0.skippedCertificate = true }
        showOnboarding = false
    }

    func rememberedOptions(for bundleID: String) -> SignOptions {
        var options = prefs.options[bundleID.lowercased()] ?? SignOptions()
        options.expectedSHA256 = nil      // belongs to one build, never remembered
        // A certificate-ID install's overrides belong to that install only: never carry a stale entry's
        // certificate app, forced bundle ID or forced notifications into an ordinary Get.
        if options.certificateApp != nil {
            options.certificateApp = nil
            options.bundleID = nil
            options.secondCopy = false
            options.notifications = true
        }
        return options
    }

    // MARK: Library

    private func indexLibrary() {
        recordByBundleID = InstalledApp.index(library)
        catalogue.installedApps = { [weak self] in self?.library ?? [] }
        catalogue.lookInside()
    }

    /// Spotlight follows the saved library only: a lens's fake apps never reach it.
    private func spotlightLibrary() {
        #if DEBUG
        if lensFixture { return }
        #endif
        LibrarySpotlight.index(library)
    }

    func record(for bundleID: String) -> InstalledApp? {
        recordByBundleID[bundleID.lowercased()]
    }

    /// Installed per the last probe (launch, foreground, Library, each finished install): cheap enough for every row.
    func isInstalled(_ bundleID: String) -> Bool {
        guard let app = record(for: bundleID) else { return false }
        return installedBundles.contains(app.installedBundleID)
    }

    func isInstalled(record app: InstalledApp) -> Bool { installedBundles.contains(app.installedBundleID) }

    /// A newer build of an installed app from any source (by bundle ID), on the same build line
    /// (AppGroup.update(from:variant:tweak:)). Every Get resolves with the same rule (AppGroup.freshest(like:)).
    func update(for app: InstalledApp) -> CatalogueBuild? {
        catalogue.group(for: app)?.update(from: app.version, variant: app.variant, tweak: app.tweak)
    }

    /// "Keeps your data" only when it truly does: same team and App ID as the copy on the phone.
    func updateKeepsData(_ app: InstalledApp, ledger: [String: InstallLedger.Entry]? = nil) -> Bool {
        guard let team = app.teamID, let signer = certificate(for: app), team == signer.teamID else { return false }
        return !InstallLedger.changesAppID(app.installedBundleID, to: signer, known: ledger)
    }

    /// What Library knows when the engine can't see the installed copy (iOS 27's proxy, apps installed before
    /// the engine's ledger): FastSign put another team's copy of this app on the iPhone. Said before Install,
    /// because iOS won't replace it and only deleting it (and its data) clears the way.
    func withLibraryChecks(_ checks: [PreflightCheck], bundleID: String, certificate: Certificate?) -> [PreflightCheck] {
        #if DEBUG
        if let lens = installWarnLens { return lens }
        #endif
        guard !checks.contains(where: { $0.id == "app.installed" }),
              let app = record(for: bundleID), let team = app.teamID, !team.isEmpty,
              let signing = certificate?.teamID, team != signing else { return checks }
        var out = checks
        out.append(PreflightCheck(id: "app.installed", label: "Installed", value: app.version, level: .warning,
                                  detail: "FastSign installed this app with another developer's certificate, and iOS won't replace that copy. If it's still here, delete the old copy first; that clears its data."))
        return out
    }

    func removeRecord(_ app: InstalledApp) {
        library.removeAll { $0.id == app.id }
        #if DEBUG
        if lensFixture { return }
        #endif
        Disk.save(library, "library.json")
    }

    func open(_ app: InstalledApp) {
        #if DEBUG
        if lensFixture { return }
        #endif
        _ = engine.open(bundleID: app.installedBundleID)
    }

    func open(_ bundleID: String) {
        #if DEBUG
        if lensFixture { return }
        #endif
        let installed = record(for: bundleID)?.installedBundleID ?? bundleID
        _ = engine.open(bundleID: installed)
    }

    // MARK: Get

    func session(for bundleID: String) -> InstallSession? {
        guard let session, session.request.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame else { return nil }
        return session
    }

    var isBusy: Bool { session?.isRunning == true }

    func request(for build: CatalogueBuild, options: SignOptions? = nil) -> InstallRequest {
        if build.downloadURL.isFileURL { return importedRequest(build, options: options) }
        let build = catalogue.enriched(build)
        var options = options ?? rememberedOptions(for: build.bundleID)
        // The feed's IPA hash, when known: the engine checks the download against it before signing.
        options.expectedSHA256 = build.facts?.sha256.flatMap(Self.sha256Hex)
        let name = catalogue.displayName(for: build.groupKey, fallback: NameCleaner.base(build.rawName))
        return InstallRequest(source: .remote(build.downloadURL),
                              title: options.displayName ?? name,
                              subtitle: catalogue.variant(of: build),
                              bundleID: build.bundleID, version: build.version, sizeBytes: build.size,
                              iconURL: catalogue.iconURL(for: build), iconPNG: nil, sourceName: build.sourceName,
                              downloadURL: build.downloadURL,
                              options: options, app: build.groupKey)
    }

    /// 64 hex characters, lower-cased; anything else is ignored rather than failing every install.
    private static func sha256Hex(_ text: String) -> String? {
        let hex = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return hex.count == 64 && hex.allSatisfy(\.isHexDigit) ? hex : nil
    }

    func get(_ build: CatalogueBuild) {
        start(request(for: build))
    }

    func start(_ request: InstallRequest) {
        #if DEBUG
        if lensFixture || catalogue.sourcesFixture { return }   // a lens never installs anything
        #endif
        if let session, session.isRunning {
            showInstallSheet = true      // one at a time: show the one in flight
            return
        }
        guard activeCertificate != nil else {
            showCertificateSheet = true
            return
        }
        var request = request
        let signer = certificate(for: request.options)
        if let app = request.options.certificateApp {
            guard let cert = signer, let id = request.options.bundleID,
                  id == CertificateIDPolicy.target(cert.applicationIdentifier, team: cert.teamID),
                  (catalogue.group(for: request.bundleID)?.id ?? request.bundleID).lowercased() == app.lowercased()
            else {
                certificateIDError = "The signing profile or app changed. Choose the certificate ID again."
                return
            }
            let status = certificateStatus(id: id, app: app, team: cert.teamID)
            guard !status.blocked else {
                certificateIDError = "This bundle ID is already in use. Turn off Use certificate ID to install alongside the other app."
                return
            }
            // Library has it on record even if it can't be seen: should it turn out to be there, it's the one to replace.
            request.options.replacingCertificateApp = status == .existing
                || certificateRecord(id).map { recordMatchesApp($0, app: app) } == true
        }
        getTaps += 1
        landingWatch?.cancel()
        let current = InstallSession(request: request, isFirstInstall: !prefs.hasInstalledOnce)
        current.signer = signer     // a switch mid-install mustn't change whose app it is
        session = current
        showInstallSheet = true
        engine.onSigning = { [weak current] in current?.hear($0) }
        current.hashed = engine.hashed
        let stream: AsyncStream<InstallStage>
        if request.isSelfUpdate, let updater = engine as? SelfUpdating {
            // Signed as the running FastSign; it closes at the end, so no in-flight notice and no record.
            stream = updater.installSelf(request.source, sha256: request.options.expectedSHA256,
                                         returningTo: request.returningTo)
        } else {
            if request.options.certificateApp != nil {
                // A certificate-ID install's bundle ID, certificate app and notification override are for that
                // install only: keep the user's customisation under the app's own ID, never under the certificate ID.
                var saved = rememberedOptions(for: request.bundleID)
                saved.certificateApp = nil
                saveCustomisation(saved, for: request.bundleID)
            } else {
                // Remembered under the bundle ID it installs as: a copy's choices never leak into the original's Get.
                saveCustomisation(request.options, for: request.options.bundleID ?? request.bundleID)
            }
            stream = engine.install(request.source, title: request.title, options: request.options, certificateID: signer?.id)
            UserDefaults.standard.set(request.options.displayName ?? request.title, forKey: Self.inFlightKey)
        }
        current.report = { [engine] in engine.lastAttempt.map(AttemptLog.report) }
        installTask = Task { [weak self] in
            defer { UserDefaults.standard.removeObject(forKey: AppModel.inFlightKey) }
            var handedOver = false
            for await stage in stream {
                guard let self else { return }
                // Library first: pages look again the moment the install stops running, and must find the app there.
                if case .done = stage { self.finished(current) }
                current.receive(stage)
                switch stage {
                case .installing, .waitingForIOS, .waitingForClose:
                    guard !handedOver, !request.isSelfUpdate else { break }
                    handedOver = true
                    Disk.save(LateRecords.adding(self.record(of: current), to: self.waitingRecords()), LateRecords.file)
                case .failed(let failure) where failure.isCancellation: self.closeCancelled(current)
                case .failed:
                    self.warnings += 1
                    if handedOver { self.watchForLateLanding() }
                default: break
                }
            }
            if let self, current.isRunning {
                // The stream ended without a final stage: say so plainly rather than spin forever.
                withAnimation(Theme.smooth) {
                    current.apply(.failed(InstallFailure(title: "Install stopped", reason: "FastSign lost track of the install.",
                                                   action: "Try Again", log: "stream ended early")))
                }
                self.warnings += 1
            }
        }
    }

    func retry() {
        guard let ended = session else { return }
        session = nil
        start(ended.request)
    }

    func cancel() {
        UserDefaults.standard.removeObject(forKey: Self.inFlightKey)
        engine.cancel()
        installTask?.cancel()
        if let session, session.isRunning {
            session.apply(.failed(InstallFailure(title: "Cancelled", reason: "Nothing was installed.", action: nil,
                                                 log: "cancelled by user", isCancellation: true)))
            closeCancelled(session)
        } else {
            showInstallSheet = false
        }
    }

    /// A cancel is on purpose, not an error: close the install screen and leave nothing in the bottom bar.
    /// With the screen up, `endedSessionClosed()` clears the session once the cover has gone (so it never empties
    /// mid-animation); with it hidden, it goes now.
    private func closeCancelled(_ cancelled: InstallSession) {
        guard session === cancelled else { return }
        if showInstallSheet { showInstallSheet = false } else { session = nil }
    }

    /// The install screen has gone. Once its result has been seen (done, failed or cancelled) the session goes
    /// with it, so the bottom bar only ever shows an install in the background, or one that ended while hidden
    /// and hasn't been looked at yet.
    func endedSessionClosed() {
        if let session, !session.isRunning { self.session = nil }
    }

    func dismissSession() {
        showInstallSheet = false
        endedSessionClosed()
    }

    #if DEBUG
    @ObservationIgnored var lensStarted = false
    /// Set by `-FSLens library-*`: certificates and library are fake and in memory only. Nothing reads the engine,
    /// installs, opens apps or writes to disk while it's on.
    @ObservationIgnored private(set) var lensFixture = false

    /// `-FSLens customise*`: the app page opens its editor once, in this state (Customise.swift).
    var customiseLens: String?

    /// `-FSLens cert-*`: the Add Certificate sheet's flow, handed over when the sheet appears.
    var importLens: CertImportFlow?

    /// A lens certificate landing: in memory only, the engine never sees it.
    func landLens(_ cert: Certificate, from frame: CGRect?) {
        certificates.removeAll { $0.id == cert.id }
        certificates.append(cert)
        activeCertificate = cert
        landing = Landing(id: cert.id, from: frame)
    }

    func applyLibraryFixture(certificates: [Certificate], active: Certificate?, library: [InstalledApp]) {
        lensFixture = true
        self.certificates = certificates
        activeCertificate = active
        self.library = library
    }
    /// The running background lens (`-FSLens bg-*`), shown as a panel over Discover.
    var backgroundLens: BackgroundLens?
    /// `-FSLens install-warn-team`: the pre-flight checks every app page shows instead of the engine's.
    @ObservationIgnored var installWarnLens: [PreflightCheck]?

    /// Lenses put their frozen install screen up here (`session` stays private(set)).
    func showLensSession(_ lensSession: InstallSession) {
        session = lensSession
        showInstallSheet = true
    }

    /// `-FSLens <name>`: routes to the lens that owns the name. Release builds have no lenses.
    func openLens(_ name: String) async {
        if name.hasPrefix("bg-") { return await openBackgroundLens(name) }
        if name.hasPrefix("library-") { return await openLibraryLens(name) }
        if name.hasPrefix("cert-") { return await openCertificateLens(name) }
        if name.hasPrefix("customise") { return await openCustomiseLens(name) }
        if name.hasPrefix("sources-") { return await openSourcesLens(name) }
        if name.hasPrefix("install-fail-") || name == "install-warn-team" || name == "install-queued" || name == "background-progress" {
            return await openInstallDiagnosisLens(name)
        }
        if name.hasPrefix("search-") { return await openSearchLens(name) }
        if name.hasPrefix("import-") { return await openImportLens(name) }
        if name.hasPrefix("install-") { return await openInstallLens(name) }
    }
    #endif

    private func finished(_ done: InstallSession) {
        successes += 1
        updatePrefs { $0.hasInstalledOnce = true }
        guard !done.request.isSelfUpdate else { return }
        let record = record(of: done)
        let installedID = record.installedBundleID
        library.removeAll { $0.installedBundleID.caseInsensitiveCompare(installedID) == .orderedSame }
        // The scheme was free when this install began, so no other copy answers it any more: another record holding
        // it is stale (its app was deleted and the scheme reused).
        if let scheme = record.checkScheme {
            for i in library.indices where library[i].checkScheme == scheme { library[i].checkScheme = nil }
        }
        library.insert(record, at: 0)
        Disk.save(library, "library.json")
        forgetLanding(installedID)
        installedBundles.insert(installedID)
    }

    /// Library's record of what this install puts on the phone.
    private func record(of done: InstallSession) -> InstalledApp {
        let request = done.request
        // The engine's receipt says what really landed; the request's IDs are what was asked for.
        let receipt = engine.lastReceipt
        let installedID = receipt?.bundleID ?? request.options.bundleID ?? request.bundleID
        let signer = done.signer ?? activeCertificate
        let whose = InstalledApp.identity(bundleID: request.bundleID, app: request.app, options: request.options,
                                          installedID: installedID, groupFor: { catalogue.group(for: $0) })
        var signed = request.options
        signed.replacingCertificateApp = false
        signed.expectedSHA256 = nil
        var record = InstalledApp(installedBundleID: installedID, originalBundleID: whose.original,
                                  canonicalBundleID: whose.canonical,
                                  name: request.options.displayName ?? request.title,
                                  variant: request.subtitle, version: request.version,
                                  sizeBytes: request.sizeBytes ?? done.downloadTotal,
                                  iconURL: request.options.iconID == nil ? request.iconURL : nil,
                                  iconPNG: Self.iconPreview(request.options.iconID) ?? request.iconPNG,
                                  sourceName: request.sourceName, downloadURL: request.downloadURL,
                                  teamID: signer?.teamID, secondCopy: whose.isCopy, installedAt: .now,
                                  certificateID: signer?.id, signerName: signer.map(Pass.holder),
                                  signerExpires: signer?.expires, options: signed)
        record.checkScheme = receipt?.checkScheme
        // The catalogue's word first: later builds are compared with what it says of them.
        let facts = catalogue.group(for: whose.canonical)?.builds
            .first { $0.downloadURL == request.downloadURL && $0.facts != nil }?.facts
        record.inside = facts?.inside ?? receipt?.inside
        record.insideIDs = facts?.tweakIds
        if case .local(let url) = request.source { record.importedIPA = ImportedIPA.relativePath(url) }
        return record
    }

    // MARK: Inbound files and links

    func handle(url: URL) {
        if showEarlyAccess {
            // A sheet can't open over another: the note goes first, then the link carries on.
            showEarlyAccess = false
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                handle(url: url)
            }
            return
        }
        if url.isFileURL {
            let ext = url.pathExtension.lowercased()
            if FileTypes.appExtensions.contains(ext) {
                Task { await importIPA(url) }
            } else if FileTypes.certificateExtensions.contains(ext) {
                openCertificateFiles([url])
            } else {
                importError = "FastSign opens .ipa apps and certificate files (.zip, .p12, .mobileprovision)."
            }
            return
        }
        guard let scheme = url.scheme?.lowercased() else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } },
                               uniquingKeysWith: { first, _ in first })
        let host = url.host()?.lowercased() ?? ""
        switch scheme {
        case "fastsign", "altstore", "sidestore", "feather":
            // fastsign://import-certificate?p12=&mobileprovision=&password= (Feather's form; feather:// by paste only),
            // fastsign://source?url=..., altstore://source?url=..., feather://source/<url>
            if host == "import-certificate", CertificateLink.schemes.contains(scheme) {
                openCertificateLink(url)
            } else if ["source", "add-source", "addsource", "addrepo"].contains(host) || host.hasPrefix("addrepo=") {
                // Add Source checks the link and asks before adding anything (SourceLink reads every form).
                sourceLink = SourceLinkRequest(text: url.absoluteString)
            } else if host == "app", let id = query["bundleID"] ?? query["id"] {
                pendingAppBundleID = id
                tab = .browse
            }
        default:
            break
        }
    }

    /// Set by links like fastsign://app?bundleID=...; Discover pushes the app page.
    var pendingAppBundleID: String?

    /// Open IPA, Files, Safari, AirDrop and drops: the app page goes up at once in the current tab, as its loading
    /// skeleton, and fills in once the file is copied and read.
    func importIPA(_ url: URL) async {
        let key = UUID().uuidString
        imports[key] = .reading
        push(AppRoute(groupKey: "", local: key))
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let (local, inspection) = try await engine.importIPA(url)
            imports[key] = .ready(ImportedApp(local: local, inspection: inspection))
        } catch {
            failImport(key, error)
        }
    }

    /// A Library record's kept IPA (AppRoute(record:in:)), read again when its page opens.
    func readImport(_ key: String) async {
        guard imports[key] == nil else { return }
        guard let file = ImportedIPA.file(key) else {
            return failImport(key, EngineError(message: "This app's file is no longer on this \(Device.name). Open the IPA again."))
        }
        imports[key] = .reading
        do {
            imports[key] = .ready(ImportedApp(local: file, inspection: try await engine.inspect(file)))
        } catch {
            failImport(key, error)
        }
    }

    /// The page pops itself on `.failed`; the alert follows once it has gone. The engine's message already says
    /// the cause and what to do, so it stands alone.
    private func failImport(_ key: String, _ error: Error) {
        warnings += 1
        imports[key] = .failed
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            imports[key] = nil
            importError = (error as NSError).localizedDescription
        }
    }
}

enum FileTypes {
    static var ipa: UTType { UTType("com.apple.itunes.ipa") ?? UTType(filenameExtension: "ipa") ?? .zip }
    /// Every type an .ipa can be here. Another signer can give .ipa files a type of its own, one that isn't Apple's, and
    /// then they all are that type on this iPhone.
    static var apps: [UTType] {
        appExtensions.sorted().reduce(into: [ipa]) { types, ext in
            for type in UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: nil) where !types.contains(type) { types.append(type) }
        }
    }
    /// Open IPA's picker. `.data` keeps every file pickable, whatever type it was given; reading it says if it's not an app.
    static var appPicker: [UTType] { apps + [.zip, .data] }
    static var mobileProvision: UTType { UTType(filenameExtension: "mobileprovision") ?? .data }
    /// Extensions opened from Files, the share sheet or a drop.
    static let appExtensions: Set<String> = ["ipa", "tipa"]
    static let certificateExtensions: Set<String> = ["zip", "p12", "pfx", "mobileprovision", "esigncert", "pem", "cer"]
}
