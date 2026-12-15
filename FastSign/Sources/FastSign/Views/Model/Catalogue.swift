import Foundation

/// One downloadable build from any source (FastSign catalogue or an AltStore-format repo).
struct CatalogueBuild: Codable, Hashable, Identifiable, Sendable {
    /// The feed's stable build id when known, else the download URL (hosted feed links rotate daily).
    var id: String { feedID ?? downloadURL.absoluteString }
    var rawName: String
    var bundleID: String
    var developer: String
    var version: String
    var date: String              // yyyy-MM-dd when known
    var size: Int64?
    var minOS: String?
    var iconURL: URL?
    var downloadURL: URL
    var sourceName: String        // repo label shown to people ("TubeVault")
    var sourceURL: URL?
    var appURL: URL?              // fastsign.dev/app/<id> when known
    var pickNote: String?
    // FastSign app feed only.
    var feedID: String?
    var displayName: String?      // the app's real name, decided server-side
    var facts: BuildFacts?        // from the IPA itself, before download
    /// The user-added source this build came from (SourceRecord.id); nil for FastSign's own catalogue.
    var sourceID: String? = nil

    var groupKey: String { bundleID.lowercased() }

    /// Pre-flight input from feed facts, so checks run before the download. nil until the server has looked
    /// inside the IPA. The engine inspects the real file again after download.
    var inspection: AppInspection? {
        guard let f = facts, let encrypted = f.encrypted else { return nil }
        return AppInspection(name: displayName ?? rawName, bundleID: f.ipaBundleID ?? bundleID, version: version,
                             build: f.build ?? "", minimumOS: minOS ?? "", sizeBytes: f.unpacked ?? size ?? 0,
                             encrypted: encrypted, injectedLibraries: f.injected ?? [],
                             extensions: f.extensions ?? [], iconPNG: nil)
    }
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
    var extensions: [String]?     // appex names
    var hasWatchApp: Bool?
    var hasAppClip: Bool?
    var unpacked: Int64?
    var category: String?
    var deviceFamily: [Int]?
    var capabilities: [String]?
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
    /// Build lines as people name them, the plain app ("") first, then by how many builds each line has:
    /// "Taurus", "Chroma". Search shows them as one row's quiet second line, never as rows of their own.
    let lineNames: [(line: String, name: String)]

    init(id: String, name: String, builds: [CatalogueBuild]) {
        self.id = id
        self.name = name
        self.builds = builds
        iconURL = Self.bestIcon(builds)
        var l: [String: NameCleaner.Label?] = [:]
        l.reserveCapacity(builds.count)
        var top: [String: CatalogueBuild] = [:]
        var topAny: [String: CatalogueBuild] = [:]   // ignoring whether this device can run it
        var lines: [String: String] = [:]
        var named: [String: (name: String, count: Int)] = [:]
        var best: CatalogueBuild?
        var bestAny = builds[0]
        for b in builds {
            let key = Self.variantKey(b)
            if l[key] == nil { l[key] = .some(NameCleaner.label(rawName: b.rawName, groupName: name, source: b.sourceName)) }
            let label = l[key] ?? nil
            let line = Self.line(label)
            named[line, default: (label?.name ?? "", 0)].count += 1
            if topAny[line].map({ Self.fresher(b, than: $0) }) ?? true { topAny[line] = b }
            if Self.fresher(b, than: bestAny) { bestAny = b }
            // Get takes the newest build this device can run: repos keep older builds for older iOS on the same line.
            if Self.runsHere(b) {
                if top[line].map({ Self.fresher(b, than: $0) }) ?? true { top[line] = b }
                if best.map({ Self.fresher(b, than: $0) }) ?? true { best = b }
            }
            if let text = label?.text, lines[text] == nil { lines[text] = line }
            if let pick = NameCleaner.pickVariant(b), lines[pick] == nil { lines[pick] = line }
        }
        labels = l
        newestOnLine = topAny.merging(top) { _, runnable in runnable }
        lineOfVariant = lines
        newest = best ?? bestAny
        lineNames = named.map { (line: $0.key, name: $0.value.name, count: $0.value.count) }
            .sorted { a, b in
                if a.line.isEmpty != b.line.isEmpty { return a.line.isEmpty }
                return a.count != b.count ? a.count > b.count : a.name < b.name
            }
            .map { (line: $0.line, name: $0.name) }
    }

    static func == (a: AppGroup, b: AppGroup) -> Bool { a.id == b.id && a.builds == b.builds && a.name == b.name }
    func hash(into h: inout Hasher) { h.combine(id); h.combine(builds.count) }

    /// The newest build on one line ("" = the plain app), from any source.
    func newest(onLine line: String) -> CatalogueBuild? { newestOnLine[line] }

    /// The line an installed copy is on, from its recorded variant text (InstalledApp.variant).
    func line(ofVariant variant: String?) -> String {
        guard let v = variant else { return "" }
        return lineOfVariant[v] ?? Self.line(NameCleaner.label(rawName: v, groupName: "", source: ""))
    }

    // MARK: Which build a Get installs

    /// Strictly newer app version (then build number). Dates never decide: a re-upload of the same version is
    /// not newer, so a Best Pick isn't swapped for someone else's copy of the same build.
    static func fresher(_ a: CatalogueBuild, than b: CatalogueBuild) -> Bool {
        VersionOrder.compare(version: a.version, build: a.facts?.build, date: "",
                             version: b.version, build: b.facts?.build, date: "") > 0
    }

    /// This device's iOS, as "major.minor.patch". Tests may set it.
    nonisolated(unsafe) static var deviceOS: String = {
        #if os(iOS)
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        #else
        return "99"   // Linux checks: the kernel's version isn't an iOS version
        #endif
    }()

    /// No stated minimum, or one this device meets.
    static func runsHere(_ b: CatalogueBuild) -> Bool {
        guard let m = b.minOS?.trimmingCharacters(in: .whitespaces), !m.isEmpty else { return true }
        return !VersionOrder.newer(m, than: deviceOS)
    }

    private static func line(_ label: NameCleaner.Label?) -> String { label?.name.lowercased() ?? "" }

    /// The build's line: the plain app (""), or a tweak by name ("taurus"), whatever source posted it.
    /// Different lines are different apps to people, so nothing here crosses one.
    func line(of build: CatalogueBuild) -> String {
        Self.line(labels[Self.variantKey(build)] ?? NameCleaner.label(rawName: build.rawName, groupName: name, source: build.sourceName))
    }

    /// The build a Get installs when a list, card or link points at `build`: the newest build on the same line
    /// from any source, or `build` itself when nothing newer exists. Trending, picks and Latest name a specific
    /// upload, which can be a version behind by the time it's shown (WQ Files 0.9.71 vs 0.9.72, 2026-12-15).
    func freshest(like build: CatalogueBuild) -> CatalogueBuild {
        guard let top = newestOnLine[line(of: build)], Self.fresher(top, than: build) else { return build }
        return top
    }

    /// The build Get installs from a list row: the Best Pick's line when the group has one, else the newest.
    var rowBuild: CatalogueBuild { builds.first(where: { $0.pickNote != nil }).map(freshest(like:)) ?? newest }

    /// The update check: the newest build on the installed copy's line when it's newer than `version`. Only
    /// when that line has left the catalogue altogether does the newest build overall stand in.
    func update(from version: String, variant: String?) -> CatalogueBuild? {
        let line = line(ofVariant: variant)
        let candidate = newestOnLine[line] ?? newest
        return VersionOrder.newer(candidate.version, than: version) ? candidate : nil
    }

    /// The app's real icon, not whatever a repo pasted in: Apple's own artwork (512 px) first, then FastSign's
    /// channel icons, then repo icons, and stock-image sites last. Within a tier, the URL most builds use.
    static func bestIcon(_ builds: [CatalogueBuild]) -> URL? {
        var counts: [URL: Int] = [:]
        for b in builds { if let u = b.iconURL { counts[u, default: 0] += 1 } }
        return counts.min { a, b in
            let ta = iconTier(a.key), tb = iconTier(b.key)
            return ta != tb ? ta < tb : (a.value != b.value ? a.value > b.value : a.key.absoluteString < b.key.absoluteString)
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
        func key(_ b: CatalogueBuild) -> String { (variant(of: b) ?? "").lowercased() }
        let skip = current.map(key)
        var best: [String: CatalogueBuild] = [:]
        var order: [String] = []
        for b in builds {
            let k = key(b)
            if k == skip { continue }
            if let have = best[k] {
                if VersionOrder.compare(b, have) > 0 { best[k] = b }
            } else {
                best[k] = b
                order.append(k)
            }
        }
        return order.compactMap { best[$0] }
    }

    /// The cleaned variant depends only on the raw name and source (plus the group name).
    static func variantKey(_ b: CatalogueBuild) -> String { b.rawName + "\u{1F}" + b.sourceName }

    /// Same answer as NameCleaner.variant(build, groupName: name), from the cache when the build is known.
    func variant(of build: CatalogueBuild) -> String? {
        if let pick = NameCleaner.pickVariant(build) { return pick }
        if let cached = labels[Self.variantKey(build)] { return cached?.text }
        return NameCleaner.cleanVariant(rawName: build.rawName, source: build.sourceName, groupName: name)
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

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Letters and digits only, split at everything else: "YTKACE (1.2.2) - Bonus" -> ["ytkace", "1", "2", "2", "bonus"].
    static func words(_ folded: String) -> [String] {
        folded.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    static func build(_ groups: [String: AppGroup]) -> SearchIndex {
        var out: [Entry] = []
        out.reserveCapacity(groups.count)
        for g in groups.values {
            var seen = Set<String>()
            var raws: [(text: String, line: String)] = []
            var devSeen = Set<String>()
            var devs: [String] = []
            var wordSeen = Set<String>()
            var others: [(word: String, line: String?)] = []
            let nameFolded = fold(g.name)
            let nameWords = words(nameFolded)
            for b in g.builds {
                let line = g.line(of: b)
                for text in [b.rawName] + (b.facts?.tweaks ?? []) {
                    let f = fold(text)
                    guard !f.isEmpty, seen.insert(f).inserted else { continue }
                    raws.append((f, line))
                    // Cap the words per app: a bundle ID with hundreds of different build names (com.karbinstoree)
                    // shouldn't make every keystroke slow or match everything.
                    for w in words(f) where w.count > 1 && others.count < 96 && !nameWords.contains(w) && wordSeen.insert(w).inserted {
                        others.append((w, line))
                    }
                }
                let d = fold(NameCleaner.sourceLabel(b.developer))
                if !d.isEmpty, devSeen.insert(d).inserted {
                    devs.append(d)
                    for w in words(d) where w.count > 1 && others.count < 96 && wordSeen.insert(w).inserted { others.append((w, nil)) }
                }
            }
            out.append(Entry(name: nameFolded, nameWords: nameWords, developers: devs, raws: raws, otherWords: others,
                             nameBytes: nameWords.map { Array($0.utf8) }, otherBytes: others.map { Array($0.word.utf8) },
                             bundleID: g.id, group: g))
        }
        return SearchIndex(entries: out)
    }

    /// Tiers, best first: the name exactly, the name's start, a word in the name starting with the query, the name
    /// anywhere, every query word starting a word of the app (name, tweak, developer), a tweak or build name, a
    /// developer, the bundle ID, then near misses (one typo in 4 to 7 letters, two from 8). Apps with more builds
    /// rank higher within a tier. Stops early when the task is cancelled (a newer keystroke).
    func search(_ query: String, limit: Int) -> [SearchHit] {
        let q = Self.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return [] }
        let qWords = Self.words(q)
        let qBytes = qWords.map { Array($0.utf8) }
        var hits: [SearchHit] = []
        for (i, e) in entries.enumerated() {
            if i & 511 == 0, Task.isCancelled { return [] }
            guard let (score, line) = Self.score(e, q: q, qWords: qWords, qBytes: qBytes) else { continue }
            hits.append(SearchHit(group: e.group, line: line, score: score + min(e.group.builds.count, 99)))
        }
        if Task.isCancelled { return [] }
        return hits.sorted { $0.score != $1.score ? $0.score > $1.score : $0.group.name < $1.group.name }
            .prefix(limit).map { $0 }
    }

    private static func score(_ e: Entry, q: String, qWords: [String], qBytes: [[UInt8]]) -> (Int, String?)? {
        if e.name == q { return (1000, nil) }
        if e.name.hasPrefix(q) { return (900, nil) }
        if e.nameWords.contains(where: { $0.hasPrefix(q) }) { return (800, nil) }
        if e.name.contains(q) { return (700, nil) }
        guard !qWords.isEmpty else { return nil }
        // Every query word starts a word somewhere in the app: "youtube taurus", "spotify eevee".
        var allInName = true
        var line: String?
        var allWords = true
        for w in qWords {
            if e.nameWords.contains(where: { $0.hasPrefix(w) }) { continue }
            allInName = false
            if let hit = e.otherWords.first(where: { $0.word.hasPrefix(w) }) {
                if line == nil { line = hit.line }
            } else {
                allWords = false
                break
            }
        }
        if allWords { return (allInName ? 650 : 600, nonPlain(line)) }
        if let raw = e.raws.first(where: { $0.text.contains(q) }) { return (500, nonPlain(raw.line)) }
        if e.developers.contains(where: { $0.contains(q) }) { return (450, nil) }
        if q.count >= 4, e.bundleID.contains(q) { return (q.contains(".") ? 550 : 400, nil) }
        // Near misses: each query word of 4+ letters within its allowance of the start of some word.
        var fuzzyLine: String?
        var inName = true
        for (w, bytes) in zip(qWords, qBytes) {
            let allowance = bytes.count >= 8 ? 2 : bytes.count >= 4 ? 1 : 0
            if allowance == 0 {
                // Short words must match exactly (a prefix), or every three letters would match half the catalogue.
                if e.nameWords.contains(where: { $0.hasPrefix(w) }) { continue }
                inName = false
                guard let hit = e.otherWords.first(where: { $0.word.hasPrefix(w) }) else { return nil }
                if fuzzyLine == nil { fuzzyLine = hit.line }
                continue
            }
            if e.nameBytes.contains(where: { Fuzzy.near(bytes, $0, limit: allowance) }) { continue }
            inName = false
            guard let k = e.otherBytes.firstIndex(where: { Fuzzy.near(bytes, $0, limit: allowance) }) else { return nil }
            if fuzzyLine == nil { fuzzyLine = e.otherWords[k].line }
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
        guard let q0 = query.first, let w0 = word.first else { return false }
        let firstFits = q0 == w0 || (query.count > 1 && word.count > 1 && query[1] == w0 && q0 == word[1])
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

// MARK: - Feed shapes (as served by fastsign.dev on 2026-12-15)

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
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Int64.self) { value = v }
        else if let d = try? c.decode(Double.self) { value = Int64(d) }
        else if let s = try? c.decode(String.self) { value = Int64(s) }
        else { value = nil }
    }
}

enum FeedParse {
    static func builds(from feed: AltSource, sourceURL: URL, fallbackSource: String?) -> [CatalogueBuild] {
        (feed.apps ?? []).compactMap { app in
            let latest = app.versions?.first
            guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty,
                  let dl = latest?.downloadURL ?? app.downloadURL, let downloadURL = URL(string: dl),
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
        guard let downloadURL = URL(string: link), let bundleID = row.bundleID, !bundleID.isEmpty else { return nil }
        let inspected = row.slices != nil
        let known = { (list: [String]?) in list ?? (inspected ? [] : nil) }
        let facts = BuildFacts(
            build: row.build, ipaBundleID: row.ipaBundleID, sha256: row.sha256, encrypted: row.encrypted, arm64e: row.arm64e,
            inspected: inspected, injected: known(row.injected), tweaks: row.tweaks,
            extensions: known(row.extensions?.compactMap { $0.name ?? $0.bundleID }),
            hasWatchApp: row.watch != nil ? true : (inspected ? false : nil),
            hasAppClip: row.appClip != nil ? true : (inspected ? false : nil),
            unpacked: row.unpacked, category: row.category, deviceFamily: row.deviceFamily, capabilities: row.capabilities)
        let name = (row.pickName ?? row.displayName).flatMap { $0.isEmpty ? nil : $0 }
        let developer = row.dev ?? ""
        return CatalogueBuild(
            rawName: row.tweak ?? name ?? bundleID,
            bundleID: bundleID,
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
            facts: facts)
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
    static func sourceLabel(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("@") { t.removeFirst() }
        return t
    }

    private static func norm(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Strip a trailing " - <source>" (and a " - Patched" right after it) only when it duplicates the source.
    static func stripSourceSuffix(_ raw: String, source: String) -> String {
        var parts = raw.components(separatedBy: " - ")
        guard parts.count > 1 else { return raw }
        let src = norm(source)
        if parts.count > 2, norm(parts[parts.count - 1]) == "patched", norm(parts[parts.count - 2]) == src {
            parts.removeLast(2)
        } else if norm(parts[parts.count - 1]) == src {
            parts.removeLast()
        }
        return parts.joined(separator: " - ")
    }

    /// The app part of a raw build name: "Instagram (Sparkle 1.7.0)" -> "Instagram",
    /// "Astral Slim 0.15.1 (Discord ...)" -> "Astral Slim".
    static func base(_ raw: String) -> String {
        // Underscores are spaces in uploaders' names ("Fall_Guys_1.2"); a version glued on with a dash goes:
        // "Stremio-1.3.6", "Stremio_1.0.1-17", "App-v2.0" -> the app's name.
        var s = raw.replacingOccurrences(of: "_", with: " ")
        if let r = s.range(of: #"(?:-|\s)+v?\d+(?:\.\d+)+(?:-\d+)?$"#, options: .regularExpression), r.lowerBound > s.startIndex {
            s = String(s[..<r.lowerBound])
        }
        for sep in [" (", " - ", " + ", " | ", " ["] {
            if let r = s.range(of: sep) { s = String(s[..<r.lowerBound]) }
        }
        // Drop trailing version-like tokens ("Astral Slim 0.15.1").
        var words = s.split(separator: " ").map(String.init)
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

    /// Heuristic clean group name, used until (or unless) Apple's lookup gives the real one.
    /// Candidates are bases and bracketed names; score = builds whose raw name contains it, plus a bonus when
    /// a build is called exactly that. A Best Pick's name always wins.
    static func groupName(_ builds: [CatalogueBuild]) -> String {
        // The feed's real name (a Best Pick's first), decided server-side.
        if let pick = builds.first(where: { $0.pickNote != nil && $0.displayName != nil }) { return pick.displayName! }
        if let named = builds.first(where: { $0.displayName != nil }) { return named.displayName! }
        if let pick = builds.first(where: { $0.pickNote != nil }) { return pick.rawName }
        let names = builds.map { $0.rawName.lowercased() }
        var candidates = Set<String>()
        for b in builds {
            candidates.insert(base(b.rawName))
            if let inner = bracketed(b.rawName) { candidates.insert(inner) }
        }
        func score(_ c: String) -> Int {
            let l = c.lowercased()
            return names.reduce(0) { $0 + ($1 == l ? 3 : ($1.contains(l) ? 1 : 0)) }
        }
        let best = candidates.filter { !$0.isEmpty }.max { a, b in
            let sa = score(a), sb = score(b)
            return sa != sb ? sa < sb : a.count > b.count
        }
        return best ?? builds.first?.rawName ?? ""
    }

    /// Apple's store name trimmed to the app name: "Discord - Talk, Play, Hang Out" -> "Discord".
    static func storeName(_ trackName: String) -> String {
        var s = trackName
        for sep in [" - ", " \u{2013} ", " \u{2014} ", ": ", " | ", " \u{00B7} "] {
            if let r = s.range(of: sep) { s = String(s[..<r.lowerBound]) }
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// What makes this build different, on one line: "Sparkle 1.7.0", "YTKACE 1.2.2", or the cleaned raw name.
    /// Rows use the cached copy on AppGroup (CatalogueStore.variant(of:)); this is the reference.
    static func variant(_ build: CatalogueBuild, groupName: String) -> String? {
        pickVariant(build) ?? cleanVariant(rawName: build.rawName, source: build.sourceName, groupName: groupName)
    }

    /// A Best Pick's variant: the first part of its note.
    static func pickVariant(_ build: CatalogueBuild) -> String? {
        guard let note = build.pickNote, let first = note.components(separatedBy: " · ").first, !first.isEmpty else { return nil }
        return first
    }

    static func cleanVariant(rawName: String, source: String, groupName: String) -> String? {
        label(rawName: rawName, groupName: groupName, source: source)?.text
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
        var s = Rx.dashes.replace(rawName.replacingOccurrences(of: "_", with: " "), with: " - ")
            .trimmingCharacters(in: .whitespaces)
        if !group.isEmpty, s.range(of: group, options: [.caseInsensitive, .anchored]) != nil {
            let rest = s.dropFirst(group.count).trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("("), rest.hasSuffix(")") {
                s = String(rest.dropFirst().dropLast())          // "YouTube (YTKACE 1.2.0)"
            } else if rest.hasPrefix("- ") || s.dropFirst(group.count).hasPrefix(": ") {
                // "YouTube - YTKACE" is a tweak; "Game - Idle RPG" is the store subtitle.
                let tail = rest.drop { $0 == "-" || $0 == ":" || $0 == " " }
                let tweakish = !tail.contains(" ") || tail.contains("+") || tail.rangeOfCharacter(from: .decimalDigits) != nil
                s = tweakish ? String(tail) : group
            }
        }
        // "Twitter (NFB 7.4.1)" in the X group: an old app name in front of the tweak and its version.
        if let open = s.firstIndex(of: "("), s.hasSuffix(")"), s[..<open].trimmingCharacters(in: .whitespaces).split(separator: " ").count == 1,
           s[..<open].rangeOfCharacter(from: .decimalDigits) == nil {
            let inner = s[s.index(after: open)..<s.index(before: s.endIndex)]
            if inner.rangeOfCharacter(from: .decimalDigits) != nil, inner.contains(where: { $0.isLetter }),
               Rx.version.firstMatch(String(inner)).map({ !$0.before.trimmingCharacters(in: .whitespaces).isEmpty }) == true {
                s = String(inner)
            }
        }
        if !group.isEmpty { s = removing("for " + group, from: s) }
        s = Rx.noise.replace(s, with: " ")
        if source.count > 2 { s = removing(source, from: s) }
        s = tidy(s)
        var version: String?
        if let m = Rx.version.firstMatch(s) {
            var v = m.group
            // "Stremio_1.0.1-17": the -17 after the version is its build number, not part of the name.
            s = tidy(m.before + " " + Rx.stray.replace(Rx.buildTail.replace(m.after, with: ""), with: " "))
            v = Rx.prerelease.replace(v, with: " $1 ").lowercased()
            v = Rx.buildSuffix.replace(v, with: " b$1")
            version = v.split(separator: " ").joined(separator: " ")
        }
        if s.isEmpty || norm(s) == norm(group) { return nil }
        return Label(name: s, version: version)
    }

    /// Every whole-word, case-insensitive occurrence of `phrase` replaced by a space.
    private static func removing(_ phrase: String, from text: String) -> String {
        var s = text
        var from = s.startIndex
        while let r = s.range(of: phrase, options: .caseInsensitive, range: from..<s.endIndex) {
            let before = r.lowerBound == s.startIndex || !(s[s.index(before: r.lowerBound)].isLetter || s[s.index(before: r.lowerBound)].isNumber)
            let after = r.upperBound == s.endIndex || !(s[r.upperBound].isLetter || s[r.upperBound].isNumber)
            if before, after {
                s.replaceSubrange(r, with: " ")
                from = s.startIndex
            } else {
                from = r.upperBound
            }
        }
        return s
    }

    /// Separators and brackets left behind once noise is gone: "( - x" -> "(x", "x - )" -> "x)", "()" -> "".
    private static func tidy(_ text: String) -> String {
        var s = Rx.openSep.replace(text, with: "(")
        s = Rx.sepClose.replace(s, with: ")")
        s = Rx.emptyParens.replace(s, with: " ")
        s = Rx.doubleSep.replace(s, with: " ")
        s = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        s = Rx.edgeSep.replace(s, with: "")
        if s.filter({ $0 == "(" }).count != s.filter({ $0 == ")" }).count {
            s = s.replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " ")
                .split(separator: " ").joined(separator: " ")
        }
        if s.hasPrefix("("), s.hasSuffix(")"), s.filter({ $0 == "(" }).count == 1 {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return s
    }
}

/// Precompiled patterns for NameCleaner.label (it runs once per build when the catalogue is built).
private enum Rx {
    static let dashes = make("\\s[\u{2013}\u{2014}]\\s")
    static let noise = make("(?<!\\w)(?:" + [
        "\\+\\s*bonus tweaks", "bonus tweaks", "not patched", "patched", "cracked", "original", "only!*", "no plugins",
        "downgraded to [\\d.]+", "(?:for\\s+)?ios\\s?(?:sdk\\s?)?\\d+(?:\\.\\d+)?\\+?(?:\\s+support)?", "legacy support",
        "ipavault", "mrdrvt\\d*", "drifty(?:winds)?", "spy_g", "iosdecrypted", "hazel's eeveespotify ipas", "_?cypwn",
        "-\\s*v\\d+\\.\\d+(?:\\.\\d+)?(?=\\s|\\)|$)",
    ].joined(separator: "|") + ")(?!\\w)")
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
    func replace(_ s: String, with template: String) -> String {
        stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    func firstGroup(_ s: String) -> String? {
        guard let m = firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    func firstMatch(_ s: String) -> (group: String, before: String, after: String)? {
        guard let m = firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let whole = Range(m.range, in: s), let g = Range(m.range(at: 1), in: s) else { return nil }
        return (String(s[g]), String(s[..<whole.lowerBound]), String(s[whole.upperBound...]))
    }
}

// MARK: - Versions

/// E9: numeric components (1.5.9 < 1.5.14, 1.0 == 1.0.0, any length), then build number, then date.
enum VersionOrder {
    /// Digit runs with leading zeros dropped: "v2.01-beta3" -> ["2", "1", "3"].
    static func parts(_ v: String) -> [Substring] {
        v.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).map { p in
            let t = p.drop { $0 == "0" }
            return t.isEmpty ? Substring("0") : t
        }
    }

    /// -1, 0 or 1. Missing components count as 0. No overflow: digit strings compare by length, then text.
    static func compare(_ a: String, _ b: String) -> Int {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : "0", r = i < y.count ? y[i] : "0"
            if l.count != r.count { return l.count < r.count ? -1 : 1 }
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    /// Version, then build number (CFBundleVersion, when both are known), then date (yyyy-MM-dd).
    static func compare(version a: String, build ab: String?, date ad: String,
                        version b: String, build bb: String?, date bd: String) -> Int {
        let v = compare(a, b)
        if v != 0 { return v }
        if let ab, let bb, !ab.isEmpty, !bb.isEmpty {
            let c = compare(ab, bb)
            if c != 0 { return c }
        }
        if !ad.isEmpty, !bd.isEmpty, ad != bd { return ad < bd ? -1 : 1 }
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
    static func groups(_ builds: [CatalogueBuild]) -> [String: AppGroup] {
        var byKey: [String: [CatalogueBuild]] = [:]
        var seen = Set<String>()
        var links = Set<String>()
        for b in builds where seen.insert(b.id).inserted && links.insert(b.downloadURL.absoluteString).inserted {
            byKey[b.groupKey, default: []].append(b)
        }
        var out: [String: AppGroup] = [:]
        out.reserveCapacity(byKey.count)
        for (key, list) in byKey {
            let sorted = list.sorted { l, r in
                if l.date != r.date { return l.date > r.date }
                return VersionOrder.compare(l, r) > 0
            }
            out[key] = AppGroup(id: key, name: NameCleaner.groupName(sorted), builds: sorted)
        }
        return out
    }

    /// `build` as a Get should install it (AppGroup.freshest(like:)): the same rule as the update check.
    static func current(_ build: CatalogueBuild, in groups: [String: AppGroup]) -> CatalogueBuild {
        groups[build.groupKey]?.freshest(like: build) ?? build
    }
}
