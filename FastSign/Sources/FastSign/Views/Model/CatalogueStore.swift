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

    init() {
        sources = Disk.load([SourceRecord].self, "sources.json") ?? []
    }

    // MARK: Lookup

    func group(for bundleID: String) -> AppGroup? { groups[bundleID.lowercased()] }

    func displayName(for bundleID: String, fallback: String) -> String {
        groups[bundleID.lowercased()]?.name ?? fallback
    }

    func variant(of build: CatalogueBuild) -> String? {
        NameCleaner.variant(build, groupName: group(for: build.bundleID)?.name ?? NameCleaner.base(build.rawName))
    }

    /// Fill gaps a home-feed build has (min iOS) from the full catalogue.
    func enriched(_ build: CatalogueBuild) -> CatalogueBuild {
        guard build.minOS == nil, let g = group(for: build.bundleID),
              let match = g.builds.first(where: { $0.id == build.id }) else { return build }
        var b = build
        b.minOS = match.minOS
        return b
    }

    func search(_ query: String, limit: Int = 60) -> [AppGroup] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var scored: [(Int, AppGroup)] = []
        for g in groups.values {
            var score = 0
            if g.name.range(of: q, options: opts.union(.anchored)) != nil { score = 300 }
            else if g.name.range(of: q, options: opts) != nil { score = 200 }
            else if g.builds.contains(where: { $0.rawName.range(of: q, options: opts) != nil }) { score = 100 }
            guard score > 0 else { continue }
            scored.append((score + min(g.builds.count, 99), g))
        }
        return scored.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1.name < $1.1.name }.prefix(limit).map(\.1)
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
            phase = .ready
            regroup()
        case .builds(let builds, let complete):
            fastSignBuilds = builds
            fullyLoaded = complete && !builds.isEmpty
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
            if let cached = Disk.loadData("repo.json", in: .caches) {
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
                Disk.saveData(data, "repo.json", in: .caches)
                regroup()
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

    @ObservationIgnored private var regroupGeneration = 0

    /// Grouping ~20,000 builds runs off the main thread; the newest request wins.
    private func regroup() {
        regroupGeneration += 1
        let generation = regroupGeneration
        // Home builds first so picks keep their pick note when deduplicated by download URL.
        var combined = picks + latest + fastSignBuilds
        for (_, list) in sourceBuilds { combined += list }
        let all = combined
        let names = storeNames
        let fastSign = fastSignBuilds
        let trends = home?.trending ?? []
        let preset = feedTrending
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Self.compute(all: all, storeNames: names, fastSign: fastSign, trends: trends, presetTrending: preset)
            }.value
            guard generation == regroupGeneration else { return }
            groups = result.groups
            buildCount = result.buildCount
            trending = result.trending
        }
    }

    private struct Computed: Sendable {
        var groups: [String: AppGroup]
        var buildCount: Int
        var trending: [TrendingItem]
    }

    nonisolated private static func compute(all: [CatalogueBuild], storeNames: [String: String],
                                            fastSign: [CatalogueBuild], trends: [HomeFeed.Trend],
                                            presetTrending: [TrendingItem]?) -> Computed {
        var g = Grouping.groups(all)
        for (key, value) in g {
            if let name = storeNames[key], !name.isEmpty, value.builds.allSatisfy({ $0.pickNote == nil && $0.displayName == nil }) {
                g[key]?.name = name
            }
        }
        if let presetTrending {
            return Computed(groups: g, buildCount: g.values.reduce(0) { $0 + $1.builds.count }, trending: presetTrending)
        }
        var byName: [String: CatalogueBuild] = [:]
        for b in fastSign where byName[b.rawName] == nil { byName[b.rawName] = b }
        // Trending lists only appId, name and downloads: resolve each by its exact raw name in the catalogue.
        let trending = trends.enumerated().map { i, t in TrendingItem(rank: i + 1, trend: t, build: byName[t.name]) }
        return Computed(groups: g, buildCount: g.values.reduce(0) { $0 + $1.builds.count }, trending: trending)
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
            if let data = try? await Net.get(s.url), let feed = try? JSONDecoder().decode(AltSource.self, from: data) {
                sourceBuilds[s.id] = FeedParse.builds(from: feed, sourceURL: s.url, fallbackSource: feed.name)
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
        guard let feed = try? JSONDecoder().decode(AltSource.self, from: data), let apps = feed.apps, !apps.isEmpty else {
            throw SourceError.notASource
        }
        let record = SourceRecord(url: url, name: feed.name ?? url.host() ?? url.absoluteString,
                                  iconURL: feed.iconURL.flatMap(URL.init(string:)), appCount: apps.count, addedAt: .now)
        sources.append(record)
        sourceBuilds[record.id] = FeedParse.builds(from: feed, sourceURL: url, fallbackSource: feed.name)
        Disk.save(sources, "sources.json")
        regroup()
        return record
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
        guard let data = try? Data(contentsOf: url(name, in: place)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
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
