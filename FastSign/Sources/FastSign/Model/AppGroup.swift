import Foundation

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
    /// newest first. Any name counts, because the name is what can't be trusted. The ones already looked at count towards
    /// the limit, or an app with thousands of builds would have every one of them asked about, a few at a time.
    func worthLookingInside(from version: String) -> [CatalogueBuild] {
        builds.filter { $0.sourceID != nil && $0.facts == nil && Self.runsHere($0) && VersionOrder.compare($0.version, version) >= 0 }
            .sorted { Self.fresher($0, than: $1) }
            .prefix(Self.mostLookedInside)
            .filter { $0.peeked == nil }
    }

    static let mostLookedInside = 12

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
