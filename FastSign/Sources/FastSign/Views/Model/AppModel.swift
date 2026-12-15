import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// An app FastSign installed. Our own record, keyed by the installed bundle ID.
struct InstalledApp: Codable, Hashable, Identifiable, Sendable {
    var id: String { installedBundleID }
    var installedBundleID: String
    var originalBundleID: String
    var name: String
    var variant: String?
    var version: String
    var sizeBytes: Int64?
    var iconURL: URL?
    var iconPNG: Data?
    var sourceName: String?
    var downloadURL: URL?
    var teamID: String?
    var secondCopy: Bool
    var installedAt: Date
    /// The signing certificate (leaf SHA-256), its holder and its end, saved at install (library apps r1, D).
    /// Optional, so records written before these fields decode unchanged; those fall back to the team
    /// (AppModel.signer(for:)). The holder and end are cached so an app still groups and dates correctly after
    /// its certificate is removed from FastSign.
    var certificateID: String? = nil
    var signerName: String? = nil
    var signerExpires: Date? = nil
    /// What it was signed with, so the page can tell when a Customise hasn't been applied yet. nil before.
    var options: SignOptions? = nil
    var iconID: String? { options?.iconID }
    /// The private URL scheme the engine added (fsck00 to fsck19, InstallReceipt). While it answers canOpenURL,
    /// this copy is on the phone. nil for records from before it was saved.
    var checkScheme: String? = nil
    /// An app installed from a file: the kept IPA under Library/Imports ("<folder>/<name>.ipa"), so Reinstall can
    /// sign it again. nil for catalogue apps and when the file wasn't kept.
    var importedIPA: String? = nil
}

struct Preferences: Codable, Sendable {
    var hasInstalledOnce = false             // F8: explain "fastsign.dev" in Apple's prompt the first time
    var skippedCertificate = false
    var appearance: Appearance = .dark
    var options: [String: SignOptions] = [:] // remembered per original bundle ID
    var installStyle: InstallStyle = .ring   // F13: Library > Appearance > Install screen

    enum InstallStyle: String, Codable, CaseIterable, Sendable {
        case ring, fullColour
        var title: String {
            switch self { case .ring: "Ring"; case .fullColour: "Full colour" }
        }
    }

    init() {}

    /// Every key is optional, so a field added later never resets the rest of someone's preferences.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hasInstalledOnce = try c.decodeIfPresent(Bool.self, forKey: .hasInstalledOnce) ?? false
        skippedCertificate = try c.decodeIfPresent(Bool.self, forKey: .skippedCertificate) ?? false
        appearance = (try? c.decodeIfPresent(Appearance.self, forKey: .appearance)) ?? .dark
        options = (try? c.decodeIfPresent([String: SignOptions].self, forKey: .options)) ?? [:]
        installStyle = (try? c.decodeIfPresent(InstallStyle.self, forKey: .installStyle)) ?? .ring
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
    case ipa(local: URL, inspection: AppInspection)
    case certificate(files: [URL])
    var id: String {
        switch self {
        case .ipa(let url, _): "ipa:" + url.path()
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
    var id: String { rawValue }
}

/// The app's single source of truth. Wraps the engine (obtained only via EngineFactory.make()).
@MainActor
@Observable
final class AppModel {
    let engine: any SigningEngine
    let catalogue = CatalogueStore()

    var tab: AppTab = .browse
    /// The search field's text. On iOS 26 the field lives in the tab bar (RootView), so it's held here, not in the page.
    var searchQuery = ""
    let recentSearches = RecentSearches()
    /// Browse's navigation, kept here so the iPad can hand a sidebar category's page to Browse when the window
    /// narrows to compact (RootView).
    var browsePath = NavigationPath()
    /// Library's navigation (Settings opens Sources on it).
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
    var inbound: Inbound?
    var showCertificateSheet = false
    var librarySheet: LibrarySheet?
    var showOnboarding = false
    var importError: String?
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

    /// B19: a Get was still running when FastSign last closed (iOS ended it in the background, or a crash).
    /// Said once at the next launch so it never just vanishes.
    var interruptedNotice: String?
    @ObservationIgnored private static let inFlightKey = "install.inFlight"

    /// E11: what the Settings row offers, and what the last self-update came to (said once at launch).
    let selfUpdate = SelfUpdateModel()

    /// C8: FastSign's own bundle ID doesn't match its profile's App ID. Shown once per signing, and in About.
    let selfCheckProblem: String? = SignerSelfCheck.problem(bundleID: Bundle.main.bundleIdentifier ?? "",
                                                            profileAppID: ProvisioningProfile.own?.applicationIdentifier,
                                                            teamID: ProvisioningProfile.own?.teamID)
    var showSelfCheck = false

    init(engine: any SigningEngine = EngineFactory.make()) {
        self.engine = engine
        prefs = Disk.load(Preferences.self, "preferences.json") ?? Preferences()
        library = Disk.loadList(InstalledApp.self, "library.json") ?? []
        indexLibrary()
        engine.keepImports(keptImportFolders)
        LibrarySpotlight.index(library)
        refreshEngine()
        noteSelfSigner()
        showOnboarding = certificates.isEmpty && !prefs.skippedCertificate
        let d = UserDefaults.standard
        Self.dropPersistedLaunchKeys(d)
        let lens = d.string(forKey: "FSLens") != nil
        // E11: a self-update ends with FastSign closing; this launch says how it went (before the notice below,
        // which it replaces).
        let selfUpdated = selfUpdate.readPendingAtLaunch()
        if let title = d.string(forKey: Self.inFlightKey) {
            d.removeObject(forKey: Self.inFlightKey)
            if !lens, !selfUpdated {
                interruptedNotice = "FastSign closed before \(title.isEmpty ? "the app" : title) finished installing. Tap Get to start again."
            }
        }
        if let problem = selfCheckProblem, !lens {
            let key = "selfCheck.shown." + (Bundle.main.bundleIdentifier ?? "") + "|" + (ProvisioningProfile.own?.uuid ?? "")
            if !d.bool(forKey: key) {
                d.set(true, forKey: key)
                showSelfCheck = true
                FSLog.engine.notice("self-check: \(problem, privacy: .public)")
            }
        }
        // A "ready to install" notification tapped: bring the install screen back for Apple's prompt.
        Notify.opened = { [weak self] in
            guard let self, self.session != nil else { return }
            self.showInstallSheet = true
        }
    }

    /// F20: the DEBUG launch keys (`-FSOpenURL`, `-FSLens`...) belong to one launch's arguments. If one ever lands
    /// in the app's saved defaults (a tool writing the plist, an old build), every later launch would replay it, e.g.
    /// opening an app page with no taps. Saved copies are removed; launch arguments still work.
    private static func dropPersistedLaunchKeys(_ d: UserDefaults) {
        guard let id = Bundle.main.bundleIdentifier, var saved = d.persistentDomain(forName: id) else { return }
        let stale = ["FSOpenURL", "FSLens", "FSLensApp", "FSLensNotify", "FSSteps", "FSInstallStyle", "FSSelfUpdate",
                     "FSSelfUpdateAuto", "FSSelfUpdateAllowSame", "FSSelfUpdateSHA256", "FSSelfUpdateHandOff",
                     "FSSelfUpdateSettle", "FSSelfUpdateExitDelay"].filter { saved[$0] != nil }
        guard !stale.isEmpty else { return }
        for k in stale { saved[k] = nil }
        d.setPersistentDomain(saved, forName: id)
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

    /// Whether this copy is on the phone right now. Its check scheme answering is public API and proof; records
    /// from before the scheme was saved ask the engine (LSApplicationWorkspace, private and not always right:
    /// WQ Files showed Get after FastSign installed it, my iPhone, 2026-12-15).
    private func probeInstalled(_ app: InstalledApp) -> Bool {
        if let scheme = app.checkScheme { return CheckScheme.answers(scheme) }
        return engine.isInstalled(bundleID: app.installedBundleID)
    }

    /// Records from before schemes were saved that the engine can't see, and exactly one check scheme that answers
    /// with no record holding it (only FastSign adds fsck schemes, one per installed copy). The scheme goes to the
    /// newest such record: an older one is the likelier to have been deleted (Piano, gone from my iPhone, kept
    /// WQ Files on Get, 2026-12-15). A wrong guess undoes itself once that scheme stops answering.
    private func adoptLegacyScheme() {
        let unseen = library.indices.filter { library[$0].checkScheme == nil && !engine.isInstalled(bundleID: library[$0].installedBundleID) }
        guard let newest = unseen.max(by: { library[$0].installedAt < library[$1].installedAt }) else { return }
        let held = Set(library.compactMap(\.checkScheme))
        let free = CheckScheme.pool.filter { !held.contains($0) && CheckScheme.answers($0) }
        guard free.count == 1 else { return }
        library[newest].checkScheme = free[0]
        saveLibrary()
    }

    /// The Imports/<folder> each record's kept IPA lives in (ImportedIPA.relativePath).
    private var keptImportFolders: Set<String> {
        Set(library.compactMap { $0.importedIPA?.split(separator: "/").first.map(String.init) })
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

    /// Done on Add Certificate: the new pass becomes active and sits on top of the stack.
    func land(_ cert: Certificate, from frame: CGRect?) {
        engine.setActive(cert)
        refreshEngine()
        landing = Landing(id: cert.id, from: frame)
    }

    func importCertificate(files: [URL], password: String?) async throws -> Certificate {
        let cert = try await engine.importCertificate(files: files, password: password)
        // Replace means replace: a new certificate takes over from one that's ending, ended, revoked or missing
        // this iPhone. A healthy active one stays; switching is a tap in the certificates sheet.
        if let active = engine.activeCertificate, !PassStatus(active).isProblem {} else { engine.setActive(cert) }
        refreshEngine()
        return cert
    }

    func setActive(_ c: Certificate) {
        #if DEBUG
        if lensFixture { activeCertificate = c; return }
        #endif
        engine.setActive(c); refreshEngine()
    }

    func remove(_ c: Certificate) {
        #if DEBUG
        if lensFixture {
            certificates.removeAll { $0.id == c.id }
            if activeCertificate?.id == c.id { activeCertificate = certificates.first }
            return
        }
        #endif
        engine.remove(c); refreshEngine()
    }

    /// Asks Apple about one certificate (the active one by default).
    func checkRevocation(_ certificate: Certificate? = nil) async {
        guard let c = certificate ?? activeCertificate else { return }
        #if DEBUG
        if lensFixture { return }   // a lens's certificates are fake; Apple never hears about them
        #endif
        _ = await engine.checkRevocation(c)
        refreshEngine()
    }

    // MARK: Preferences

    func updatePrefs(_ change: (inout Preferences) -> Void) {
        change(&prefs)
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
        var o = prefs.options[bundleID.lowercased()] ?? SignOptions()
        o.expectedSHA256 = nil      // belongs to one build, never remembered
        return o
    }

    // MARK: Library

    private func indexLibrary() {
        var index: [String: InstalledApp] = [:]
        for app in library where !app.secondCopy {
            let key = app.originalBundleID.lowercased()
            if index[key] == nil { index[key] = app }
        }
        recordByBundleID = index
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
        guard let r = record(for: bundleID) else { return false }
        return installedBundles.contains(r.installedBundleID)
    }

    func isInstalled(record app: InstalledApp) -> Bool { installedBundles.contains(app.installedBundleID) }

    /// A newer build of an installed app from any source (by bundle ID), on the same build line
    /// (AppGroup.update(from:variant:)). Every Get resolves with the same rule (AppGroup.freshest(like:)).
    func update(for app: InstalledApp) -> CatalogueBuild? {
        catalogue.group(for: app.originalBundleID)?.update(from: app.version, variant: app.variant)
    }

    /// "Keeps your data" only when it truly does: same team as the copy on the phone.
    func updateKeepsData(_ app: InstalledApp) -> Bool {
        guard let team = app.teamID, let active = activeCertificate?.teamID else { return false }
        return team == active
    }

    /// A11: what Library knows when the engine can't see the installed copy (iOS 27's proxy, apps installed before
    /// the engine's ledger): FastSign put another team's copy of this app on the iPhone. Said before Install,
    /// because iOS won't replace it and only deleting it (and its data) clears the way.
    func withLibraryChecks(_ checks: [PreflightCheck], bundleID: String) -> [PreflightCheck] {
        #if DEBUG
        if let lens = installWarnLens { return lens }
        #endif
        guard !checks.contains(where: { $0.id == "app.installed" }),
              let rec = record(for: bundleID), let team = rec.teamID, !team.isEmpty,
              let active = activeCertificate?.teamID, team != active else { return checks }
        var out = checks
        out.append(PreflightCheck(id: "app.installed", label: "Installed", value: rec.version, level: .warning,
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

    /// Library order: apps with an update first, then the newest install first.
    var libraryOrdered: [InstalledApp] {
        let withUpdate = Set(library.filter { update(for: $0) != nil }.map(\.id))
        return library.sorted { a, b in
            let ua = withUpdate.contains(a.id), ub = withUpdate.contains(b.id)
            return ua != ub ? ua : a.installedAt > b.installedAt
        }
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
        guard let s = session, s.request.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame else { return nil }
        return s
    }

    var isBusy: Bool { session?.isRunning == true }

    func request(for build: CatalogueBuild, options: SignOptions? = nil) -> InstallRequest {
        let b = catalogue.enriched(build)
        var opts = options ?? rememberedOptions(for: b.bundleID)
        // The feed's IPA hash, when known: the engine checks the download against it before signing.
        opts.expectedSHA256 = b.facts?.sha256.flatMap(Self.sha256Hex)
        return InstallRequest(source: .remote(b.downloadURL),
                              title: opts.displayName ?? catalogue.displayName(for: b.bundleID, fallback: NameCleaner.base(b.rawName)),
                              subtitle: catalogue.variant(of: b),
                              bundleID: b.bundleID, version: b.version, sizeBytes: b.size,
                              iconURL: catalogue.iconURL(for: b), iconPNG: nil, sourceName: b.sourceName,
                              downloadURL: b.downloadURL,
                              options: opts)
    }

    /// 64 hex characters, lower-cased; anything else is ignored rather than failing every install.
    private static func sha256Hex(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t.count == 64 && t.allSatisfy(\.isHexDigit) ? t : nil
    }

    func get(_ build: CatalogueBuild) {
        start(request(for: build))
    }

    func start(_ request: InstallRequest) {
        #if DEBUG
        if lensFixture || catalogue.sourcesFixture { return }   // a lens never installs anything
        #endif
        if let s = session, s.isRunning {
            showInstallSheet = true      // one at a time: show the one in flight
            return
        }
        guard activeCertificate != nil else {
            showCertificateSheet = true
            return
        }
        getTaps += 1
        let s = InstallSession(request: request, isFirstInstall: !prefs.hasInstalledOnce)
        s.signer = activeCertificate     // a switch mid-install mustn't change whose app it is
        session = s
        showInstallSheet = true
        let stream: AsyncStream<InstallStage>
        if request.isSelfUpdate, let updater = engine as? SelfUpdating {
            // E11: signed as the running FastSign; it closes at the end, so no in-flight notice and no record.
            stream = updater.installSelf(request.source, sha256: request.options.expectedSHA256)
        } else {
            // Remembered under the bundle ID it installs as: a copy's choices never leak into the original's Get.
            saveCustomisation(request.options, for: request.options.bundleID ?? request.bundleID)
            stream = engine.install(request.source, title: request.title, options: request.options)
            UserDefaults.standard.set(request.options.displayName ?? request.title, forKey: Self.inFlightKey)
        }
        installTask = Task { [weak self] in
            defer { UserDefaults.standard.removeObject(forKey: AppModel.inFlightKey) }
            for await stage in stream {
                guard let self else { return }
                s.receive(stage)
                switch stage {
                case .done: self.finished(s)
                case .failed(let f) where f.isCancellation: self.closeCancelled(s)
                case .failed: self.warnings += 1
                default: break
                }
            }
            if let self, s.isRunning {
                // The stream ended without a final stage: say so plainly rather than spin forever.
                withAnimation(Theme.smooth) {
                    s.apply(.failed(InstallFailure(title: "Install stopped", reason: "FastSign lost track of the install.",
                                                   action: "Try Again", log: "stream ended early")))
                }
                self.warnings += 1
            }
        }
    }

    func retry() {
        guard let s = session else { return }
        session = nil
        start(s.request)
    }

    func cancel() {
        UserDefaults.standard.removeObject(forKey: Self.inFlightKey)
        engine.cancel()
        installTask?.cancel()
        if let s = session, s.isRunning {
            s.apply(.failed(InstallFailure(title: "Cancelled", reason: "Nothing was installed.", action: nil,
                                           log: "cancelled by user", isCancellation: true)))
            closeCancelled(s)
        } else {
            showInstallSheet = false
        }
    }

    /// A cancel is on purpose, not an error: close the install screen and leave nothing in the bottom bar.
    /// With the screen up, `endedSessionClosed()` clears the session once the cover has gone (so it never empties
    /// mid-animation); with it hidden, it goes now.
    private func closeCancelled(_ s: InstallSession) {
        guard session === s else { return }
        if showInstallSheet { showInstallSheet = false } else { session = nil }
    }

    /// The install screen has gone. Once its result has been seen (done, failed or cancelled) the session goes
    /// with it, so the bottom bar only ever shows an install in the background, or one that ended while hidden
    /// and hasn't been looked at yet.
    func endedSessionClosed() {
        if let s = session, !s.isRunning { session = nil }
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
    /// The running background lens (`-FSLens bg-*`), shown as a panel over Browse.
    var backgroundLens: BackgroundLens?
    /// `-FSLens install-warn-team`: the pre-flight checks every app page shows instead of the engine's.
    @ObservationIgnored var installWarnLens: [PreflightCheck]?

    /// Lenses outside this file put their frozen install screen up here (`session` stays private(set)).
    func showLensSession(_ s: InstallSession) {
        session = s
        showInstallSheet = true
    }

    /// DEBUG lens: `-FSLens install-<state>` opens the install screen frozen at one state, using a real
    /// catalogue build (YouTube's Best Pick when the feed has it). No engine runs. Release builds have no lens.
    func openLens(_ name: String) async {
        if name.hasPrefix("bg-") { return await openBackgroundLens(name) }
        if name.hasPrefix("library-") { return await openLibraryLens(name) }
        if name.hasPrefix("cert-") { return await openCertificateLens(name) }
        if name.hasPrefix("customise") { return await openCustomiseLens(name) }
        if name.hasPrefix("sources-") { return await openSourcesLens(name) }
        if name.hasPrefix("install-fail-") || name == "install-warn-team" || name == "background-progress" {
            return await openInstallDiagnosisLens(name)
        }
        if name.hasPrefix("search-") { return await openSearchLens(name) }
        guard name.hasPrefix("install-") else { return }
        showOnboarding = false
        var build: CatalogueBuild?
        // Wait for the grouped catalogue too, so the icon is the app's best artwork, as on the Best Pick card.
        for _ in 0..<200 {
            build = catalogue.picks.first { $0.bundleID.caseInsensitiveCompare("com.google.ios.youtube") == .orderedSame }
                ?? catalogue.picks.first
            if build != nil, catalogue.fullyLoaded { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Apple's artwork replaces the repo icon a moment after the catalogue loads: wait until the icon settles.
        var icon = build.flatMap { catalogue.iconURL(for: $0) }
        var steady = 0
        for _ in 0..<60 where steady < 8 {
            try? await Task.sleep(for: .milliseconds(250))
            let now = build.flatMap { catalogue.iconURL(for: $0) }
            steady = now == icon ? steady + 1 : 0
            icon = now
        }
        guard let build else { return }
        let request = request(for: build)
        let total = request.sizeBytes ?? 146_182_910
        // Real-feeling timings for a 146 MB app: download 4.6 s, prepare 1.3 s, sign 3.8 s, verify 0.3 s,
        // Apple's prompt 4.2 s, install 5.2 s.
        var script: [(Double, InstallStage)] = [(0, .queued)]
        script += (0...10).map { (4.6 * Double($0) / 10, .downloading(received: total * Int64($0) / 10, total: total)) }
        script += [(4.6, .preparing), (5.9, .signing(fraction: 0)), (7.4, .signing(fraction: 0.4)), (9.7, .verifying),
                   (10.0, .waitingForApproval), (14.2, .installing(fraction: 0)), (17.4, .installing(fraction: 0.62)),
                   (19.4, .done(seconds: 19.4))]
        let stopAt: Double
        var last: InstallStage?
        switch name {
        case "install-download": stopAt = 2.8; last = .downloading(received: total * 6 / 10, total: total)
        case "install-sign": stopAt = 7.4
        case "install-wait": stopAt = 10.0
        case "install-installing": stopAt = 17.4
        case "install-fail":
            stopAt = 2.8
            last = .downloading(received: total * 6 / 10, total: total)
        default: stopAt = 19.4
        }
        let start = Date().addingTimeInterval(-stopAt)
        let s = InstallSession(request: request, isFirstInstall: true, startedAt: start)
        for (t, stage) in script where t < stopAt || (t == stopAt && last == nil) {
            s.apply(stage, at: start.addingTimeInterval(t))
        }
        if let last { s.apply(last, at: start.addingTimeInterval(stopAt)) }
        if name == "install-fail" {
            s.apply(.failed(InstallFailure(title: "Download failed", reason: "The download stopped before it finished.",
                                           action: "Try Again", log: "lens: download stopped at 60%")),
                    at: start.addingTimeInterval(stopAt + 0.4))
        }
        session = s
        showInstallSheet = true
        // install-play: the same script in real time from the start, to watch the morphs between states.
        guard name == "install-play" else { return }
        let live = InstallSession(request: request, isFirstInstall: true)
        session = live
        var clock = 0.0
        for (t, stage) in script {
            var wait = t - clock
            if case .installing(let f) = stage, f == 0 { wait += 4 }   // Apple's prompt stays up a little longer
            try? await Task.sleep(for: .seconds(max(0, wait)))
            clock = t
            guard session === live else { return }
            live.receive(stage)
        }
    }
    #endif

    private func finished(_ s: InstallSession) {
        successes += 1
        updatePrefs { $0.hasInstalledOnce = true }
        let r = s.request
        guard !r.isSelfUpdate else { return }
        // The engine's receipt says what really landed; the request's IDs are what was asked for.
        let receipt = engine.lastReceipt
        let installedID = receipt?.bundleID ?? r.options.bundleID ?? r.bundleID
        let signer = s.signer ?? activeCertificate
        // A copy is any install under another bundle ID: Library shows it as its own app.
        let isCopy = installedID.caseInsensitiveCompare(r.bundleID) != .orderedSame
        var signed = r.options
        signed.expectedSHA256 = nil
        var rec = InstalledApp(installedBundleID: installedID, originalBundleID: r.bundleID, name: r.options.displayName ?? r.title,
                               variant: r.subtitle, version: r.version, sizeBytes: r.sizeBytes ?? s.downloadTotal,
                               iconURL: r.options.iconID == nil ? r.iconURL : nil,
                               iconPNG: Self.iconPreview(r.options.iconID) ?? r.iconPNG,
                               sourceName: r.sourceName, downloadURL: r.downloadURL,
                               teamID: signer?.teamID, secondCopy: isCopy, installedAt: .now,
                               certificateID: signer?.id, signerName: signer.map(Pass.holder), signerExpires: signer?.expires,
                               options: signed)
        rec.checkScheme = receipt?.checkScheme
        if case .local(let url) = r.source { rec.importedIPA = ImportedIPA.relativePath(url) }
        library.removeAll { $0.installedBundleID.caseInsensitiveCompare(installedID) == .orderedSame }
        // The scheme was free when this install began, so no other copy answers it any more: another record holding
        // it is stale (its app was deleted and the scheme reused).
        if let scheme = rec.checkScheme {
            for i in library.indices where library[i].checkScheme == scheme { library[i].checkScheme = nil }
        }
        library.insert(rec, at: 0)
        Disk.save(library, "library.json")
        installedBundles.insert(installedID)
    }

    // MARK: Inbound files and links

    func handle(url: URL) {
        if url.isFileURL {
            let ext = url.pathExtension.lowercased()
            switch ext {
            case "ipa", "tipa":
                Task { await importIPA(url) }
            case "zip", "p12", "pfx", "mobileprovision", "esigncert", "pem", "cer":
                if certificateImportOpen { incomingCertificateFiles.append(url) } else { inbound = .certificate(files: [url]) }
            default:
                importError = "FastSign opens .ipa apps and certificate files (.zip, .p12, .mobileprovision)."
            }
            return
        }
        guard let scheme = url.scheme?.lowercased() else { return }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = Dictionary((comps?.queryItems ?? []).compactMap { i in i.value.map { (i.name, $0) } }, uniquingKeysWith: { a, _ in a })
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

    /// Set by links like fastsign://app?bundleID=...; Browse pushes the app page.
    var pendingAppBundleID: String?

    var importingIPA = false

    func importIPA(_ url: URL) async {
        importingIPA = true
        defer { importingIPA = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let (local, inspection) = try await engine.importIPA(url)
            inbound = .ipa(local: local, inspection: inspection)
        } catch {
            warnings += 1
            importError = "That file couldn't be opened as an app. " + (error as NSError).localizedDescription
        }
    }

    func installImported(local: URL, inspection: AppInspection, secondCopy: Bool) {
        var options = customisation(for: inspection.bundleID)
        if secondCopy {
            let copy = newCopy(of: inspection.bundleID, name: inspection.name)
            options = copy.remembered ?? SignOptions()
            options.bundleID = copy.bundleID
            options.displayName = copy.name
            options.secondCopy = true
            options.notifications = false
        }
        installImported(local: local, inspection: inspection, options: options)
    }

    func installImported(local: URL, inspection: AppInspection, options: SignOptions) {
        inbound = nil
        let req = InstallRequest(source: .local(local), title: options.displayName ?? inspection.name, subtitle: nil,
                                 bundleID: inspection.bundleID, version: inspection.version, sizeBytes: inspection.sizeBytes,
                                 iconURL: nil, iconPNG: inspection.iconPNG, sourceName: nil, downloadURL: nil, options: options)
        // Let the inspector sheet finish dismissing before the full-screen sheet comes up.
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            start(req)
        }
    }
}

enum FileTypes {
    static var ipa: UTType { UTType("com.apple.itunes.ipa") ?? UTType(filenameExtension: "ipa") ?? .zip }
    static var mobileProvision: UTType { UTType(filenameExtension: "mobileprovision") ?? .data }
    static var certificateFiles: [UTType] { [.zip, .pkcs12, mobileProvision] }
}
