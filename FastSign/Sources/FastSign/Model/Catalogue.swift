import Foundation

/// One downloadable build from any source (FastSign catalogue or an AltStore-format repo). Its fields live in one shared
/// object, copied when a copy is changed: the same builds sit in many lists at once (a source, its page, their groups,
/// search), and a big source has hundreds of thousands of them.
struct CatalogueBuild: Hashable, Identifiable, Sendable {
    struct Fields: Codable, Hashable, Sendable {
        var rawName: String
        var bundleID: String
        var developer: String
        var version: String
        var date: String
        var size: Int64?
        var minOS: String?
        var iconURL: URL?
        var downloadURL: URL
        var sourceName: String
        var sourceURL: URL?
        var appURL: URL?
        var pickNote: String?
        var feedID: String?
        var displayName: String?
        var facts: BuildFacts?
        var sourceID: String?
        var canonicalAppID: String?
        var listedBundleID: String?
        var note: String?
        var overview: String?
        var about: String?
        var peeked: PeekedFiles?
    }

    /// Written only while one build holds it (`own`), so sharing it between threads is safe.
    private final class Box: @unchecked Sendable {
        var fields: Fields
        /// Where a user-added source describes this build, in the source's own file.
        let words: SourceWords?
        init(_ fields: Fields, _ words: SourceWords?) { self.fields = fields; self.words = words }
    }
    private var box: Box

    private mutating func own() {
        if !isKnownUniquelyReferenced(&box) { box = Box(box.fields, box.words) }
    }

    /// The feed's stable build id when known, else the download URL (hosted feed links rotate daily).
    var id: String { box.fields.feedID ?? box.fields.downloadURL.absoluteString }
    var rawName: String { get { box.fields.rawName } set { own(); box.fields.rawName = newValue } }
    /// The ID inside the IPA when the feed knows it, else the listing's. It's what the build installs as, so what is
    /// installed, customised or copied goes by this one.
    var bundleID: String { get { box.fields.bundleID } set { own(); box.fields.bundleID = newValue } }
    var developer: String { get { box.fields.developer } set { own(); box.fields.developer = newValue } }
    var version: String { get { box.fields.version } set { own(); box.fields.version = newValue } }
    /// yyyy-MM-dd when known
    var date: String { get { box.fields.date } set { own(); box.fields.date = newValue } }
    var size: Int64? { get { box.fields.size } set { own(); box.fields.size = newValue } }
    var minOS: String? { get { box.fields.minOS } set { own(); box.fields.minOS = newValue } }
    var iconURL: URL? { get { box.fields.iconURL } set { own(); box.fields.iconURL = newValue } }
    var downloadURL: URL { get { box.fields.downloadURL } set { own(); box.fields.downloadURL = newValue } }
    /// repo label shown to people ("TubeVault")
    var sourceName: String { get { box.fields.sourceName } set { own(); box.fields.sourceName = newValue } }
    var sourceURL: URL? { get { box.fields.sourceURL } set { own(); box.fields.sourceURL = newValue } }
    /// fastsign.dev/app/<id> when known
    var appURL: URL? { get { box.fields.appURL } set { own(); box.fields.appURL = newValue } }
    var pickNote: String? { get { box.fields.pickNote } set { own(); box.fields.pickNote = newValue } }
    // FastSign app feed only.
    var feedID: String? { get { box.fields.feedID } set { own(); box.fields.feedID = newValue } }
    /// the app's real name, decided server-side
    var displayName: String? { get { box.fields.displayName } set { own(); box.fields.displayName = newValue } }
    /// from the IPA itself, before download
    var facts: BuildFacts? { get { box.fields.facts } set { own(); box.fields.facts = newValue } }
    /// The user-added source this build came from (SourceRecord.id); nil for FastSign's own catalogue.
    var sourceID: String? { get { box.fields.sourceID } set { own(); box.fields.sourceID = newValue } }
    /// Canonical app bundle ID from catalogue identity, when it differs from the listed bundleID.
    var canonicalAppID: String? { get { box.fields.canonicalAppID } set { own(); box.fields.canonicalAppID = newValue } }
    /// The listing's bundle ID when the IPA has another. Repos list some builds under a different app's ID.
    var listedBundleID: String? { get { box.fields.listedBundleID } set { own(); box.fields.listedBundleID = newValue } }
    /// What this build adds, in its uploader's words (cleaned): the feed's `desc`, a source version's notes. A source's
    /// are read from its file when something asks (SourceWords).
    var note: String? { get { box.fields.note ?? box.words?.note } set { own(); box.fields.note = newValue } }
    /// Optional unified FastSign overview for this build (replaces About + This build when set by the feed).
    var overview: String? { get { box.fields.overview } set { own(); box.fields.overview = newValue } }
    /// What the app is, as a user-added source describes it (its subtitle or the opening of its description).
    /// FastSign's own catalogue keeps this per app instead (the app list, AppAbout).
    var about: String? { get { box.fields.about ?? box.words?.about } set { own(); box.fields.about = newValue } }
    /// What is inside a build from a user-added source, from a look at the file's listing. nil until then.
    var peeked: PeekedFiles? { get { box.fields.peeked } set { own(); box.fields.peeked = newValue } }

    init(rawName: String, bundleID: String, developer: String, version: String, date: String, size: Int64? = nil,
         minOS: String? = nil, iconURL: URL? = nil, downloadURL: URL, sourceName: String, sourceURL: URL? = nil,
         appURL: URL? = nil, pickNote: String? = nil, feedID: String? = nil, displayName: String? = nil,
         facts: BuildFacts? = nil, sourceID: String? = nil, canonicalAppID: String? = nil, listedBundleID: String? = nil,
         note: String? = nil, overview: String? = nil, about: String? = nil, peeked: PeekedFiles? = nil,
         words: SourceWords? = nil) {
        box = Box(Fields(rawName: rawName, bundleID: bundleID, developer: developer, version: version, date: date, size: size,
                         minOS: minOS, iconURL: iconURL, downloadURL: downloadURL, sourceName: sourceName, sourceURL: sourceURL,
                         appURL: appURL, pickNote: pickNote, feedID: feedID, displayName: displayName, facts: facts,
                         sourceID: sourceID, canonicalAppID: canonicalAppID, listedBundleID: listedBundleID, note: note,
                         overview: overview, about: about, peeked: peeked), words)
    }

    static func == (a: CatalogueBuild, b: CatalogueBuild) -> Bool {
        a.box === b.box || (a.box.fields == b.box.fields && a.box.words == b.box.words)
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var groupKey: String { (canonicalAppID ?? listedID).lowercased() }
    var listedID: String { listedBundleID ?? bundleID }

    /// The feed files this build under another app than its listing names, and hasn't seen the IPA's own ID yet:
    /// `bundleID` can be a different app's, or a fork's own.
    var bundleIDInDoubt: Bool {
        guard let canonicalAppID, facts?.ipaBundleID == nil, facts?.inspected != true else { return false }
        return canonicalAppID.caseInsensitiveCompare(bundleID) != .orderedSame
    }

    /// Pre-flight input from feed facts, so checks run before the download. nil until the server has looked
    /// inside the IPA. The engine inspects the real file again after download.
    var inspection: AppInspection? {
        guard let facts, let encrypted = facts.encrypted else { return nil }
        return AppInspection(name: displayName ?? rawName, bundleID: facts.ipaBundleID ?? bundleID, version: version,
                             build: facts.build ?? "", minimumOS: minOS ?? "", sizeBytes: facts.unpacked ?? size ?? 0,
                             encrypted: encrypted, injectedLibraries: facts.injected ?? [],
                             extensions: facts.extensions ?? [], iconPNG: nil)
    }
}

/// What a look at a file's own listing found, without downloading it (SourcePeek).
struct PeekedFiles: Codable, Hashable, Sendable {
    /// The libraries inside. nil when its host wouldn't show them.
    var names: [String]?
    /// The file isn't there any more.
    var isGone = false
}

extension CatalogueBuild: Codable {
    init(from decoder: Decoder) throws { box = Box(try Fields(from: decoder), nil) }

    /// Saved with its source's words written out: the source's file can change or go.
    func encode(to encoder: Encoder) throws {
        var fields = box.fields
        if box.words != nil { (fields.note, fields.about) = (note, about) }
        try fields.encode(to: encoder)
    }
}

extension CatalogueBuild {
    /// Its main tweaks (TweakLine), nil while nobody has looked inside.
    var tweakLine: String? {
        if let facts, facts.inspected || facts.tweaks != nil || facts.injected != nil {
            return TweakLine.of(tweaks: facts.tweaks, injected: facts.injected, tweakIds: facts.tweakIds, title: rawName)
        }
        return peeked?.names.map { TweakLine.of(injected: $0, title: rawName) }
    }

    /// From one of the user's sources, and its host wouldn't show what is inside: only its title says what it is.
    var isUnchecked: Bool { sourceID != nil && facts == nil && peeked.map { $0.names == nil && !$0.isGone } == true }
}

/// What we know about the IPA. nil = unknown.
struct BuildFacts: Codable, Hashable, Sendable {
    var build: String?
    var ipaBundleID: String?
    var sha256: String?
    var encrypted: Bool?
    var arm64e: Bool?
    var inspected = false         // the full inspection ran, so empty lists below mean "none"
    var injected: [String]?
    var tweaks: [String]?
    var tweakIds: [String: String]?
    var extensions: [String]?     // appex names
    var hasWatchApp: Bool?
    var hasAppClip: Bool?
    var unpacked: Int64?
    var category: String?
    var deviceFamily: [Int]?
    var capabilities: [String]?
    var suggestCertificateID: Bool? = nil

    /// Everything injected, as an installed copy's record keeps it (InstalledApp.inside). nil when not known.
    var inside: [String]? {
        guard inspected || tweaks != nil || injected != nil else { return nil }
        guard let injected else { return tweaks ?? [] }
        // A file name that several forks share only counts as a file: as a tweak's name it says nothing (TweakLine.of).
        return injected + (tweaks ?? []).filter { TweakLibrary.forkIDsByFilename[TweakLibrary.key($0)] == nil }
    }
}

/// All builds of one app, grouped by bundle ID, newest upload first. Everything a row shows is worked out once
/// here, off the main actor, when the catalogue is built (never per render).
struct AppGroup: Identifiable, Hashable, Sendable {
    let id: String                 // lowercased bundle ID
    let name: String               // clean app name
    let builds: [CatalogueBuild]   // newest upload first
    let iconURL: URL?
    /// The highest version in the group (then build number; the newest upload on a tie), from any source.
    /// Upload order is not version order: a repo can post an older version after another posted a newer one.
    let newest: CatalogueBuild
    /// Cleaned label per build (pick notes aside), keyed by `variantKey`. nil value = the plain app.
    private let labels: [String: NameCleaner.Label?]
    /// Build line ("" = the plain app, else the tweak's name without its version) to its newest build.
    private let newestOnLine: [String: CatalogueBuild]
    /// Variant text as rows show it (and as InstalledApp.variant records it) to its line.
    private let lineOfVariant: [String: String]
    /// What each build is, by what's inside it (Kin). A build nobody has looked inside isn't here.
    private let kinOf: [String: Kin]
    /// The newest build of each kind under each name, and the newest app version under each name.
    private let newestOfKin: [Kin: CatalogueBuild]
    private let newestAppOfKin: [String: [String: CatalogueBuild]]
    /// See aheadOfHome.
    private let tooNew: Set<String>
    /// Build lines as people name them, the plain app ("") first, then by how many builds each line has:
    /// "Taurus", "Chroma". Search shows them as one row's quiet second line, never as rows of their own.
    let lineNames: [(line: String, name: String)]

    init(id: String, name: String, builds: [CatalogueBuild]) {
        self.id = id
        self.name = name
        self.builds = builds
        iconURL = Self.bestIcon(builds)
        var cachedLabels: [String: NameCleaner.Label?] = [:]
        cachedLabels.reserveCapacity(builds.count)
        var runnableOnLine: [String: CatalogueBuild] = [:]
        var anyOnLine: [String: CatalogueBuild] = [:]   // ignoring whether this device can run it
        var lines: [String: String] = [:]
        var named: [String: (name: String, count: Int)] = [:]
        var bestRunnable: CatalogueBuild?
        var bestAny = builds[0]
        var kins: [String: Kin] = [:]
        var runnableKin: [Kin: CatalogueBuild] = [:]
        var appOfKin: [String: [String: CatalogueBuild]] = [:]
        let tweakLines = builds.map(\.tweakLine)
        let tooNew = Self.aheadOfHome(builds, tweakLines)
        self.tooNew = tooNew
        for (build, tweak) in zip(builds, tweakLines) {
            let key = Self.variantKey(build)
            if cachedLabels[key] == nil {
                cachedLabels[key] = .some(NameCleaner.label(rawName: build.rawName, groupName: name, source: build.sourceName))
            }
            let label = cachedLabels[key] ?? nil
            let line = Self.line(label)
            named[line, default: (label?.name ?? "", 0)].count += 1
            let newerOnLine = { (other: CatalogueBuild) in
                Self.fresher(build, label, than: other, cachedLabels[Self.variantKey(other)] ?? nil)
            }
            if anyOnLine[line].map(newerOnLine) ?? true { anyOnLine[line] = build }
            if Self.fresher(build, than: bestAny) { bestAny = build }
            let kin = tweak.map { Kin(tweak: $0, line: line) }
            if let kin { kins[build.id] = kin }
            // Get takes the newest build this device can run: repos keep older builds for older iOS on the same line.
            if Self.runsHere(build), !tooNew.contains(build.id) {
                if let kin {
                    if runnableKin[kin].map(newerOnLine) ?? true { runnableKin[kin] = build }
                    if appOfKin[kin.what]?[line].map({ Self.fresher(build, than: $0) }) ?? true {
                        appOfKin[kin.what, default: [:]][line] = build
                    }
                }
                if runnableOnLine[line].map(newerOnLine) ?? true { runnableOnLine[line] = build }
                if bestRunnable.map({ Self.fresher(build, than: $0) }) ?? true { bestRunnable = build }
            }
            if let text = label?.text, lines[text] == nil { lines[text] = line }
            if let pick = NameCleaner.pickVariant(build), lines[pick] == nil { lines[pick] = line }
        }
        labels = cachedLabels
        newestOnLine = anyOnLine.merging(runnableOnLine) { _, runnable in runnable }
        lineOfVariant = lines
        kinOf = kins
        newestOfKin = runnableKin
        newestAppOfKin = appOfKin
        newest = bestRunnable ?? bestAny
        lineNames = named.map { (line: $0.key, name: $0.value.name, count: $0.value.count) }
            .sorted { a, b in
                if a.line.isEmpty != b.line.isEmpty { return a.line.isEmpty }
                return a.count != b.count ? a.count > b.count : a.name < b.name
            }
            .map { (line: $0.line, name: $0.name) }
    }

    static func == (a: AppGroup, b: AppGroup) -> Bool { a.id == b.id && a.builds == b.builds && a.name == b.name }
    func hash(into hasher: inout Hasher) { hasher.combine(id); hasher.combine(builds.count) }

    /// The newest build on one line ("" = the plain app), from any source.
    func newest(onLine line: String) -> CatalogueBuild? { newestOnLine[line] }

    /// The line an installed copy is on, from its recorded variant text (InstalledApp.variant).
    func line(ofVariant variant: String?) -> String {
        guard let variant else { return "" }
        return lineOfVariant[variant] ?? Self.line(NameCleaner.label(rawName: variant, groupName: "", source: ""))
    }

    // MARK: Which build a Get installs

    /// Strictly newer app version (then build number). Dates never decide: a re-upload of the same version is
    /// not newer, so a Best Pick isn't swapped for someone else's copy of the same build.
    static func fresher(_ a: CatalogueBuild, than b: CatalogueBuild) -> Bool {
        VersionOrder.compare(version: a.version, build: a.facts?.build, date: "",
                             version: b.version, build: b.facts?.build, date: "") > 0
    }

    /// Between two builds on one line. A tweak line goes by the tweak's own version, and a release beats any
    /// pre-release: "Taurus 0.60.5 beta 2" on Spotify 9.2.0 is not newer than "Taurus 0.60.6" on Spotify 9.1.90.
    /// The app's version decides only between builds of the same tweak version, or on the plain app's line.
    static func fresher(_ a: CatalogueBuild, _ aLabel: NameCleaner.Label?, than b: CatalogueBuild,
                        _ bLabel: NameCleaner.Label?) -> Bool {
        if let tweakA = aLabel?.version, let tweakB = bLabel?.version {
            let preA = isPrerelease(tweakA), preB = isPrerelease(tweakB)
            if preA != preB { return preB }
            let byTweak = VersionOrder.compare(tweakA, tweakB)
            if byTweak != 0 { return byTweak > 0 }
        }
        return fresher(a, than: b)
    }

    /// Label versions spell pre-releases as words: "0.61.0 beta", "2.0 rc 1".
    static func isPrerelease(_ version: String) -> Bool {
        version.split(separator: " ").contains { $0 == "beta" || $0 == "alpha" || $0 == "rc" }
    }

    private func label(of build: CatalogueBuild) -> NameCleaner.Label? {
        labels[Self.variantKey(build)] ?? NameCleaner.label(rawName: build.rawName, groupName: name, source: build.sourceName)
    }

    /// This device's iOS, as "major.minor.patch". Tests may set it.
    nonisolated(unsafe) static var deviceOS: String = {
        #if os(iOS)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        #else
        return "99"   // Linux checks: the kernel's version isn't an iOS version
        #endif
    }()

    /// No stated minimum, or one this device meets.
    static func runsHere(_ build: CatalogueBuild) -> Bool {
        guard let minOS = build.minOS?.trimmingCharacters(in: .whitespaces), !minOS.isEmpty else { return true }
        return !VersionOrder.newer(minOS, than: deviceOS)
    }

    private static func line(_ label: NameCleaner.Label?) -> String { label?.name.lowercased() ?? "" }

    /// The build's line: the plain app (""), or a tweak by name ("taurus"), whatever source posted it.
    /// Different lines are different apps to people, so nothing here crosses one.
    func line(of build: CatalogueBuild) -> String { Self.line(label(of: build)) }

    /// What a build is: its main tweaks, and the name it goes under. Builds are the same thing when `what` matches.
    private struct Kin: Hashable, Sendable {
        var tweak: String
        var line: String
        /// Without a tweak inside, or with one whose file several forks share, only the name tells builds apart.
        var what: String { tweak.isEmpty || tweak.contains("file:") ? tweak + "\u{1F}" + line : tweak }
    }

    /// The newest build that is the same thing as `kin`: the same name first, by the tweak's own version. Another
    /// uploader's name for the same tweak only stands in when its app is newer than every build under this name, because
    /// two names' version numbers can't be compared.
    private func newer(_ kin: Kin, sameName: (CatalogueBuild) -> Bool, otherName: (CatalogueBuild) -> Bool) -> CatalogueBuild? {
        if let same = newestOfKin[kin], sameName(same) { return same }
        let names = newestAppOfKin[kin.what] ?? [:]
        guard let other = names.filter({ $0.key != kin.line }).map(\.value).max(by: { a, b in
            Self.fresher(b, than: a) || (!Self.fresher(a, than: b) && a.id > b.id)
        }) else { return nil }
        if let own = names[kin.line], !Self.fresher(other, than: own) { return nil }
        return otherName(other) ? other : nil
    }

    /// Builds that put a tweak into a newer app than the tweak's own source does. Other uploaders move a tweak to each new
    /// version of the app, whether it works there or not. They can still be picked by hand; nothing here suggests them.
    /// A source that has gone quiet stops counting, so nobody is held back for ever.
    private static func aheadOfHome(_ builds: [CatalogueBuild], _ tweakLines: [String?]) -> Set<String> {
        var homes: [String: CatalogueBuild] = [:]
        for case (let build, let tweak?) in zip(builds, tweakLines) where !tweak.isEmpty && TweakLine.isHome(build.sourceURL, of: tweak) {
            if homes[tweak].map({ VersionOrder.newer(build.version, than: $0.version) }) ?? true { homes[tweak] = build }
        }
        homes = homes.filter { $0.value.date >= quietSince }
        guard !homes.isEmpty else { return [] }
        return Set(zip(builds, tweakLines).compactMap { build, tweak in
            guard let home = tweak.flatMap({ homes[$0] }), VersionOrder.newer(build.version, than: home.version) else { return nil }
            return build.id
        })
    }

    /// A tweak's own source that has posted nothing since then has gone quiet. Tests may set it.
    nonisolated(unsafe) static var quietSince: String = {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        return day.string(from: Date(timeIntervalSinceNow: -45 * 86_400))
    }()

    /// The build a Get installs when a list, card or link points at `build`: the newest build that is the same thing,
    /// from any source, or `build` itself when nothing newer exists. Trending, picks and Latest name a specific
    /// upload, which can be a version behind by the time it's shown. A build nobody has looked inside goes by its name.
    func freshest(like build: CatalogueBuild) -> CatalogueBuild {
        if let kin = kinOf[build.id] {
            return newer(kin, sameName: { Self.fresher($0, label(of: $0), than: build, label(of: build)) },
                         otherName: { Self.fresher($0, than: build) }) ?? build
        }
        guard let top = newestOnLine[line(of: build)], Self.fresher(top, label(of: top), than: build, label(of: build)) else {
            return build
        }
        return top
    }

    /// The build Get installs from a list row: the Best Pick's line when the group has one, else the newest.
    var rowBuild: CatalogueBuild { builds.first(where: { $0.pickNote != nil }).map(freshest(like:)) ?? newest }

    /// What an installed copy is. `tweak` is what was inside it when it was installed (TweakLine). Copies from before
    /// that was saved are recognised by the build they came from, else by the only thing builds under their name are.
    private func kin(ofInstalled version: String, variant: String?, tweak: String?) -> Kin? {
        let line = line(ofVariant: variant)
        if let tweak { return Kin(tweak: tweak, line: line) }
        let named = builds.filter { self.line(of: $0) == line }
        let same = named.first { $0.version == version && kinOf[$0.id] != nil && self.variant(of: $0) == variant }
        if let same { return kinOf[same.id] }
        let kinds = Set(named.compactMap { kinOf[$0.id] })
        return kinds.count == 1 ? kinds.first : nil
    }

    /// The update check: the newest build that is the same thing as the installed copy, when it's newer than `version`.
    /// On a tweak line the tweak's version decides, as for Get: a newer Taurus is an update even on the same Spotify.
    ///
    /// A build from the user's sources whose host won't show what is inside is offered by its name, and only when nothing
    /// better is known (CatalogueBuild.isUnchecked says so on screen).
    func update(from version: String, variant: String?, tweak: String? = nil) -> CatalogueBuild? {
        let line = line(ofVariant: variant)
        let installed = variant.flatMap { NameCleaner.label(rawName: $0, groupName: "", source: "")?.version }
        func isNewer(_ build: CatalogueBuild) -> Bool {
            // A title with two versions in it can read as newer than itself.
            if build.version == version, let variant, self.variant(of: build) == variant { return false }
            if let installed, let offered = label(of: build)?.version {
                let byTweak = VersionOrder.compare(offered, installed)
                if byTweak != 0 { return byTweak > 0 }
            }
            return VersionOrder.newer(build.version, than: version)
        }
        if let kin = kin(ofInstalled: version, variant: variant, tweak: tweak) {
            if let known = newer(kin, sameName: isNewer, otherName: { VersionOrder.newer($0.version, than: version) }) { return known }
        } else if let onLine = newestOnLine[line], kinOf[onLine.id] != nil || onLine.sourceID == nil, isNewer(onLine) {
            return onLine
        }
        return builds.filter { $0.isUnchecked && Self.runsHere($0) && self.line(of: $0) == line && isNewer($0) }
            .reduce(nil) { best, next in
                best.map { Self.fresher(next, label(of: next), than: $0, label(of: $0)) ? next : $0 } ?? next
            }
    }

    /// `build` isn't a newer or older version of the installed copy: it carries other tweaks, or puts its tweak into an app
    /// the tweak isn't made for yet. Installing it would swap one thing for another, so nothing calls it an update.
    func isSomethingElse(_ build: CatalogueBuild, than version: String, variant: String?, tweak: String?) -> Bool {
        if tooNew.contains(build.id), VersionOrder.newer(build.version, than: version) { return true }
        guard let this = kinOf[build.id], let installed = kin(ofInstalled: version, variant: variant, tweak: tweak) else { return false }
        return this.tweak != installed.tweak
    }

    /// The newest build that is the same thing as an installed copy, newer or not: what its row shows with no update.
    func counterpart(of version: String, variant: String?, tweak: String?) -> CatalogueBuild? {
        kin(ofInstalled: version, variant: variant, tweak: tweak).flatMap { newestOfKin[$0] } ?? newest(onLine: line(ofVariant: variant))
    }

    /// Builds from the user's sources that could be an update for an installed copy, if only it was known what is inside:
    /// newest first. Any name counts, because the name is what can't be trusted.
    func worthLookingInside(from version: String) -> [CatalogueBuild] {
        builds.filter { $0.sourceID != nil && $0.facts == nil && $0.peeked == nil && Self.runsHere($0)
            && VersionOrder.compare($0.version, version) >= 0 }
            .sorted { Self.fresher($0, than: $1) }
    }

    /// The app's real icon, not whatever a repo pasted in: Apple's own artwork (512 px) first, then FastSign's
    /// channel icons, then repo icons, and stock-image sites last. Within a tier, the URL most builds use.
    static func bestIcon(_ builds: [CatalogueBuild]) -> URL? {
        var counts: [URL: Int] = [:]
        for build in builds { if let url = build.iconURL { counts[url, default: 0] += 1 } }
        return counts.min { a, b in
            let tierA = iconTier(a.key), tierB = iconTier(b.key)
            if tierA != tierB { return tierA < tierB }
            return a.value != b.value ? a.value > b.value : a.key.absoluteString < b.key.absoluteString
        }?.key
    }

    static func iconTier(_ url: URL) -> Int {
        let host = url.host()?.lowercased() ?? ""
        if host.hasSuffix("mzstatic.com") { return 0 }
        if host == "fastsign.dev" { return 1 }
        if ["vecteezy.com", "duckduckgo.com", "wikimedia.org", "imgur.com", "pngtree.com", "freepik.com", "flaticon.com",
            "pinimg.com", "pngwing.com", "iconfinder.com", "icons8.com", "twimg.com"].contains(where: { host.hasSuffix($0) }) { return 3 }
        return 2
    }

    /// One row per distinct build (same cleaned name and version), for "Other builds". Of each set, the one with the
    /// newest app version (then the newest upload). Order follows the group (newest first).
    func distinctBuilds(excluding current: CatalogueBuild?) -> [CatalogueBuild] {
        func key(_ build: CatalogueBuild) -> String { (variant(of: build) ?? "").lowercased() }
        let skip = current.map(key)
        var best: [String: CatalogueBuild] = [:]
        var order: [String] = []
        for build in builds {
            let buildKey = key(build)
            if buildKey == skip { continue }
            if let have = best[buildKey] {
                if VersionOrder.compare(build, have) > 0 { best[buildKey] = build }
            } else {
                best[buildKey] = build
                order.append(buildKey)
            }
        }
        return order.compactMap { best[$0] }
    }

    /// The cleaned variant depends only on the raw name and source (plus the group name).
    static func variantKey(_ build: CatalogueBuild) -> String { build.rawName + "\u{1F}" + build.sourceName }

    /// Same answer as NameCleaner.variant(build, groupName: name), from the cache when the build is known.
    func variant(of build: CatalogueBuild) -> String? {
        if let pick = NameCleaner.pickVariant(build) { return pick }
        if let cached = labels[Self.variantKey(build)] { return cached?.text }
        return NameCleaner.label(rawName: build.rawName, groupName: name, source: build.sourceName)?.text
    }
}

/// One search result: an app (its group, every source and build line in one), and the build line the query
/// named when it matched a tweak rather than the app ("taurus" finds YouTube on its Taurus line).
struct SearchHit: Identifiable, Hashable, Sendable {
    var group: AppGroup
    /// The matched build line ("taurus"), or nil when the app itself matched.
    var line: String?
    var score: Int
    var id: String { group.id }
}

/// Search over the catalogue, built off the main actor with the groups. Every text is lower-cased and
/// diacritic-folded once ("Pokémon" matches "pokemon"), and split into words, so a keystroke does plain prefix
/// and substring checks, with a small typo allowance ("spotfy", "youtueb") only when nothing matched exactly.
/// Matches the app's name, its developers, its tweak and build names and its bundle ID.
struct SearchIndex: Sendable {
    struct Entry: Sendable {
        var name: String             // folded group name
        var nameWords: [String]
        var developers: [String]     // folded, unique
        /// Folded raw build names and tweak names, unique, each with the build line it belongs to.
        var raws: [(text: String, line: String)]
        /// Words of the developers, tweaks and build names (not the app name), unique, for word and typo matches.
        var otherWords: [(word: String, line: String?)]
        /// UTF-8 of nameWords and otherWords, made once for the typo check.
        var nameBytes: [[UInt8]]
        var otherBytes: [[UInt8]]
        var bundleID: String         // lowercased
        var group: AppGroup
    }
    var entries: [Entry] = []

    /// Words kept per app beyond its name: a bundle ID with hundreds of different build names shouldn't make
    /// every keystroke slow or match everything.
    static let maxWordsPerApp = 96

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Letters and digits only, split at everything else: "YTKACE (1.2.2) - Bonus" -> ["ytkace", "1", "2", "2", "bonus"].
    static func words(_ folded: String) -> [String] {
        folded.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// `last`: the index before this one. Apps that are still the same keep their entries.
    static func build(_ groups: [String: AppGroup], after last: SearchIndex = SearchIndex()) -> SearchIndex {
        let known = Dictionary(last.entries.map { ($0.group.id, $0) }, uniquingKeysWith: { a, _ in a })
        return SearchIndex(entries: Array(groups.values).parallelMap { group in
            if let entry = known[group.id], entry.group == group { return entry }
            return entry(group)
        })
    }

    private static func entry(_ group: AppGroup) -> Entry {
        var rawSeen = Set<String>()
        var raws: [(text: String, line: String)] = []
        var developerSeen = Set<String>()
        var developers: [String] = []
        var wordSeen = Set<String>()
        var others: [(word: String, line: String?)] = []
        let nameFolded = fold(group.name)
        let nameWords = words(nameFolded)
        func keep(_ word: String) -> Bool {
            word.count > 1 && others.count < maxWordsPerApp && wordSeen.insert(word).inserted
        }
        for build in group.builds {
            let line = group.line(of: build)
            for text in [build.rawName] + (build.facts?.tweaks ?? []) {
                let folded = fold(text)
                guard !folded.isEmpty, rawSeen.insert(folded).inserted else { continue }
                raws.append((folded, line))
                for word in words(folded) where !nameWords.contains(word) && keep(word) { others.append((word, line)) }
            }
            let developer = fold(NameCleaner.sourceLabel(build.developer))
            if !developer.isEmpty, developerSeen.insert(developer).inserted {
                developers.append(developer)
                for word in words(developer) where keep(word) { others.append((word, nil)) }
            }
        }
        return Entry(name: nameFolded, nameWords: nameWords, developers: developers, raws: raws, otherWords: others,
                     nameBytes: nameWords.map { Array($0.utf8) }, otherBytes: others.map { Array($0.word.utf8) },
                     bundleID: group.id, group: group)
    }

    /// Tiers, best first: the name exactly, the name's start, a word in the name starting with the query, the name
    /// anywhere, every query word starting a word of the app (name, tweak, developer), a tweak or build name, a
    /// developer, the bundle ID, then near misses (one typo in 4 to 7 letters, two from 8). Apps with more builds
    /// rank higher within a tier. Stops early when the task is cancelled (a newer keystroke).
    func search(_ query: String, limit: Int) -> [SearchHit] {
        let folded = Self.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !folded.isEmpty else { return [] }
        let queryWords = Self.words(folded)
        let queryBytes = queryWords.map { Array($0.utf8) }
        var hits: [SearchHit] = []
        for (position, entry) in entries.enumerated() {
            if position & 511 == 0, Task.isCancelled { return [] }
            guard let (score, line) = Self.score(entry, query: folded, queryWords: queryWords, queryBytes: queryBytes)
            else { continue }
            hits.append(SearchHit(group: entry.group, line: line, score: score + min(entry.group.builds.count, 99)))
        }
        if Task.isCancelled { return [] }
        return hits.sorted { $0.score != $1.score ? $0.score > $1.score : ($0.group.name, $0.group.id) < ($1.group.name, $1.group.id) }
            .prefix(limit).map { $0 }
    }

    private static func score(_ entry: Entry, query: String, queryWords: [String],
                              queryBytes: [[UInt8]]) -> (Int, String?)? {
        if entry.name == query { return (1000, nil) }
        if entry.name.hasPrefix(query) { return (900, nil) }
        if entry.nameWords.contains(where: { $0.hasPrefix(query) }) { return (800, nil) }
        if entry.name.contains(query) { return (700, nil) }
        guard !queryWords.isEmpty else { return nil }
        // Every query word starts a word somewhere in the app: "youtube taurus", "spotify eevee".
        var allInName = true
        var line: String?
        var allWords = true
        for word in queryWords {
            if entry.nameWords.contains(where: { $0.hasPrefix(word) }) { continue }
            allInName = false
            if let hit = entry.otherWords.first(where: { $0.word.hasPrefix(word) }) {
                if line == nil { line = hit.line }
            } else {
                allWords = false
                break
            }
        }
        if allWords { return (allInName ? 650 : 600, nonPlain(line)) }
        if let raw = entry.raws.first(where: { $0.text.contains(query) }) { return (500, nonPlain(raw.line)) }
        if entry.developers.contains(where: { $0.contains(query) }) { return (450, nil) }
        if query.count >= 4, entry.bundleID.contains(query) { return (query.contains(".") ? 550 : 400, nil) }
        // Near misses: each query word of 4+ letters within its allowance of the start of some word.
        var fuzzyLine: String?
        var inName = true
        for (word, bytes) in zip(queryWords, queryBytes) {
            let allowance = bytes.count >= 8 ? 2 : bytes.count >= 4 ? 1 : 0
            if allowance == 0 {
                // Short words must match exactly (a prefix), or every three letters would match half the catalogue.
                if entry.nameWords.contains(where: { $0.hasPrefix(word) }) { continue }
                inName = false
                guard let hit = entry.otherWords.first(where: { $0.word.hasPrefix(word) }) else { return nil }
                if fuzzyLine == nil { fuzzyLine = hit.line }
                continue
            }
            if entry.nameBytes.contains(where: { Fuzzy.near(bytes, $0, limit: allowance) }) { continue }
            inName = false
            guard let match = entry.otherBytes.firstIndex(where: { Fuzzy.near(bytes, $0, limit: allowance) })
            else { return nil }
            if fuzzyLine == nil { fuzzyLine = entry.otherWords[match].line }
        }
        return (inName ? 300 : 200, nonPlain(fuzzyLine))
    }

    private static func nonPlain(_ line: String?) -> String? {
        guard let line, !line.isEmpty else { return nil }
        return line
    }
}

/// Typo tolerance for search: optimal string alignment distance (insert, delete, substitute, swap two
/// neighbours) between a query word and the start of a word, so "spotfy" is 1 from "spotify" and "yuotube" 1
/// from "youtube". Bytes, not Characters: folded catalogue names are almost all ASCII and this runs per keystroke.
enum Fuzzy {
    /// Within `limit` of the word's start. A cheap first-letter check skips most words before any table is
    /// built: a typo in the very first letter is rare, a swap of the first two is allowed.
    static func near(_ query: [UInt8], _ word: [UInt8], limit: Int) -> Bool {
        guard let queryFirst = query.first, let wordFirst = word.first else { return false }
        let firstFits = queryFirst == wordFirst
            || (query.count > 1 && word.count > 1 && query[1] == wordFirst && queryFirst == word[1])
        return firstFits && prefixDistance(query, word, limit: limit) <= limit
    }

    /// The smallest distance from `query` to any prefix of `word` that is at least `query.count - limit` long.
    /// Returns `limit + 1` as soon as every alignment is over the limit.
    static func prefixDistance(_ query: [UInt8], _ word: [UInt8], limit: Int) -> Int {
        let n = query.count
        let m = min(word.count, n + limit)
        guard n > 0 else { return 0 }
        if m < n - limit { return limit + 1 }
        var prev2 = [Int](repeating: 0, count: m + 1)
        var prev = Array(0...m)
        var cur = [Int](repeating: 0, count: m + 1)
        for i in 1...n {
            cur[0] = i
            var rowMin = cur[0]
            if m > 0 {
                for j in 1...m {
                    let cost = query[i - 1] == word[j - 1] ? 0 : 1
                    var v = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
                    if i > 1, j > 1, query[i - 1] == word[j - 2], query[i - 2] == word[j - 1] { v = min(v, prev2[j - 2] + 1) }
                    cur[j] = v
                    rowMin = min(rowMin, v)
                }
            }
            if rowMin > limit { return limit + 1 }
            (prev2, prev, cur) = (prev, cur, prev2)
        }
        // `prev` holds the last row: the query against every prefix of the word.
        let from = max(0, n - limit)
        guard from <= m else { return limit + 1 }
        return prev[from...m].min() ?? limit + 1
    }
}

// MARK: - Feed shapes

/// https://fastsign.dev/home.json
struct HomeFeed: Codable, Sendable {
    struct App: Codable, Sendable {
        var appId: String?
        var appURL: String?
        var name: String
        var bundleIdentifier: String
        var version: String?
        var versionDate: String?
        var developerName: String?
        var size: Int64?
        var iconURL: String?
        var downloadURL: String
        var sourceURL: String?
        var pickNote: String?
    }
    struct Trend: Codable, Sendable, Hashable {
        var appId: String
        var name: String
        var downloads: Int
    }
    var generatedAt: String?
    var apps: [App]
    var picks: [App]
    var trending: [Trend]
}

/// AltStore source format (repo.json, repo.lite.json, any third-party source). Lenient: every field optional.
struct AltSource: Decodable, Sendable {
    struct Version: Decodable, Sendable {
        var version: String?
        var date: String?
        var downloadURL: String?
        var size: FlexInt?
        var minOSVersion: String?
    }
    struct App: Decodable, Sendable {
        var name: String?
        var bundleIdentifier: String?
        var developerName: String?
        var version: String?
        var versionDate: String?
        var size: FlexInt?
        var minOSVersion: String?
        var iconURL: String?
        var downloadURL: String?
        var versions: [Version]?
    }
    var name: String?
    var iconURL: String?
    var apps: [App]?
}

/// Sizes arrive as numbers or strings depending on the repo.
struct FlexInt: Decodable, Sendable {
    var value: Int64?
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int64.self) { value = int }
        else if let double = try? container.decode(Double.self) { value = Int64(double) }
        else if let string = try? container.decode(String.self) { value = Int64(string) }
        else { value = nil }
    }
}

enum FeedParse {
    static func builds(from feed: AltSource, sourceURL: URL, fallbackSource: String?) -> [CatalogueBuild] {
        (feed.apps ?? []).compactMap { app in
            let latest = app.versions?.first
            guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty,
                  let link = latest?.downloadURL ?? app.downloadURL, let downloadURL = URL(string: link),
                  let name = app.name, !name.isEmpty else { return nil }
            let developer = app.developerName ?? ""
            return CatalogueBuild(
                rawName: name,
                bundleID: bundleID,
                developer: developer,
                version: latest?.version ?? app.version ?? "",
                date: String((latest?.date ?? app.versionDate ?? "").prefix(10)),
                size: latest?.size?.value ?? app.size?.value,
                minOS: latest?.minOSVersion ?? app.minOSVersion,
                iconURL: app.iconURL.flatMap(URL.init(string:)),
                downloadURL: downloadURL,
                sourceName: NameCleaner.sourceLabel(developer.isEmpty ? (fallbackSource ?? sourceURL.host() ?? "") : developer),
                sourceURL: sourceURL,
                appURL: nil,
                pickNote: nil)
        }
    }

    /// A FastSign feed row. Hosted builds need the newest index's hostedBase (its link token rotates).
    static func build(from row: FeedRow, hostedBase: String?) -> CatalogueBuild? {
        let link: String
        if let ipa = row.ipa { link = ipa }
        else if let hosted = row.hosted, let base = hostedBase { link = base + hosted }
        else { return nil }
        guard let downloadURL = URL(string: link), let listed = row.bundleID, !listed.isEmpty else { return nil }
        let own = row.ipaBundleID.flatMap { $0.isEmpty ? nil : $0 }
        let inspected = row.slices != nil
        let known = { (list: [String]?) in list ?? (inspected ? [] : nil) }
        let facts = BuildFacts(
            build: row.build, ipaBundleID: row.ipaBundleID, sha256: row.sha256, encrypted: row.runsEncrypted, arm64e: row.arm64e,
            inspected: inspected, injected: known(row.injected), tweaks: row.tweaks, tweakIds: row.tweakIds,
            extensions: known(row.extensions?.compactMap { $0.name ?? $0.bundleID }),
            hasWatchApp: row.watch != nil ? true : (inspected ? false : nil),
            hasAppClip: row.appClip != nil ? true : (inspected ? false : nil),
            unpacked: row.unpacked, category: row.category, deviceFamily: row.deviceFamily, capabilities: row.capabilities,
            suggestCertificateID: row.suggestCertificateID)
        let name = (row.pickName ?? row.displayName).flatMap { $0.isEmpty ? nil : $0 }
        let developer = row.dev ?? ""
        return CatalogueBuild(
            rawName: row.tweak ?? name ?? listed,
            bundleID: own ?? listed,
            developer: developer,
            version: row.version ?? "",
            date: String((row.date ?? "").prefix(10)),
            size: row.size,
            minOS: row.minOS,
            iconURL: row.icon.flatMap(URL.init(string:)),
            downloadURL: downloadURL,
            sourceName: NameCleaner.sourceLabel(developer),
            sourceURL: row.source.flatMap(URL.init(string:)),
            appURL: URL(string: "https://fastsign.dev/app/\(row.id)"),
            pickNote: row.pickNote,
            feedID: row.id,
            displayName: name,
            facts: facts,
            canonicalAppID: row.app.flatMap { $0.isEmpty ? nil : $0 },
            listedBundleID: own == nil ? nil : listed,
            note: row.desc.flatMap { $0.isEmpty ? nil : $0 },
            overview: row.overview.flatMap { $0.isEmpty ? nil : $0 })
    }

    static func build(from app: HomeFeed.App) -> CatalogueBuild? {
        guard let url = URL(string: app.downloadURL) else { return nil }
        return CatalogueBuild(
            rawName: app.name,
            bundleID: app.bundleIdentifier,
            developer: app.developerName ?? "",
            version: app.version ?? "",
            date: String((app.versionDate ?? "").prefix(10)),
            size: app.size,
            minOS: nil,
            iconURL: app.iconURL.flatMap(URL.init(string:)),
            downloadURL: url,
            sourceName: NameCleaner.sourceLabel(app.developerName ?? ""),
            sourceURL: app.sourceURL.flatMap(URL.init(string:)),
            appURL: app.appURL.flatMap(URL.init(string:)),
            pickNote: app.pickNote)
    }
}

// MARK: - Names

enum NameCleaner {
    /// "@ipavault" -> "ipavault", trims whitespace.
    static func sourceLabel(_ text: String) -> String {
        var label = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if label.hasPrefix("@") { label.removeFirst() }
        return label
    }

    /// Lower-cased letters and digits only, for comparing names.
    private static func normalised(_ text: String) -> String {
        if let plain = PlainText(text) {
            return String(decoding: plain.bytes.filter { PlainText.isLetter($0) || PlainText.isDigit($0) }, as: UTF8.self)
        }
        return text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// "DontEatMyContent, MaxTubeSections": comma-separated tweak names with no version or words between them.
    private static func isTweakList(_ text: String) -> Bool {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count >= 2, parts.allSatisfy({ part in
            !part.isEmpty && part.count <= 40 && part.rangeOfCharacter(from: .whitespaces) == nil
                && part.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "_+-$".unicodeScalars.contains($0) }
        }) else { return false }
        return parts.allSatisfy { part in
            zip(part, part.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
        }
    }

    private static let separators: [(String, StaticString)] = [(" (", " ("), (" - ", " - "), (" + ", " + "), (" | ", " | "), (" [", " [")]

    /// The app part of a raw build name: "Instagram (Sparkle 1.7.0)" -> "Instagram",
    /// "Astral Slim 0.15.1 (Discord ...)" -> "Astral Slim".
    static func base(_ raw: String) -> String {
        // Underscores are spaces in uploaders' names ("Fall_Guys_1.2"); a version glued on with a dash goes:
        // "Stremio-1.3.6", "Stremio_1.0.1-17", "App-v2.0" -> the app's name.
        var name = raw.replacingOccurrences(of: "_", with: " ")
        let plain = PlainText(name)
        if plain.map({ $0.hasVersion && $0.bytes.last.map(PlainText.isDigit) == true }) ?? true,
           let version = name.range(of: #"(?:-|\s)+v?\d+(?:\.\d+)+(?:-\d+)?$"#, options: .regularExpression),
           version.lowerBound > name.startIndex {
            name = String(name[..<version.lowerBound])
        }
        for (separator, sign) in separators where plain?.contains(sign) ?? true {
            if let found = name.range(of: separator) { name = String(name[..<found.lowerBound]) }
        }
        // Drop trailing version-like tokens ("Astral Slim 0.15.1").
        var words = name.split(separator: " ").map(String.init)
        while words.count > 1, let last = words.last, last.first?.isNumber == true { words.removeLast() }
        return words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// The app named inside brackets: "Astral 0.15.1 (Discord 359.0 TF)" -> "Discord".
    static func bracketed(_ raw: String) -> String? {
        guard let open = raw.firstIndex(of: "(") else { return nil }
        let inner = raw[raw.index(after: open)...].prefix { $0 != ")" }
        guard let word = inner.split(separator: " ").first, word.count > 2, word.first?.isLetter == true else { return nil }
        return String(word)
    }

    /// How many of a group's newest builds its name is worked out from.
    private static let mostNamed = 2_000

    /// The group's name. The feed's real name (decided server-side, a Best Pick's first) or a Best Pick's raw name
    /// wins; otherwise a heuristic over bases and bracketed names, scored by how many raw names contain each, with
    /// a bonus when a build is called exactly that.
    static func groupName(_ builds: [CatalogueBuild]) -> String {
        if let name = builds.lazy.filter({ $0.pickNote != nil }).compactMap(\.displayName).first
            ?? builds.lazy.compactMap(\.displayName).first {
            return name
        }
        if let pick = builds.first(where: { $0.pickNote != nil }) { return pick.rawName }
        // A big source can file tens of thousands of builds under one ID; the newest are plenty to go by.
        let builds = builds.prefix(mostNamed)
        // Each name once, with how many builds have it.
        var counts: [String: Int] = [:]
        for build in builds { counts[build.rawName.lowercased(), default: 0] += 1 }
        let names = counts.map { (name: $0.key, plain: PlainText($0.key), count: $0.value) }
        // In the builds' order, so a tie always goes to the newest.
        var candidates: [String] = []
        var had = Set<String>()
        for build in builds {
            for candidate in [base(build.rawName), bracketed(build.rawName) ?? ""] where !candidate.isEmpty && had.insert(candidate).inserted {
                candidates.append(candidate)
            }
        }
        func score(_ candidate: String) -> Int {
            let lower = candidate.lowercased()
            let plain = PlainText(lower)
            return names.reduce(0) { sum, name in
                if name.name == lower { return sum + 3 * name.count }
                let inside = if let plain, let text = name.plain { text.contains(plain) } else { name.name.contains(lower) }
                return inside ? sum + name.count : sum
            }
        }
        let best = candidates.count < 2 ? candidates.first : candidates.map { (name: $0, score: score($0)) }.max { a, b in
            a.score != b.score ? a.score < b.score : a.name.count > b.name.count
        }?.name
        return best ?? builds.first?.rawName ?? ""
    }

    /// What makes this build different, on one line: "Sparkle 1.7.0", "YTKACE 1.2.2", or the cleaned raw name.
    /// Rows use the cached copy (AppGroup.variant(of:)); this is the reference.
    static func variant(_ build: CatalogueBuild, groupName: String) -> String? {
        pickVariant(build) ?? label(rawName: build.rawName, groupName: groupName, source: build.sourceName)?.text
    }

    /// A Best Pick's variant: the first part of its note.
    static func pickVariant(_ build: CatalogueBuild) -> String? {
        guard let note = build.pickNote, let first = note.components(separatedBy: " · ").first, !first.isEmpty else { return nil }
        return first
    }

    /// A build's own name and version, without uploader noise: "YTKACE (1.2.2) - Bonus Tweaks (IPAVault) iOS 16+"
    /// -> YTKACE 1.2.2. nil when the build is the plain app (its own version is then the app's version).
    struct Label: Hashable, Sendable {
        var name: String
        var version: String?
        var text: String { version.map { "\(name) \($0)" } ?? name }
    }

    static func label(rawName: String, groupName: String, source: String) -> Label? {
        let group = groupName.trimmingCharacters(in: .whitespaces)
        var name = rawName.contains("_") ? rawName.replacingOccurrences(of: "_", with: " ") : rawName
        if PlainText(name) == nil { name = Rx.dashes.replace(name, with: " - ") }
        name = name.trimmingCharacters(in: .whitespaces)
        if !group.isEmpty, starts(name, with: group) {
            let rest = name.dropFirst(group.count).trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("("), rest.hasSuffix(")") {
                let inner = String(rest.dropFirst().dropLast())
                // "YouTube (DontEatMyContent, MaxTubeSections)": a plain app carrying a list of tweaks, not a
                // build name of its own.
                name = isTweakList(inner) ? group : inner          // "YouTube (YTKACE 1.2.0)"
            } else if rest.hasPrefix("- ") || name.dropFirst(group.count).hasPrefix(": ") {
                // "YouTube - YTKACE" is a tweak; "Game - Idle RPG" is the store subtitle.
                let tail = rest.drop { $0 == "-" || $0 == ":" || $0 == " " }
                let tweakish = !tail.contains(" ") || tail.contains("+") || tail.rangeOfCharacter(from: .decimalDigits) != nil
                name = tweakish ? String(tail) : group
            }
        }
        // "Twitter (NFB 7.4.1)" in the X group: an old app name in front of the tweak and its version.
        if let open = name.firstIndex(of: "("), name.hasSuffix(")"),
           name[..<open].trimmingCharacters(in: .whitespaces).split(separator: " ").count == 1,
           name[..<open].rangeOfCharacter(from: .decimalDigits) == nil {
            let inner = name[name.index(after: open)..<name.index(before: name.endIndex)]
            if inner.rangeOfCharacter(from: .decimalDigits) != nil, inner.contains(where: { $0.isLetter }),
               Rx.version.firstMatch(String(inner)).map({ !$0.before.trimmingCharacters(in: .whitespaces).isEmpty }) == true {
                name = String(inner)
            }
        }
        if !group.isEmpty { name = removing("for " + group, from: name) }
        if PlainText(name)?.hasWord(startingWith: Rx.noiseStarts) ?? true { name = Rx.noise.replace(name, with: " ") }
        if source.count > 2 { name = removing(source, from: name) }
        name = tidy(name)
        var version: String?
        if PlainText(name)?.hasVersion ?? true, let match = Rx.version.firstMatch(name) {
            // "Stremio_1.0.1-17": the -17 after the version is its build number, not part of the name.
            let after = match.after.isEmpty ? "" : Rx.stray.replace(Rx.buildTail.replace(match.after, with: ""), with: " ")
            name = tidy(match.before + " " + after)
            var text = match.group
            if PlainText(text)?.bytes.contains(where: PlainText.isLetter) ?? true {
                text = Rx.buildSuffix.replace(Rx.prerelease.replace(text, with: " $1 ").lowercased(), with: " b$1")
            }
            version = text.split(separator: " ").joined(separator: " ")
        }
        if version == nil, !group.isEmpty, isTweakList(name) { return nil }
        if name.isEmpty || normalised(name) == normalised(group) { return nil }
        return Label(name: name, version: version)
    }

    /// Every whole-word, case-insensitive occurrence of `phrase` replaced by a space.
    private static func removing(_ phrase: String, from text: String) -> String {
        if let plain = PlainText(text), let phrase = PlainText(phrase), !plain.contains(phrase) { return text }
        func isWord(_ character: Character) -> Bool { character.isLetter || character.isNumber }
        var result = text
        var searchStart = result.startIndex
        while let found = result.range(of: phrase, options: .caseInsensitive, range: searchStart..<result.endIndex) {
            let startsWord = found.lowerBound == result.startIndex || !isWord(result[result.index(before: found.lowerBound)])
            let endsWord = found.upperBound == result.endIndex || !isWord(result[found.upperBound])
            if startsWord, endsWord {
                result.replaceSubrange(found, with: " ")
                searchStart = result.startIndex
            } else {
                searchStart = found.upperBound
            }
        }
        return result
    }

    /// `phrase` begins `text`, in any case.
    private static func starts(_ text: String, with phrase: String) -> Bool {
        if let text = PlainText(text), let phrase = PlainText(phrase) { return text.bytes.starts(with: phrase.bytes) }
        return text.range(of: phrase, options: [.caseInsensitive, .anchored]) != nil
    }

    /// No brackets, no space beside a space or a separator, and no separator at either end: `tidy` has nothing to do.
    private static func isTidy(_ text: PlainText) -> Bool {
        let space = UInt8(ascii: " ")
        func isSeparator(_ byte: UInt8) -> Bool {
            byte == UInt8(ascii: "-") || byte == UInt8(ascii: "+") || byte == UInt8(ascii: "|") || byte == UInt8(ascii: ":") || byte == UInt8(ascii: ",")
        }
        guard let first = text.bytes.first, let last = text.bytes.last else { return true }
        if first == space || last == space || isSeparator(first) || isSeparator(last) { return false }
        var before: UInt8 = 0
        for byte in text.bytes {
            if byte == UInt8(ascii: "(") || byte == UInt8(ascii: ")") || (before == space && (byte == space || isSeparator(byte))) { return false }
            before = byte
        }
        return true
    }

    /// Separators and brackets left behind once noise is gone: "( - x" -> "(x", "x - )" -> "x)", "()" -> "".
    private static func tidy(_ text: String) -> String {
        if let plain = PlainText(text), isTidy(plain) { return text }
        var result = Rx.openSep.replace(text, with: "(")
        result = Rx.sepClose.replace(result, with: ")")
        result = Rx.emptyParens.replace(result, with: " ")
        result = Rx.doubleSep.replace(result, with: " ")
        result = result.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        result = Rx.edgeSep.replace(result, with: "")
        if result.filter({ $0 == "(" }).count != result.filter({ $0 == ")" }).count {
            result = result.replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " ")
                .split(separator: " ").joined(separator: " ")
        }
        if result.hasPrefix("("), result.hasSuffix(")"), result.filter({ $0 == "(" }).count == 1 {
            result = String(result.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return result
    }
}

/// Precompiled patterns for NameCleaner.label (it runs once per build when the catalogue is built).
private enum Rx {
    static let dashes = make("\\s[\u{2013}\u{2014}]\\s")
    static let noise = make("(?<!\\w)(?:" + [
        "\\+\\s*bonus tweaks", "bonus tweaks", "not patched", "patched", "cracked", "original", "only!*", "no plugins",
        "lightly tweaked",
        "downgraded to [\\d.]+", "(?:for\\s+)?ios\\s?(?:sdk\\s?)?\\d+(?:\\.\\d+)?\\+?(?:\\s+support)?", "legacy support",
        "ipavault", "mrdrvt\\d*", "drifty(?:winds)?", "spy_g", "iosdecrypted", "hazel's eeveespotify ipas", "_?cypwn",
        "-\\s*v\\d+\\.\\d+(?:\\.\\d+)?(?=\\s|\\)|$)",
    ].joined(separator: "|") + ")(?!\\w)")
    /// How the words above start.
    static let noiseStarts = (["bonus", "not p", "patched", "cracked", "original", "only", "no p", "lightly", "downg", "for", "ios",
                               "legacy", "ipavault", "mrdrvt", "drifty", "spy_g", "hazel", "_", "cypwn"] + (0...9).map { "v\($0)" })
        .map { Array($0.utf8) }
    static let version = make("(?<![\\w.])v?(\\d+(?:\\.\\d+)+(?:\\s?-?b\\d+|b|[-. ]?(?:beta|alpha|rc)(?:[ .]?\\d+)?)?)(?![\\w.])")
    /// A second version after the build's own is the base app's ("EeveeSpotify-5.8.8-9.0.26"): dropped.
    static let stray = make("-?(?<![\\w.])\\d+(?:\\.\\d+)+(?![\\w.])")
    /// A build number glued to the version: "1.0.1-17".
    static let buildTail = make("^-\\d+(?![\\w.])")
    static let prerelease = make("[-. ]?(beta|alpha|rc)[ .]?")
    static let buildSuffix = make("\\s?-?b(\\d+)$")
    static let openSep = make("\\(\\s*[-+|\u{00B7}:,\\s]*")
    static let sepClose = make("[-+|\u{00B7}:,\\s]*\\)")
    static let emptyParens = make("\\(\\s*\\)")
    static let doubleSep = make("\\s+[-+|\u{00B7},]\\s*(?=[-+|\u{00B7},])")
    static let edgeSep = make("^[\\s\\-+|\u{00B7}:,]+|[\\s\\-+|\u{00B7}:,]+$")

    static func make(_ pattern: String) -> NSRegularExpression {
        // Patterns are literals (or escaped names): a failure here is a programming error.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
}

private extension NSRegularExpression {
    func replace(_ text: String, with template: String) -> String {
        stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    /// The first match's first capture group, with the text before and after the whole match.
    func firstMatch(_ text: String) -> (group: String, before: String, after: String)? {
        guard let match = firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let whole = Range(match.range, in: text), let group = Range(match.range(at: 1), in: text) else { return nil }
        return (String(text[group]), String(text[..<whole.lowerBound]), String(text[whole.upperBound...]))
    }
}

// MARK: - Versions

/// Numeric components (1.5.9 < 1.5.14, 1.0 == 1.0.0, any length), then build number, then date.
enum VersionOrder {
    /// Digit runs with leading zeros dropped: "v2.01-beta3" -> ["2", "1", "3"].
    static func parts(_ version: String) -> [Substring] {
        version.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).map { part in
            let trimmed = part.drop { $0 == "0" }
            return trimmed.isEmpty ? Substring("0") : trimmed
        }
    }

    /// -1, 0 or 1. Missing components count as 0. No overflow: digit strings compare by length, then text.
    static func compare(_ a: String, _ b: String) -> Int {
        if a == b { return 0 }
        let partsA = parts(a), partsB = parts(b)
        for i in 0..<max(partsA.count, partsB.count) {
            let left = i < partsA.count ? partsA[i] : "0", right = i < partsB.count ? partsB[i] : "0"
            if left.count != right.count { return left.count < right.count ? -1 : 1 }
            if left != right { return left < right ? -1 : 1 }
        }
        return 0
    }

    /// Version, then build number (CFBundleVersion, when both are known), then date (yyyy-MM-dd).
    static func compare(version a: String, build aBuild: String?, date aDate: String,
                        version b: String, build bBuild: String?, date bDate: String) -> Int {
        let byVersion = compare(a, b)
        if byVersion != 0 { return byVersion }
        if let aBuild, let bBuild, !aBuild.isEmpty, !bBuild.isEmpty {
            let byBuild = compare(aBuild, bBuild)
            if byBuild != 0 { return byBuild }
        }
        if !aDate.isEmpty, !bDate.isEmpty, aDate != bDate { return aDate < bDate ? -1 : 1 }
        return 0
    }

    static func compare(_ a: CatalogueBuild, _ b: CatalogueBuild) -> Int {
        compare(version: a.version, build: a.facts?.build, date: a.date, version: b.version, build: b.facts?.build, date: b.date)
    }

    /// true when a is newer than b.
    static func newer(_ a: String, than b: String) -> Bool { compare(a, b) > 0 }
}

// MARK: - Grouping

enum Grouping {
    /// One file once: by build id, and by download link, since the feed carries other repos' builds under its own
    /// ids (a source's copy of a file the catalogue has adds nothing). Earlier builds win, so callers put the
    /// catalogue's first.
    static func groups(_ builds: [CatalogueBuild]) -> [String: AppGroup] { pass(builds).groups }

    /// The groups, with the builds each was made from: the next pass keeps every group whose builds are the same, so a
    /// change in one source doesn't work out every other app again.
    struct Pass: Sendable {
        var groups: [String: AppGroup] = [:]
        fileprivate var builds: [String: [CatalogueBuild]] = [:]
    }

    static func pass(_ builds: [CatalogueBuild], after last: Pass = Pass()) -> Pass {
        var byKey: [String: [CatalogueBuild]] = [:]
        var seen = Set<String>()
        var links = Set<String>()
        for build in builds where seen.insert(build.id).inserted && links.insert(build.downloadURL.absoluteString).inserted {
            byKey[build.groupKey, default: []].append(build)
        }
        // The most crowded first, so no core is left with a huge one at the end.
        let lists = byKey.filter { last.builds[$0.key] != $0.value }.sorted { $0.value.count > $1.value.count }
        let made = lists.parallelMap { key, list in
            let sorted = list.sorted { a, b in
                if a.date != b.date { return a.date > b.date }
                return VersionOrder.compare(a, b) > 0
            }
            let name = NameCleaner.groupName(sorted)
            return AppGroup(id: key, name: name, builds: withoutAppleIDCuts(sorted, key: key, name: name))
        }
        var groups = last.groups.filter { byKey[$0.key] != nil }
        for group in made { groups[group.id] = group }
        return Pass(groups: groups, builds: byKey)
    }

    /// Listed bundle IDs that lead to another app's group, for the builds the feed files under that app. An ID that has
    /// a group of its own keeps it.
    static func aliases(_ builds: [CatalogueBuild], groups: [String: AppGroup]) -> [String: String] {
        var out: [String: String] = [:]
        for build in builds where build.canonicalAppID != nil {
            let listed = build.listedID.lowercased()
            let target = build.groupKey
            if listed != target, groups[listed] == nil, out[listed] == nil { out[listed] = target }
        }
        return out
    }

    // FastSign signs with the person's own certificate, so builds cut down for Apple ID signers only crowd the
    // list: "no plugins" or "no extensions" editions (a free account's app ID limit), and copies with SideStore
    // bundled in. A cut is dropped only when the full build is there too, so no tweak or app disappears.
    private static let cutDown = try! NSRegularExpression(pattern: #"(?i)(?<![a-z])no[ ._-]?(?:plugins?|extensions?)(?![a-z])"#)
    private static let sideStore = try! NSRegularExpression(pattern: #"(?i)side ?store"#)

    static func withoutAppleIDCuts(_ builds: [CatalogueBuild], key: String, name: String) -> [CatalogueBuild] {
        func has(_ pattern: NSRegularExpression, _ text: String) -> Bool {
            pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        /// Neither word is in it, so there's no need to look closer. A letter in a link can also be written as its code.
        func cannotBeCut(_ text: String, link: Bool = false) -> Bool {
            guard let plain = PlainText(text) else { return false }
            return !plain.contains("plugin") && !plain.contains("extension") && !(link && plain.hasLetterCode)
        }
        let cut = Set(builds.filter {
            (!cannotBeCut($0.rawName) && has(cutDown, $0.rawName))
                || (!cannotBeCut($0.downloadURL.absoluteString, link: true) && has(cutDown, $0.downloadURL.lastPathComponent))
        }.map(\.id))
        let bundled = key.hasPrefix("com.sidestore.") ? []
            : Set(builds.filter { PlainText($0.rawName)?.contains("side") ?? true && has(sideStore, $0.rawName) }.map(\.id))
        guard !cut.isEmpty || !bundled.isEmpty else { return builds }
        func line(_ build: CatalogueBuild) -> String {
            NameCleaner.label(rawName: build.rawName, groupName: name, source: build.sourceName)?.name.lowercased() ?? ""
        }
        let full = builds.filter { !cut.contains($0.id) && !bundled.contains($0.id) }
        let fullLines = Set(full.map(line))
        let kept = builds.filter { build in
            if bundled.contains(build.id) { return full.isEmpty }
            if cut.contains(build.id) { return !fullLines.contains(line(build)) }
            return true
        }
        return kept.isEmpty ? builds : kept
    }

    /// `build` as a Get should install it (AppGroup.freshest(like:)): the same rule as the update check.
    static func current(_ build: CatalogueBuild, in groups: [String: AppGroup]) -> CatalogueBuild {
        groups[build.groupKey]?.freshest(like: build) ?? build
    }
}
