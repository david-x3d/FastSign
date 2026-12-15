import Foundation
import Observation

/// FastSign's public catalogue files (checked live on 2026-12-15). The store (Feed/FeedClient.swift)
/// replaces them; these stay as the fallback while the feed is missing, refusing or unreachable.
enum FastSignFeeds {
    static let home = URL(string: "https://fastsign.dev/home.json")!          // picks, trending, latest (~30 KB)
    static let repoLite = URL(string: "https://fastsign.dev/repo.lite.json")! // AltStore format, newest 1,000 builds
    static let repoFull = URL(string: "https://fastsign.dev/repo.json")!      // AltStore format, every build (~5.8 MB gz)
    static let site = URL(string: "https://fastsign.dev")!
    static let sourceName = "FastSign"
}

struct TrendingItem: Identifiable, Hashable, Sendable {
    var id: String { trend.appId }
    var rank: Int
    var trend: HomeFeed.Trend
    var build: CatalogueBuild?

    /// The same app with `build` moved to the newest build on its line, so the row, its app page and its Get
    /// never offer the version behind (the trending row is whichever upload got this week's downloads).
    func resolved(in groups: [String: AppGroup]) -> TrendingItem {
        var item = self
        item.build = build.map { Grouping.current($0, in: groups) }
        return item
    }
}

/// A user-added AltStore-format source.
struct SourceRecord: Codable, Hashable, Identifiable, Sendable {
    var id: String { url.absoluteString }
    var url: URL
    var name: String
    var iconURL: URL?
    var appCount: Int
    var addedAt: Date
}

/// The catalogue: FastSign's app feed (or, as a fallback, its public home feed and repo) plus every user source,
/// grouped by bundle ID.
@MainActor
@Observable
final class CatalogueStore {
    enum Phase: Equatable { case idle, loading, ready, failed(String) }

    private(set) var phase: Phase = .idle
    private(set) var home: HomeFeed?
    private(set) var picks: [CatalogueBuild] = []
    private(set) var latest: [CatalogueBuild] = []
    private(set) var trending: [TrendingItem] = []
    /// The feed's categories, each with its apps ranked by how many builds they have. Empty without the feed.
    private(set) var categories: [CategoryShelf] = []
    private(set) var groups: [String: AppGroup] = [:]
    private(set) var buildCount = 0
    private(set) var fullyLoaded = false
    private(set) var sources: [SourceRecord] = []
    /// The store is what's showing (false = the plain files).
    private(set) var usingFeed = false
    private(set) var feedIndex: FeedIndex?
    /// A line the user can act on ("Update FastSign ..."), else nil.
    private(set) var feedNotice: String?

    /// Browse has something to show.
    var hasBrowse: Bool { home != nil || feedIndex != nil }

    @ObservationIgnored private var fastSignBuilds: [CatalogueBuild] = []
    @ObservationIgnored private var sourceBuilds: [String: [CatalogueBuild]] = [:]
    @ObservationIgnored private var storeNames: [String: String] = Disk.load([String: String].self, "app-names.json", in: .caches) ?? [:]
    @ObservationIgnored private var lookedUp = Set<String>()
    @ObservationIgnored private let feed = FeedClient()
    @ObservationIgnored private var feedTrending: [TrendingItem]?
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var searchIndex = SearchIndex()

    init() {
        sources = Disk.load([SourceRecord].self, "sources.json") ?? []
    }

    // MARK: Lookup

    func group(for bundleID: String) -> AppGroup? { groups[bundleID.lowercased()] }

    /// The fallback is only worked out when the app has no group yet.
    func displayName(for bundleID: String, fallback: @autoclosure () -> String) -> String {
        groups[bundleID.lowercased()]?.name ?? fallback()
    }

    /// The app's best icon (AppGroup.bestIcon), so every row and card shows the same real artwork.
    func iconURL(for build: CatalogueBuild) -> URL? {
        group(for: build.bundleID)?.iconURL ?? build.iconURL
    }

    /// Cached per group when the catalogue is built (see AppGroup.variants).
    func variant(of build: CatalogueBuild) -> String? {
        if let g = group(for: build.bundleID) { return g.variant(of: build) }
        return NameCleaner.variant(build, groupName: NameCleaner.base(build.rawName))
    }

    /// The build a Get installs when a row or card names `build` (AppGroup.freshest(like:)): never a version
    /// behind what the update check would offer.
    func current(_ build: CatalogueBuild) -> CatalogueBuild { Grouping.current(build, in: groups) }

    /// Fill gaps a home-feed build has (min iOS) from the full catalogue.
    func enriched(_ build: CatalogueBuild) -> CatalogueBuild {
        guard build.minOS == nil, let g = group(for: build.bundleID),
              let match = g.builds.first(where: { $0.id == build.id }) else { return build }
        var b = build
        b.minOS = match.minOS
        return b
    }

    /// Matching runs off the main actor on the prebuilt index. Cancelling the calling task (a newer keystroke)
    /// stops the scan; the caller should drop the result when cancelled.
    func search(_ query: String, limit: Int = 60) async -> [AppGroup] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let index = searchIndex
        let task = Task.detached(priority: .userInitiated) { index.search(query, limit: limit) }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    // MARK: Loading

    func load(force: Bool = false) async {
        if inFlight { return }
        if phase == .ready && !force { return }
        inFlight = true
        defer { inFlight = false }
        if !hasBrowse { phase = .loading }

        if let feed {
            // Cache first: the last good index and catalogue paint before any request.
            if feedIndex == nil {
                await feed.restore { event in await self.handle(event) }
            }
            do {
                try await feed.refresh(force: force) { event in await self.handle(event) }
                feedNotice = nil
            } catch {
                feedNotice = error.notice
            }
            if usingFeed {
                phase = .ready
                if fastSignBuilds.isEmpty {
                    // Browse came from the feed but the catalogue didn't: search the public repo meanwhile.
                    await loadPublicRepos()
                } else {
                    await loadUserSources()
                }
                return
            }
        }
        await loadPublic(force: force)
    }

    /// Foreground check: cheap (If-None-Match, throttled in FeedClient), and only when the feed is in use.
    func revalidate() async {
        guard usingFeed, !inFlight, let feed else { return }
        inFlight = true
        defer { inFlight = false }
        do {
            try await feed.refresh(force: false) { event in await self.handle(event) }
            feedNotice = nil
        } catch {
            feedNotice = error.notice
        }
    }

    private func handle(_ event: FeedClient.Event) {
        switch event {
        case .index(let index):
            feedIndex = index
            usingFeed = true
            home = nil
            let base = index.hostedBase
            picks = (index.picks ?? []).compactMap { FeedParse.build(from: $0, hostedBase: base) }
            latest = (index.newest ?? []).compactMap { FeedParse.build(from: $0, hostedBase: base) }
            feedTrending = (index.trending ?? []).enumerated().compactMap { i, row in
                guard let b = FeedParse.build(from: row, hostedBase: base) else { return nil }
                return TrendingItem(rank: i + 1, trend: .init(appId: row.id, name: b.rawName, downloads: row.downloads ?? 0), build: b)
            }
            if phase != .ready { phase = .ready }
            regroup()
        case .builds(let builds, let complete):
            fastSignBuilds = builds
            // Streaming sends many of these: only notify observers when the flag really changes.
            let full = complete && !builds.isEmpty
            if fullyLoaded != full { fullyLoaded = full }
            regroup()
        }
    }

    /// The public files (home.json, repo.lite.json, repo.json): the app works before the feed is deployed.
    private func loadPublic(force: Bool) async {

        // 1. Cached copies first, so Browse paints instantly on later launches.
        if !force, home == nil {
            if let cached = Disk.loadData("home.json", in: .caches), let feed = try? JSONDecoder().decode(HomeFeed.self, from: cached) {
                apply(home: feed)
            }
            if let cached = await Task.detached(priority: .utility, operation: { Disk.loadData("repo.json", in: .caches) }).value {
                let builds = await Self.decodeRepo(cached, sourceURL: FastSignFeeds.repoFull, fallback: FastSignFeeds.sourceName)
                if !builds.isEmpty { fastSignBuilds = builds; fullyLoaded = true; regroup() }
            }
        }

        // 2. Home feed (small).
        do {
            let data = try await Net.get(FastSignFeeds.home)
            let feed = try JSONDecoder().decode(HomeFeed.self, from: data)
            Disk.saveData(data, "home.json", in: .caches)
            apply(home: feed)
        } catch {
            if home == nil {
                phase = .failed(feedNotice ?? "Couldn't reach fastsign.dev. Check your connection and try again.")
                return
            }
        }
        phase = .ready
        await loadPublicRepos()
        await resolveStoreNames()
    }

    /// Lite repo for grouping, then the full repo for search and every build.
    private func loadPublicRepos() async {
        if !fullyLoaded, let data = try? await Net.get(FastSignFeeds.repoLite) {
            let builds = await Self.decodeRepo(data, sourceURL: FastSignFeeds.repoLite, fallback: FastSignFeeds.sourceName)
            if !builds.isEmpty { fastSignBuilds = builds; regroup() }
        }
        await loadUserSources()
        if let data = try? await Net.get(FastSignFeeds.repoFull, timeout: 120) {
            let builds = await Self.decodeRepo(data, sourceURL: FastSignFeeds.repoFull, fallback: FastSignFeeds.sourceName)
            if !builds.isEmpty {
                fastSignBuilds = builds
                fullyLoaded = true
                regroup()
                Task.detached(priority: .utility) { Disk.saveData(data, "repo.json", in: .caches) }
            }
        }
    }

    private func apply(home feed: HomeFeed) {
        home = feed
        picks = feed.picks.compactMap(FeedParse.build(from:))
        latest = feed.apps.compactMap(FeedParse.build(from:))
        regroup()
    }

    nonisolated private static func decodeRepo(_ data: Data, sourceURL: URL, fallback: String?) async -> [CatalogueBuild] {
        await Task.detached(priority: .utility) {
            guard let feed = try? JSONDecoder().decode(AltSource.self, from: data) else { return [] }
            return FeedParse.builds(from: feed, sourceURL: sourceURL, fallbackSource: fallback)
        }.value
    }

    @ObservationIgnored private var regrouping = false
    @ObservationIgnored private var regroupAgain = false

    /// Grouping ~20,000 builds (plus names, variants and the search index) runs off the main actor. One pass
    /// at a time: requests that arrive meanwhile collapse into one more pass with the newest inputs. Each pass
    /// lands on the main actor in a single update, never row by row.
    private func regroup() {
        if regrouping { regroupAgain = true; return }
        regrouping = true
        Task {
            repeat {
                regroupAgain = false
                // Arrays are copy-on-write: capturing them here is free; concatenation happens off the main actor.
                let input = RegroupInput(picks: picks, latest: latest, fastSign: fastSignBuilds,
                                         sources: Array(sourceBuilds.values), storeNames: storeNames,
                                         trends: home?.trending ?? [], presetTrending: feedTrending,
                                         categoryLabels: usingFeed ? (feedIndex?.categories ?? []) : [])
                let result = await Task.detached(priority: .userInitiated) { Self.compute(input) }.value
                publish(result)
            } while regroupAgain
            regrouping = false
        }
    }

    private func publish(_ result: Computed) {
        searchIndex = result.searchIndex
        groups = result.groups
        if buildCount != result.buildCount { buildCount = result.buildCount }
        if trending != result.trending { trending = result.trending }
        if categories != result.categories { categories = result.categories }
    }

    private struct RegroupInput: Sendable {
        var picks: [CatalogueBuild]
        var latest: [CatalogueBuild]
        var fastSign: [CatalogueBuild]
        var sources: [[CatalogueBuild]]
        var storeNames: [String: String]
        var trends: [HomeFeed.Trend]
        var presetTrending: [TrendingItem]?
        var categoryLabels: [[String]]
    }

    private struct Computed: Sendable {
        var groups: [String: AppGroup]
        var buildCount: Int
        var trending: [TrendingItem]
        var searchIndex: SearchIndex
        var categories: [CategoryShelf] = []
    }

    nonisolated private static func compute(_ input: RegroupInput) -> Computed {
        // Home builds first so picks keep their pick note when deduplicated by download URL.
        var all = input.picks + input.latest + input.fastSign
        for list in input.sources { all += list }
        var g = Grouping.groups(all)
        for (key, value) in g {
            if let name = input.storeNames[key], !name.isEmpty, value.builds.allSatisfy({ $0.pickNote == nil && $0.displayName == nil }) {
                g[key] = AppGroup(id: key, name: name, builds: value.builds)
            }
        }
        let count = g.values.reduce(0) { $0 + $1.builds.count }
        let index = SearchIndex.build(g)
        let shelves = CategoryShelf.shelves(labels: input.categoryLabels, groups: g)
        // Trending names the upload that got the downloads, which can be a version behind (TrendingItem.resolved).
        if let presetTrending = input.presetTrending {
            return Computed(groups: g, buildCount: count, trending: presetTrending.map { $0.resolved(in: g) },
                            searchIndex: index, categories: shelves)
        }
        let fastSign = input.fastSign
        let trends = input.trends
        var byName: [String: CatalogueBuild] = [:]
        for b in fastSign where byName[b.rawName] == nil { byName[b.rawName] = b }
        // Trending lists only appId, name and downloads: resolve each by its exact raw name in the catalogue.
        let trending = trends.enumerated().map { i, t in TrendingItem(rank: i + 1, trend: t, build: byName[t.name]).resolved(in: g) }
        return Computed(groups: g, buildCount: count, trending: trending, searchIndex: index, categories: shelves)
    }

    static let appleNameLookup = false

    /// Clean names from Apple's public lookup, batched, for the apps people actually see on Browse.
    /// Sends only catalogue bundle IDs (never anything about this device or what's installed).
    private func resolveStoreNames() async {
        // Off: real names will come from the FastSign app feed, so the phone never calls Apple.
        guard Self.appleNameLookup else { return }
        var wanted: [String] = []
        var bundleFor: [String: String] = [:]
        let visible = picks + latest + trending.compactMap(\.build)
        for b in visible { wanted.append(b.groupKey); bundleFor[b.groupKey] = b.bundleID }
        for g in groups.values.sorted(by: { $0.builds.count > $1.builds.count }).prefix(150) {
            wanted.append(g.id); bundleFor[g.id] = g.newest.bundleID
        }
        var seen = Set<String>()
        let todo = wanted.filter { storeNames[$0] == nil && !lookedUp.contains($0) && seen.insert($0).inserted }
        guard !todo.isEmpty else { return }
        for chunk in stride(from: 0, to: todo.count, by: 50).map({ Array(todo[$0..<min($0 + 50, todo.count)]) }) {
            chunk.forEach { lookedUp.insert($0) }
            let ids = chunk.compactMap { bundleFor[$0] }.joined(separator: ",")
            guard var c = URLComponents(string: "https://itunes.apple.com/lookup") else { continue }
            c.queryItems = [.init(name: "bundleId", value: ids), .init(name: "entity", value: "software")]
            guard let url = c.url, let data = try? await Net.get(url),
                  let res = try? JSONDecoder().decode(ITunesLookup.self, from: data) else { continue }
            for r in res.results {
                let name = NameCleaner.storeName(r.trackName)
                if !name.isEmpty { storeNames[r.bundleId.lowercased()] = name }
            }
        }
        Disk.save(storeNames, "app-names.json", in: .caches)
        regroup()
    }

    private struct ITunesLookup: Decodable {
        struct R: Decodable { var bundleId: String; var trackName: String }
        var results: [R]
    }

    // MARK: Sources

    func loadUserSources() async {
        for s in sources {
            if let data = try? await Net.get(s.url), let parsed = await Self.decodeSource(data, sourceURL: s.url) {
                sourceBuilds[s.id] = parsed.builds
            }
        }
        regroup()
    }

    enum SourceError: LocalizedError {
        case invalidURL, notASource, duplicate
        var errorDescription: String? {
            switch self {
            case .invalidURL: "That isn't a web address."
            case .notASource: "That address doesn't serve an app source."
            case .duplicate: "You already have this source."
            }
        }
    }

    @discardableResult
    func addSource(_ text: String) async throws -> SourceRecord {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains("://") { t = "https://" + t }
        guard let url = URL(string: t), url.scheme == "https" || url.scheme == "http", url.host() != nil else {
            throw SourceError.invalidURL
        }
        if url.host() == "fastsign.dev" || sources.contains(where: { $0.url == url }) { throw SourceError.duplicate }
        let data = try await Net.get(url)
        guard let parsed = await Self.decodeSource(data, sourceURL: url), parsed.appCount > 0 else {
            throw SourceError.notASource
        }
        let record = SourceRecord(url: url, name: parsed.name ?? url.host() ?? url.absoluteString,
                                  iconURL: parsed.iconURL, appCount: parsed.appCount, addedAt: .now)
        sources.append(record)
        sourceBuilds[record.id] = parsed.builds
        Disk.save(sources, "sources.json")
        regroup()
        return record
    }

    private struct ParsedSource: Sendable {
        var name: String?
        var iconURL: URL?
        var appCount: Int
        var builds: [CatalogueBuild]
    }

    /// A user source's JSON can be megabytes: decode and parse it off the main actor.
    nonisolated private static func decodeSource(_ data: Data, sourceURL: URL) async -> ParsedSource? {
        await Task.detached(priority: .utility) {
            guard let feed = try? JSONDecoder().decode(AltSource.self, from: data) else { return nil }
            return ParsedSource(name: feed.name, iconURL: feed.iconURL.flatMap(URL.init(string:)), appCount: feed.apps?.count ?? 0,
                                builds: FeedParse.builds(from: feed, sourceURL: sourceURL, fallbackSource: feed.name))
        }.value
    }

    func removeSource(_ record: SourceRecord) {
        sources.removeAll { $0.id == record.id }
        sourceBuilds[record.id] = nil
        Disk.save(sources, "sources.json")
        regroup()
    }

    var fastSignAppCount: Int {
        Set(fastSignBuilds.map(\.groupKey)).count
    }
}

// MARK: - Small helpers

enum Net {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.requestCachePolicy = .reloadRevalidatingCacheData
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    static func get(_ url: URL, timeout: TimeInterval = 30) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

/// Codable JSON in Documents (records) or Caches (feeds). No SwiftData: its macros don't build here.
enum Disk {
    enum Place { case documents, caches }

    static func url(_ name: String, in place: Place) -> URL {
        let dir = place == .documents ? URL.documentsDirectory : URL.cachesDirectory
        return dir.appending(path: name)
    }

    static func load<T: Decodable>(_ type: T.Type, _ name: String, in place: Place = .documents) -> T? {
        let u = url(name, in: place)
        guard let data = try? Data(contentsOf: u) else { return nil }
        if let v = try? JSONDecoder().decode(T.self, from: data) { return v }
        LibraryStorage.quarantine(u)   // E10: set aside, so the next save can't destroy it
        return nil
    }

    /// E10: a list keeps every record that still decodes; the original is kept aside when any were dropped.
    static func loadList<T: Decodable>(_ type: T.Type, _ name: String, in place: Place = .documents) -> [T]? {
        let u = url(name, in: place)
        guard let data = try? Data(contentsOf: u) else { return nil }
        if let v = try? JSONDecoder().decode([T].self, from: data) { return v }
        guard let partial = LibraryStorage.decodeList(T.self, from: data) else {
            LibraryStorage.quarantine(u)
            return nil
        }
        LibraryStorage.quarantine(u, keepOriginal: true)
        return partial.items
    }

    static func save<T: Encodable>(_ value: T, _ name: String, in place: Place = .documents) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url(name, in: place), options: .atomic)
    }

    static func loadData(_ name: String, in place: Place) -> Data? {
        try? Data(contentsOf: url(name, in: place))
    }

    static func saveData(_ data: Data, _ name: String, in place: Place) {
        try? data.write(to: url(name, in: place), options: .atomic)
    }
}
