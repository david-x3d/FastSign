import Foundation
import Observation

/// FastSign's public catalogue files, which stand in for the feed (Feed/CatalogueFeed.swift) while it's refusing or
/// unreachable.
enum FastSignFeeds {
    static let home = URL(string: "https://fastsign.dev/home.json")!          // picks, trending, latest (~30 KB)
    static let repoLite = URL(string: "https://fastsign.dev/repo.lite.json")! // AltStore format, newest 1,000 builds
    static let repoFull = URL(string: "https://fastsign.dev/repo.json")!      // AltStore format, every build (~5.8 MB gz)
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
    /// Lower-cased listed bundle ID -> lower-cased canonical group key for folded builds.
    @ObservationIgnored private var aliasGroupKey: [String: String] = [:]
    private(set) var buildCount = 0
    private(set) var fullyLoaded = false
    /// Observed mirror of `!fastSignBuilds.isEmpty` so Latest wakes up on the first streamed chunk even if `latest` is empty.
    private(set) var hasFastSignBuilds = false
    /// `groups` are built from the complete catalogue and every source. Grouping runs off the main actor, so this follows
    /// `fullyLoaded` by a moment; until then groups may hold only the index's builds.
    private(set) var groupsComplete = false
    /// The category shelves and their covers are real: from the whole catalogue, or from the last launch's
    /// snapshot while the cached catalogue is still decoding (about a second).
    private(set) var shelvesReady = false
    /// User-added AltStore sources (CatalogueStore+Sources.swift), in the order they were added.
    var sources: [SourceRecord] = []
    /// Apps each source lists that FastSign left out, by SourceRecord.id.
    var sourceSkipped: [String: [SkippedApp]] = [:]
    /// Sources being fetched right now, by SourceRecord.id.
    var refreshingSources: Set<String> = []
    /// The store is what's showing (false = the plain files).
    private(set) var usingFeed = false
    private(set) var feedIndex: FeedIndex?
    /// What each app is, from the app list, by group key.
    private(set) var appLines: [String: FeedAppLine] = [:]
    /// A line the user can act on ("Update FastSign ..."), else nil.
    private(set) var feedNotice: String?

    /// Discover has something to show.
    var hasBrowse: Bool { home != nil || feedIndex != nil }

    @ObservationIgnored private var fastSignBuilds: [CatalogueBuild] = [] {
        didSet {
            let nonEmpty = !fastSignBuilds.isEmpty
            if hasFastSignBuilds != nonEmpty { hasFastSignBuilds = nonEmpty }
        }
    }
    /// Every build each source lists, by SourceRecord.id: all of them join the catalogue.
    @ObservationIgnored var sourceBuilds: [String: [CatalogueBuild]] = [:]
    /// What each source's page lists: one build per app and build line (ParsedSource.rows).
    @ObservationIgnored var sourceRows: [String: [CatalogueBuild]] = [:]
    /// Those rows as its screens show them, kept up with the whole catalogue by each regroup.
    @ObservationIgnored var sourcePages: [String: SourcePage] = [:]
    /// Bumped whenever sourcePages changes: the pages aren't observed (they're large), so screens listing a source's
    /// apps read this to redraw when a source's last good copy finishes loading after they first drew.
    var sourceRowsVersion = 0
    /// Where FastSign's own catalogue gets its builds, as SourceLink.key.
    @ObservationIgnored private(set) var gatheredSources: Set<String> = []
    /// Reading the sources' last good copies, once per launch.
    @ObservationIgnored var restoring: Task<Void, Never>?
    /// Every source's last good copy has been read, so an app that isn't in the groups isn't on its way either.
    @ObservationIgnored var sourcesRead = false
    /// What was found inside files the user's sources list, by peekKey (lookInside).
    @ObservationIgnored var peeked: [String: PeekedFiles] = Disk.load([String: PeekedFiles].self, "peeked.json", in: .caches) ?? [:]
    /// Files that couldn't be reached: asked about again the next time FastSign opens.
    @ObservationIgnored var peekLater: Set<String> = []
    @ObservationIgnored var lookingInside = false
    /// Library's apps, from AppModel.
    @ObservationIgnored var installedApps: () -> [InstalledApp] = { [] }
    /// A DEBUG lens's fake sources are showing: nothing is fetched or written to disk.
    @ObservationIgnored var sourcesFixture = false
    @ObservationIgnored private let feed = OfficialFeed.make()
    @ObservationIgnored private var feedTrending: [TrendingItem]?
    @ObservationIgnored private var inFlight = false
    /// The feed's last check got an answer.
    @ObservationIgnored private var feedAnswered = true
    @ObservationIgnored private var searchIndex = SearchIndex()
    /// The last regroup, which the next one starts from.
    @ObservationIgnored private var lastPass = Grouping.Pass()
    /// The last launch's first screen, until the whole catalogue is grouped (DiscoverSnapshot).
    @ObservationIgnored private var snapshot: DiscoverSnapshot?

    /// Reading the snapshot starts with the app, alongside everything else load() does first.
    @ObservationIgnored private var snapshotRead: Task<DiscoverSnapshot?, Never>? = Task { await DiscoverSnapshot.restore() }

    init() {
        sources = Disk.load([SourceRecord].self, "sources.json") ?? []
        sourcesRead = sources.isEmpty
    }

    // MARK: Lookup

    func group(for bundleID: String) -> AppGroup? {
        let key = bundleID.lowercased()
        return groups[key] ?? aliasGroupKey[key].flatMap { groups[$0] }
    }

    /// The app a Library record's updates come from (InstalledApp.group).
    func group(for app: InstalledApp) -> AppGroup? { app.group { group(for: $0) } }

    /// The fallback is only worked out when the app has no group yet.
    func displayName(for bundleID: String, fallback: @autoclosure () -> String) -> String {
        group(for: bundleID)?.name ?? fallback()
    }

    /// The app's best icon (AppGroup.bestIcon), so every row and card shows the same real artwork.
    func iconURL(for build: CatalogueBuild) -> URL? {
        group(for: build.groupKey)?.iconURL ?? build.iconURL
    }

    /// Cached per group when the catalogue is built (AppGroup.variant(of:)).
    func variant(of build: CatalogueBuild) -> String? {
        if let group = group(for: build.groupKey) { return group.variant(of: build) }
        return NameCleaner.variant(build, groupName: NameCleaner.base(build.rawName))
    }

    /// The build a Get installs when a row or card names `build` (AppGroup.freshest(like:)): never a version
    /// behind what the update check would offer.
    func current(_ build: CatalogueBuild) -> CatalogueBuild { Grouping.current(build, in: groups) }

    /// Fill gaps a home-feed build has (min iOS) from the full catalogue.
    func enriched(_ build: CatalogueBuild) -> CatalogueBuild {
        guard build.minOS == nil, let group = group(for: build.groupKey),
              let match = group.builds.first(where: { $0.id == build.id }) else { return build }
        var filled = build
        filled.minOS = match.minOS
        return filled
    }

    /// Matching runs off the main actor on the prebuilt index. Cancelling the calling task (a newer keystroke)
    /// stops the scan; the caller should drop the result when cancelled.
    func search(_ query: String, limit: Int = 60) async -> [SearchHit] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let index = searchIndex
        let task = Task.detached(priority: .userInitiated) { index.search(query, limit: limit) }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    // MARK: Loading

    /// `quietly`: trying again by itself, so what the page says stays until there's something better.
    func load(force: Bool = false, quietly: Bool = false) async {
        if inFlight { return }
        if phase == .ready && !force { return }
        inFlight = true
        defer { inFlight = false }
        if !hasBrowse && !quietly { phase = .loading }
        LaunchTiming.mark("load")
        if let read = snapshotRead {
            snapshotRead = nil
            if !fullyLoaded, let saved = await read.value {
                snapshot = saved
                LaunchTiming.mark("snapshot \(saved.builds.count)")
                regroup()
            }
        }
        // The last good copy of every user source joins in as soon as it's read, without holding up the rest.
        Task { await restoreSources() }

        guard let feed else {
            // No store in this build: the sources are the whole catalogue.
            phase = .ready
            fullyLoaded = true
            await restoreSources()
            regroup()       // even with none, so that Search knows there's nothing more to come
            return await refreshSources()
        }
        // Cache first: the last good index and catalogue paint before any request.
        if feedIndex == nil {
            LaunchTiming.mark("restore")
            await feed.restore { event in await self.handle(event) }
        }
        await ask(feed, force: force)
        guard usingFeed else { return await loadPublic(force: force) }
        phase = .ready
        if fastSignBuilds.isEmpty {
            // Discover came from the feed but the catalogue didn't: search the public repo meanwhile.
            await loadPublicRepos()
        } else {
            await loadUserSources()
        }
    }

    enum RefreshResult: Equatable {
        case upToDate
        case added(Int)       // builds that weren't in the catalogue before
        case failed
    }

    /// Pull to refresh. The spinner waits for the feed's index only: one small request that already says whether
    /// anything changed and by how many builds. The catalogue download (a daily delta, rarely the whole file) and
    /// every source carry on afterwards, and new apps stream in as they land.
    func pullToRefresh() async -> RefreshResult {
        let started = ContinuousClock.now
        Task { await refreshSources(force: true) }
        let result: RefreshResult
        if usingFeed, let feed {
            for _ in 0..<50 where inFlight { try? await Task.sleep(for: .milliseconds(100)) }
            let before = feedIndex?.count
            let answer = await firstAnswer(feed)
            switch answer {
            case .index(let index):
                let added = before.map { index.count - $0 } ?? 0
                result = added > 0 ? .added(added) : .upToDate
            case .finished(let failed):
                result = failed ? .failed : .upToDate
            }
        } else {
            // The public fallback files have no index to ask first.
            await load(force: true)
            if case .failed = phase { result = .failed } else { result = .upToDate }
        }
        // Never quicker than a beat, so it reads as a check rather than a flicker.
        let spent = ContinuousClock.now - started
        if spent < .milliseconds(400) { try? await Task.sleep(for: .milliseconds(400) - spent) }
        return result
    }

    private enum FirstAnswer { case index(FeedIndex), finished(failed: Bool) }

    /// Runs a forced feed refresh to the end, but answers as soon as a new index arrives (or the refresh ends
    /// without one: unchanged, or failed).
    private func firstAnswer(_ feed: any CatalogueFeed) async -> FirstAnswer {
        await withCheckedContinuation { (continuation: CheckedContinuation<FirstAnswer, Never>) in
            let once = Once(continuation)
            Task {
                inFlight = true
                var failed = false
                do {
                    try await feed.refresh(force: true) { event in
                        await self.handle(event)
                        if case .index(let index) = event { await once.resume(.index(index)) }
                    }
                    feedNotice = nil
                } catch {
                    feedNotice = (error as? FeedFailure)?.notice
                    failed = true
                }
                inFlight = false
                once.resume(.finished(failed: failed))
            }
        }
    }

    /// Resumes a continuation the first time only.
    @MainActor private final class Once {
        private var continuation: CheckedContinuation<FirstAnswer, Never>?
        init(_ continuation: CheckedContinuation<FirstAnswer, Never>) { self.continuation = continuation }
        func resume(_ answer: FirstAnswer) {
            continuation?.resume(returning: answer)
            continuation = nil
        }
    }

    /// Brings everything up to date: the feed and every source that hasn't answered lately. Cheap when nothing changed
    /// (If-None-Match, throttled by the feed). False when something couldn't be reached (CatalogueKeeper tries again
    /// sooner).
    func revalidate() async -> Bool {
        while inFlight, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        if phase != .ready {
            var failed = false
            if case .failed = phase { failed = true }
            await load(quietly: failed)
        } else {
            async let sources: Void = refreshSources()
            // Also while the public files stand in for a feed that didn't answer: the feed takes over once it does.
            if let feed, !inFlight {
                inFlight = true
                await ask(feed, force: false)
                inFlight = false
            }
            await sources
        }
        let silent = sources.filter { $0.problem != nil }.count
        FSLog.engine.notice("catalogue checked: feed \(self.feedAnswered ? "answered" : "silent", privacy: .public), \(self.sources.count - silent) of \(self.sources.count) sources did")
        return phase == .ready && feedAnswered && silent == 0
    }

    private func ask(_ feed: any CatalogueFeed, force: Bool) async {
        do {
            try await feed.refresh(force: force) { event in await self.handle(event) }
            feedNotice = nil
            feedAnswered = true
        } catch {
            feedNotice = error.notice
            feedAnswered = false
        }
    }

    /// Waits until everything fetched has been grouped (and the next launch's first screen is on its way to disk).
    func settled() async {
        while regrouping, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func handle(_ event: FeedEvent) {
        switch event {
        case .index(let index):
            LaunchTiming.mark("index")
            feedIndex = index
            usingFeed = true
            home = nil
            let base = index.hostedBase
            picks = (index.picks ?? []).compactMap { FeedParse.build(from: $0, hostedBase: base) }
            latest = (index.newest ?? []).compactMap { FeedParse.build(from: $0, hostedBase: base) }
            feedTrending = (index.trending ?? []).enumerated().compactMap { position, row in
                guard let build = FeedParse.build(from: row, hostedBase: base) else { return nil }
                return TrendingItem(rank: position + 1,
                                    trend: .init(appId: row.id, name: build.rawName, downloads: row.downloads ?? 0),
                                    build: build)
            }
            if phase != .ready { phase = .ready }
            regroup()
        case .builds(let builds, let complete):
            LaunchTiming.mark("builds \(builds.count) complete=\(complete)")
            fastSignBuilds = builds
            // Streaming sends many of these: only notify observers when the flag really changes.
            let full = complete && !builds.isEmpty
            if fullyLoaded != full { fullyLoaded = full }
            regroup()
        case .apps(let lines):
            appLines = lines
        }
    }

    /// What the app page says the app is: the app list's line for the group, else a user-added source's own text.
    func about(for group: AppGroup) -> AppAbout? {
        AppAbout.resolve(line: appLines[group.id], builds: group.builds)
    }

    /// What this build adds, in its uploader's words (cleaned); nil when there is nothing to say.
    func buildNote(_ build: CatalogueBuild) -> String? {
        // A feed without the app list comes from a server that doesn't clean `desc` yet: its raw captions
        // (@handles, promo lines) aren't shown. Notes from the user's own sources are cleaned on the phone.
        if build.sourceID == nil && appLines.isEmpty { return nil }
        return build.note.map(SourceNotes.withoutAppleIDAdvice).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The public files (home.json, repo.lite.json, repo.json): the app works before the feed is deployed.
    private func loadPublic(force: Bool) async {
        // 1. Cached copies first, so Discover paints instantly on later launches.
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
    func regroup() {
        if regrouping { regroupAgain = true; return }
        regrouping = true
        Task {
            repeat {
                regroupAgain = false
                let result = await startPass().value
                publish(result)
                LaunchTiming.mark("regroup published complete=\(result.complete)")
            } while regroupAgain
            regrouping = false
            lookInside()
        }
    }

    /// Only the pass itself holds what it was given, so a catalogue it replaces is never let go of on the main actor.
    private func startPass() -> Task<Computed, Never> {
        // Arrays are copy-on-write: capturing them here is free; concatenation happens off the main actor.
        let input = RegroupInput(complete: fullyLoaded, sourcesRead: sourcesRead, picks: picks, latest: latest, fastSign: fastSignBuilds,
                                 sources: sourceBuilds, sourceRows: sourceRows, sourcePages: sourcePages,
                                 last: lastPass, lastIndex: searchIndex, peeked: peeked,
                                 snapshot: fullyLoaded ? nil : snapshot,
                                 saveSnapshot: fullyLoaded && usingFeed && !sourcesFixture,
                                 trends: home?.trending ?? [], presetTrending: feedTrending,
                                 categoryLabels: usingFeed ? (feedIndex?.categories ?? []) : [])
        LaunchTiming.mark("regroup start \(input.fastSign.count)")
        return Task.detached(priority: .userInitiated) { Self.compute(input) }
    }

    private func publish(_ result: Computed) {
        if result.complete { snapshot = nil }
        // Letting go of a big catalogue takes a moment too, so that's done elsewhere, once nothing here holds it.
        let old = (searchIndex, lastPass, groups)
        defer {
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .seconds(1))
                withExtendedLifetime(old) {}
            }
        }
        lastPass = result.pass
        gatheredSources = result.gathered
        // A source that changed or went while this ran keeps what it has: the next regroup is already due.
        let pages = result.pages.filter { id, page in page.isMade(of: sourceRows[id]) && sourcePages[id] !== page }
        if !pages.isEmpty {
            sourcePages.merge(pages) { $1 }
            sourceRowsVersion &+= 1
        }
        if let saved = result.snapshot { Task.detached(priority: .utility) { saved.save() } }
        searchIndex = result.searchIndex
        aliasGroupKey = result.aliasGroupKey
        groups = result.pass.groups
        if buildCount != result.buildCount { buildCount = result.buildCount }
        if trending != result.trending { trending = result.trending }
        if categories != result.categories { categories = result.categories }
        let whole = result.complete && result.sourcesRead
        if groupsComplete != whole { groupsComplete = whole }
        let ready = result.complete || result.fromSnapshot
        if shelvesReady != ready { shelvesReady = ready }
    }

    private struct RegroupInput: Sendable {
        var complete: Bool
        var sourcesRead: Bool
        var picks: [CatalogueBuild]
        var latest: [CatalogueBuild]
        var fastSign: [CatalogueBuild]
        var sources: [String: [CatalogueBuild]]
        var sourceRows: [String: [CatalogueBuild]]
        var sourcePages: [String: SourcePage]
        var last: Grouping.Pass
        var lastIndex: SearchIndex
        var peeked: [String: PeekedFiles]
        var snapshot: DiscoverSnapshot?
        var saveSnapshot: Bool
        var trends: [HomeFeed.Trend]
        var presetTrending: [TrendingItem]?
        var categoryLabels: [[String]]
    }

    private struct Computed: Sendable {
        var complete = false
        var sourcesRead = false
        var pass: Grouping.Pass
        var pages: [String: SourcePage]
        var gathered: Set<String>
        var aliasGroupKey: [String: String] = [:]
        var buildCount: Int
        var trending: [TrendingItem]
        var searchIndex: SearchIndex
        var categories: [CategoryShelf] = []
        var fromSnapshot = false
        var snapshot: DiscoverSnapshot?
    }

    nonisolated private static func compute(_ input: RegroupInput) -> Computed {
        // Home builds first so picks keep their pick note when deduplicated by download URL.
        var all = input.picks + input.latest + input.fastSign
        for list in input.sources.values {
            all += input.peeked.isEmpty ? list : list.map { build in
                guard let found = input.peeked[Self.peekKey(build)] else { return build }
                var build = build
                build.peeked = found
                return build
            }
        }
        // Last launch's builds for the first screen; grouping drops the ones the index also has.
        if let snapshot = input.snapshot { all += snapshot.builds }
        LaunchTiming.mark("compute begin \(all.count)")
        let pass = Grouping.pass(all, after: input.last)
        let groups = pass.groups
        let aliasGroupKey = Grouping.aliases(all, groups: groups)
        LaunchTiming.mark("compute grouped \(groups.count)")
        let count = groups.values.reduce(0) { $0 + $1.builds.count }
        let index = SearchIndex.build(groups, after: input.lastIndex)
        LaunchTiming.mark("compute indexed")
        let pages = Dictionary(uniqueKeysWithValues: input.sourceRows.map { id, rows in
            (id, SourcePage.make(rows: rows, groups: groups, last: input.sourcePages[id]))
        })
        let addresses = Set(groups.values.lazy.flatMap(\.builds).filter { $0.sourceID == nil }.compactMap(\.sourceURL))
        LaunchTiming.mark("compute pages")
        let fromSnapshot = !input.complete && input.snapshot.map { !$0.shelves.isEmpty } == true
        let shelves = fromSnapshot ? input.snapshot!.shelves : CategoryShelf.shelves(labels: input.categoryLabels, groups: groups)
        LaunchTiming.mark("compute shelves")
        // Trending names the upload that got the downloads, which can be a version behind (TrendingItem.resolved).
        let trending: [TrendingItem]
        if let presetTrending = input.presetTrending {
            trending = presetTrending.map { $0.resolved(in: groups) }
        } else {
            var byName: [String: CatalogueBuild] = [:]
            for build in input.fastSign where byName[build.rawName] == nil { byName[build.rawName] = build }
            // Trending lists only appId, name and downloads: resolve each by its exact raw name in the catalogue.
            trending = input.trends.enumerated().map { position, trend in
                TrendingItem(rank: position + 1, trend: trend, build: byName[trend.name]).resolved(in: groups)
            }
        }
        let saved = input.saveSnapshot && !shelves.isEmpty
            ? DiscoverSnapshot.make(shelves: shelves, groups: groups, picks: input.picks, latest: input.latest, trending: trending)
            : nil
        return Computed(complete: input.complete, sourcesRead: input.sourcesRead, pass: pass, pages: pages,
                        gathered: Set(addresses.map(SourceLink.key)), aliasGroupKey: aliasGroupKey, buildCount: count, trending: trending,
                        searchIndex: index, categories: shelves, fromSnapshot: fromSnapshot, snapshot: saved)
    }
}

// MARK: - Latest timeline

/// What the Latest timeline builds from, captured on the main actor before sorting off it.
struct LatestTimelineSource: Sendable {
    var builds: [CatalogueBuild]
    var partial: Bool
}

extension CatalogueStore {
    /// 0: nothing yet, 1: the index's newest rows or a still-streaming feed, 2: the complete FastSign catalogue.
    /// Once 2 is reached a refresh does not change it, so an open Latest page keeps its snapshot.
    var latestTimelineStage: Int {
        if fullyLoaded && hasFastSignBuilds { return 2 }
        if !latest.isEmpty || hasFastSignBuilds { return 1 }
        return 0
    }

    /// Only FastSign's own catalogue, never user sources: the whole feed when it is loaded, else the index's
    /// newest rows while the rest is still loading or unavailable offline.
    var latestTimelineSource: LatestTimelineSource {
        if fullyLoaded && !fastSignBuilds.isEmpty {
            return LatestTimelineSource(builds: fastSignBuilds, partial: false)
        }
        if !latest.isEmpty {
            return LatestTimelineSource(builds: latest, partial: true)
        }
        return LatestTimelineSource(builds: fastSignBuilds, partial: !fullyLoaded)
    }

    /// Sorts, deduplicates and groups the catalogue off the main actor, returning one immutable snapshot.
    func makeLatestTimeline(now: Date = .now, timeZone: TimeZone = .current) async -> LatestTimeline {
        let source = latestTimelineSource
        return await Task.detached(priority: .userInitiated) {
            LatestTimeline(builds: source.builds, partial: source.partial, now: now, timeZone: timeZone)
        }.value
    }
}

// MARK: - Small helpers

enum Net {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadRevalidatingCacheData
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static func get(_ url: URL, timeout: TimeInterval = 30) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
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
        let file = url(name, in: place)
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let value = try? JSONDecoder().decode(T.self, from: data) { return value }
        LibraryStorage.quarantine(file)   // set aside, so the next save can't destroy it
        return nil
    }

    /// A list keeps every record that still decodes; the original is kept aside when any were dropped.
    static func loadList<T: Decodable>(_ type: T.Type, _ name: String, in place: Place = .documents) -> [T]? {
        let file = url(name, in: place)
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let list = try? JSONDecoder().decode([T].self, from: data) { return list }
        guard let partial = LibraryStorage.decodeList(T.self, from: data) else {
            LibraryStorage.quarantine(file)
            return nil
        }
        LibraryStorage.quarantine(file, keepOriginal: true)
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

    static func delete(_ name: String, in place: Place = .documents) {
        try? FileManager.default.removeItem(at: url(name, in: place))
    }
}
