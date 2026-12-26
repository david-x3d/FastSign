import Foundation

/// All builds of one app, newest upload first. Everything a row shows gets worked out here, once, so scrolling stays
/// smooth.
struct AppGroup: Identifiable, Hashable, Sendable {
    let id: String                 // lowercased bundle ID
    let name: String               // clean app name
    let builds: [CatalogueBuild]   // newest upload first
    let iconURL: URL?
    /// The highest version. Not the newest upload, because sources sometimes post an old version later.
    let newest: CatalogueBuild
    /// A clean name for each build. nil means it's the plain app.
    private let labels: [String: NameCleaner.Label?]
    /// The newest build of each tweak. "" is the plain app.
    private let newestOnLine: [String: CatalogueBuild]
    /// Variant text as rows show it (and as InstalledApp.variant records it) to its line.
    private let lineOfVariant: [String: String]
    /// What's really inside each build. If we haven't looked, it isn't in here.
    private let kinOf: [String: Kin]
    /// The newest build and the newest app version, for each kind and name.
    private let newestOfKin: [Kin: CatalogueBuild]
    private let newestAppOfKin: [String: [String: CatalogueBuild]]
    /// See aheadOfHome.
    private let tooNew: Set<String>
    /// The tweaks' names, the plain app first, then whichever has the most builds. Search shows them under the app.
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
            // Take the newest build that runs here. Sources keep old ones around for older iPhones.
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

    /// A newer version, not a newer date. Someone uploading the same version again doesn't make it newer.
    static func fresher(_ a: CatalogueBuild, than b: CatalogueBuild) -> Bool {
        VersionOrder.compare(version: a.version, build: a.facts?.build, date: "",
                             version: b.version, build: b.facts?.build, date: "") > 0
    }

    /// Which of two builds of the same tweak is newer. The tweak's version decides, and a real release beats a beta.
    /// "Taurus 0.60.5 beta 2" on Spotify 9.2.0 isn't newer than "Taurus 0.60.6" on 9.1.90. The app's version only
    /// matters if the tweak's is the same.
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

    /// Which tweak it is, or "" for the plain app. Doesn't matter who posted it. To people, two tweaks are two
    /// different apps.
    func line(of build: CatalogueBuild) -> String { Self.line(label(of: build)) }

    /// What a build is: its main tweaks and its name. If `what` is the same, it's the same thing.
    private struct Kin: Hashable, Sendable {
        var tweak: String
        var line: String
        /// No tweak inside, or a file that several forks use. Then the name is all we have.
        var what: String { tweak.isEmpty || tweak.contains("file:") ? tweak + "\u{1F}" + line : tweak }
    }

    /// The newest build of the same thing. The same name comes first. A build with another name only counts if its app
    /// is newer than all of ours, because you can't compare the versions of two different names.
    private func newer(_ kin: Kin, sameName: (CatalogueBuild) -> Bool, otherName: (CatalogueBuild) -> Bool) -> CatalogueBuild? {
        if let same = newestOfKin[kin], sameName(same) { return same }
        let names = newestAppOfKin[kin.what] ?? [:]
        guard let other = names.filter({ $0.key != kin.line }).map(\.value).max(by: { a, b in
            Self.fresher(b, than: a) || (!Self.fresher(a, than: b) && a.id > b.id)
        }) else { return nil }
        if let own = names[kin.line], !Self.fresher(other, than: own) { return nil }
        return otherName(other) ? other : nil
    }

    /// Builds with a tweak in a newer app than the tweak was made for. People do that all the time and often it doesn't
    /// work. You can still pick them, we just don't suggest them. If the tweak's own source has gone quiet, this stops
    /// counting.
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

    /// What Get installs when you tap `build` somewhere: the newest one of the same thing. Lists often point at an
    /// upload that's a version behind. If we haven't looked inside, go by the name.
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

    /// What Get installs from a row. The Best Pick's tweak if there is one, otherwise the newest.
    var rowBuild: CatalogueBuild { builds.first(where: { $0.pickNote != nil }).map(freshest(like:)) ?? newest }

    /// What an installed copy is. Newer records remember what was inside. For older ones, look at the build they came
    /// from.
    private func kin(ofInstalled version: String, variant: String?, tweak: String?) -> Kin? {
        let line = line(ofVariant: variant)
        if let tweak { return Kin(tweak: tweak, line: line) }
        let named = builds.filter { self.line(of: $0) == line }
        let same = named.first { $0.version == version && kinOf[$0.id] != nil && self.variant(of: $0) == variant }
        if let same { return kinOf[same.id] }
        let kinds = Set(named.compactMap { kinOf[$0.id] })
        return kinds.count == 1 ? kinds.first : nil
    }

    /// Is there an update? Only the newest build of the same thing counts. With a tweak it's the tweak's version that
    /// matters, so a newer Taurus is an update even if Spotify's the same.
    ///
    /// Some hosts don't let us look inside. Then we go by the name, but only if there's nothing better, and we say so.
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

    /// This isn't another version of what you have. It has other tweaks in it, or a tweak that isn't ready for this
    /// app. So don't call it an update.
    func isSomethingElse(_ build: CatalogueBuild, than version: String, variant: String?, tweak: String?) -> Bool {
        if tooNew.contains(build.id), VersionOrder.newer(build.version, than: version) { return true }
        guard let this = kinOf[build.id], let installed = kin(ofInstalled: version, variant: variant, tweak: tweak) else { return false }
        return this.tweak != installed.tweak
    }

    /// The newest build of what's installed, even if it's not newer than what you have.
    func counterpart(of version: String, variant: String?, tweak: String?) -> CatalogueBuild? {
        kin(ofInstalled: version, variant: variant, tweak: tweak).flatMap { newestOfKin[$0] } ?? newest(onLine: line(ofVariant: variant))
    }

    /// Builds that might be an update, if we only knew what's inside. The name could be wrong, so all of them count.
    /// Ones we've looked at already count towards the limit, or an app with thousands of builds would never stop.
    func worthLookingInside(from version: String) -> [CatalogueBuild] {
        builds.filter { $0.sourceID != nil && $0.facts == nil && Self.runsHere($0) && VersionOrder.compare($0.version, version) >= 0 }
            .sorted { Self.fresher($0, than: $1) }
            .prefix(Self.mostLookedInside)
            .filter { $0.peeked == nil }
    }

    static let mostLookedInside = 12

    /// The app's real icon. Apple's own first, then ours, then the source's, and stock images last. If there are
    /// several, take whichever most builds have.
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

    /// One row for every different build. If there are several of the same, take the one with the newest app.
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

    /// Same as NameCleaner.variant, but remembered.
    func variant(of build: CatalogueBuild) -> String? {
        if let pick = NameCleaner.pickVariant(build) { return pick }
        if let cached = labels[Self.variantKey(build)] { return cached?.text }
        return NameCleaner.label(rawName: build.rawName, groupName: name, source: build.sourceName)?.text
    }
}
