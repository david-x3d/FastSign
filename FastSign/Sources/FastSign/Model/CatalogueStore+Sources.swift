import CryptoKit
import Foundation

/// A user-added source, AltStore or standard (Feather) shape. Saved in Documents/sources.json; its last good file
/// is kept in Caches/sources so it paints offline and at launch. Fields after `addedAt` are optional so records
/// written before them decode unchanged.
struct SourceRecord: Codable, Hashable, Identifiable, Sendable {
    var id: String { url.absoluteString }
    var url: URL
    var name: String
    var iconURL: URL?
    var appCount: Int
    var addedAt: Date
    var identifier: String? = nil
    /// The last time the source answered (with a new file or "not modified").
    var refreshedAt: Date? = nil
    /// The last refresh's failure in plain words (SourceProblem.message); nil when it answered.
    var problem: String? = nil
    /// Apps the source lists that FastSign couldn't read.
    var skipped: Int? = nil
    var etag: String? = nil
}

/// A source fetched and parsed for Add Source's confirmation, not yet added.
struct SourceCandidate: Identifiable, Sendable {
    var id: String { url.absoluteString }
    var url: URL
    var parsed: ParsedSource
    var data: Data
    var etag: String?
}

extension CatalogueStore {
    // MARK: Reading

    /// The source's apps as rows show them, one per app and build line, by name (then the build's own name).
    /// Two rows that the whole catalogue puts on one line (and so would show the same build) are one row.
    func sourceApps(_ id: String) -> [CatalogueBuild] {
        _ = sourceRowsVersion   // observed: redraw when the rows land
        var seen = Set<String>()
        let rows = (sourceRows[id] ?? []).filter { seen.insert(current($0).id).inserted }
        let named = rows.map { (build: $0, name: displayName(for: $0.groupKey, fallback: $0.rawName)) }
        return named.sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            if order != .orderedSame { return order == .orderedAscending }
            return a.build.rawName.localizedStandardCompare(b.build.rawName) == .orderedAscending
        }.map(\.build)
    }

    /// The source's newest rows first (by date, then name), for its shelf on Discover.
    func newestApps(in id: String, limit: Int) -> [CatalogueBuild] {
        Array(sourceApps(id).sorted { $0.date != $1.date ? $0.date > $1.date : $0.rawName < $1.rawName }.prefix(limit))
    }

    /// The user's sources, the one with the newest build (or added most recently) first, so the shelves also
    /// answer "what's new" and a source just added lands on top.
    var sourcesByFreshness: [SourceRecord] {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        // Dates are yyyy-MM-dd strings, so they compare in order as text.
        func fresh(_ source: SourceRecord) -> String {
            let newest = (sourceRows[source.id] ?? []).map(\.date).max() ?? ""
            return max(newest, day.string(from: source.addedAt))
        }
        return sources.map { ($0, fresh($0)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.addedAt > $1.0.addedAt }
            .map(\.0)
    }

    /// Every app in the user's sources, ready to search: one row per build a list would show, whichever source has it.
    func sourceSearchRows() -> [SourceSearch.Row] {
        var seen = Set<String>()
        return sources.flatMap { source in
            sourceApps(source.id).compactMap { upload in
                let build = current(upload)
                guard seen.insert(build.id).inserted else { return nil }
                return SourceSearch.Row(build: build, name: displayName(for: build.groupKey, fallback: NameCleaner.base(build.rawName)),
                                        others: [upload.rawName, build.rawName, build.developer, build.bundleID, source.name])
            }
        }
    }

    func source(for build: CatalogueBuild) -> SourceRecord? {
        guard let id = build.sourceID else { return nil }
        return sources.first { $0.id == id }
    }

    // MARK: Loading

    /// The last good copy of every source, once per launch, decoded off the main actor.
    func restoreSources() async {
        guard !sourcesRestored, !sourcesFixture else { return }
        sourcesRestored = true
        let list = sources
        guard !list.isEmpty else { return }
        let parsed = await Task.detached(priority: .utility) {
            list.compactMap { record -> (String, ParsedSource)? in
                guard let data = SourceCache.load(record.id),
                      let source = try? SourceParse.parse(data, sourceURL: record.url, sourceID: record.id) else { return nil }
                return (record.id, source)
            }
        }.value
        for (id, source) in parsed { keep(source, for: id) }
        if !parsed.isEmpty { regroup() }
    }

    /// Launch and the public-file path: the cache, then a refresh of anything not fetched in the last few minutes.
    func loadUserSources() async {
        await restoreSources()
        await refreshSources()
    }

    /// Fetches every source that hasn't answered lately (all of them with `force`), four at a time. Each source stands
    /// alone: one that fails keeps its last good copy and says why; the others carry on.
    /// `only`: just these sources (a source's own page).
    func refreshSources(force: Bool = false, only: Set<String>? = nil) async {
        guard !sourcesFixture else { return }
        await restoreSources()
        let due = sources.filter { record in
            (only?.contains(record.id) ?? true) && !refreshingSources.contains(record.id)
                && (force || RefreshRules.isDue(last: record.refreshedAt, failed: record.problem != nil, age: SourceRules.freshFor))
        }
        guard !due.isEmpty else { return }
        for record in due { refreshingSources.insert(record.id) }
        // Only a copy that's both showing and on disk may be told "not modified".
        let held = Set(due.filter { sourceBuilds[$0.id] != nil && SourceCache.exists($0.id) }.map(\.id))
        var changed = false
        await withTaskGroup(of: (String, SourceOutcome).self) { group in
            var next = 0
            func start(_ record: SourceRecord) -> @Sendable () async -> (String, SourceOutcome) {
                let held = held.contains(record.id)
                return { (record.id, await Self.fetch(record.url, id: record.id, etag: held ? record.etag : nil, saving: true, held: held)) }
            }
            while next < min(4, due.count) { group.addTask(operation: start(due[next])); next += 1 }
            while let (id, outcome) = await group.next() {
                if case .fresh = outcome { changed = true }
                apply(outcome, to: id)
                if next < due.count { group.addTask(operation: start(due[next])); next += 1 }
            }
        }
        saveSources()
        // Nothing new, nothing redrawn: most checks end here.
        if changed { regroup() }
    }

    private func apply(_ outcome: SourceOutcome, to id: String) {
        refreshingSources.remove(id)
        guard let i = sources.firstIndex(where: { $0.id == id }) else {   // removed while it loaded
            SourceCache.remove(id)
            return
        }
        switch outcome {
        case .fresh(let parsed, _, let etag):
            keep(parsed, for: id)
            sources[i].name = parsed.name
            sources[i].iconURL = parsed.iconURL
            sources[i].identifier = parsed.identifier
            sources[i].appCount = parsed.appCount
            sources[i].skipped = parsed.skipped.count
            sources[i].etag = etag
            sources[i].refreshedAt = .now
            sources[i].problem = nil
        case .notModified(let etag):
            sources[i].etag = etag
            sources[i].refreshedAt = .now
            sources[i].problem = nil
        case .failed(let problem):
            sources[i].problem = problem.message
        case .cancelled: break
        }
    }

    private func keep(_ parsed: ParsedSource, for id: String) {
        sourceBuilds[id] = parsed.builds
        sourceRows[id] = parsed.rows
        sourceSkipped[id] = parsed.skipped
        sourceRowsVersion &+= 1
    }

    // MARK: Looking inside

    /// Looks inside the builds in the user's sources that could be an update for something installed, so an update is
    /// offered for what is in a file and not for what its title says. Only those: a source can list thousands. What was
    /// found is kept, so each file is asked about once.
    func lookInside() {
        guard !lookingInside, !sourcesFixture, groupsComplete, !sources.isEmpty else { return }
        var due: [(key: String, url: URL)] = []
        for app in installedApps() {
            guard let group = group(for: app) else { continue }
            for build in group.worthLookingInside(from: app.version).prefix(4) {
                let key = Self.peekKey(build)
                if peeked[key] == nil, !peekLater.contains(key), !due.contains(where: { $0.key == key }) { due.append((key, build.downloadURL)) }
            }
        }
        guard !due.isEmpty else { return }
        lookingInside = true
        Task {
            var found: [String: PeekedFiles] = [:]
            await withTaskGroup(of: (String, PeekedFiles?).self) { group in
                var next = 0
                func start(_ item: (key: String, url: URL)) -> @Sendable () async -> (String, PeekedFiles?) {
                    { (item.key, await SourcePeek.look(at: item.url, fetch: SourcePeek.live)) }
                }
                while next < min(3, due.count) { group.addTask(operation: start(due[next])); next += 1 }
                while let (key, files) = await group.next() {
                    if let files { found[key] = files } else { peekLater.insert(key) }
                    if next < due.count { group.addTask(operation: start(due[next])); next += 1 }
                }
            }
            lookingInside = false
            guard !found.isEmpty else { return }
            // Files no source lists any more are forgotten here.
            let listed = Set(sourceBuilds.values.joined().map(Self.peekKey))
            peeked = peeked.merging(found) { $1 }.filter { listed.contains($0.key) }
            Disk.save(peeked, "peeked.json", in: .caches)
            regroup()
        }
    }

    /// One file: a source can put a new one at the same address.
    nonisolated static func peekKey(_ build: CatalogueBuild) -> String {
        "\(build.downloadURL.absoluteString)|\(build.version)|\(build.size ?? 0)"
    }

    // MARK: Adding and removing

    /// Reads a pasted address or link, fetches and parses it: the confirmation shows the result before anything
    /// is added.
    func checkSource(_ text: String) async -> Result<SourceCandidate, SourceProblem> {
        let url: URL
        switch SourceLink.parse(text) {
        case .success(let parsed): url = parsed
        case .failure(let problem): return .failure(problem)
        }
        if hasSource(url) { return .failure(.duplicate) }
        if sourcesFixture { return .failure(.unreachable) }   // a lens never touches the network
        let id = url.absoluteString
        switch await Self.fetch(url, id: id, etag: nil) {
        case .fresh(let parsed, let data, let etag):
            guard parsed.appCount > 0 else { return .failure(.noApps) }
            return .success(SourceCandidate(url: url, parsed: parsed, data: data, etag: etag))
        case .notModified, .cancelled: return .failure(.unreachable)
        case .failed(let problem): return .failure(problem)
        }
    }

    func hasSource(_ url: URL) -> Bool {
        let key = SourceLink.key(url)
        return sources.contains { SourceLink.key($0.url) == key }
    }

    /// FastSign's own catalogue already gathers the source at `url`: one of its builds came from the same address.
    /// Adding it only repeats apps Discover and Search already have, so the add preview and source page say so.
    func gathers(_ url: URL) -> Bool {
        let key = SourceLink.key(url)
        return groups.values.contains { group in
            group.builds.contains { $0.sourceID == nil && $0.sourceURL.map(SourceLink.key) == key }
        }
    }

    func addSources(_ candidates: [SourceCandidate]) {
        for candidate in candidates { insert(candidate) }
        saveSources()
        regroup()
    }

    private func insert(_ candidate: SourceCandidate) {
        guard !hasSource(candidate.url) else { return }
        let parsed = candidate.parsed
        let record = SourceRecord(url: candidate.url, name: parsed.name, iconURL: parsed.iconURL, appCount: parsed.appCount,
                                  addedAt: .now, identifier: parsed.identifier, refreshedAt: .now, problem: nil,
                                  skipped: parsed.skipped.count)
        sources.append(record)
        keep(parsed, for: record.id)
        if !sourcesFixture {
            let data = candidate.data, id = record.id
            Task {
                let saved = await Task.detached(priority: .utility) { SourceCache.save(data, id) }.value
                guard let i = sources.firstIndex(where: { $0.id == id }) else { return SourceCache.remove(id) }
                guard saved, sources[i].etag == nil else { return }
                sources[i].etag = candidate.etag
                saveSources()
            }
        }
    }

    func removeSource(_ record: SourceRecord) {
        sources.removeAll { $0.id == record.id }
        sourceBuilds[record.id] = nil
        sourceRows[record.id] = nil
        sourceSkipped[record.id] = nil
        refreshingSources.remove(record.id)
        if !sourcesFixture { SourceCache.remove(record.id) }
        saveSources()
        regroup()
    }

    private func saveSources() {
        guard !sourcesFixture else { return }
        Disk.save(sources, "sources.json")
    }

    #if DEBUG
    /// DEBUG lens: fake sources, in memory only (SourcesLens.swift).
    func applySourceFixture(_ list: [(SourceRecord, [CatalogueBuild], [SkippedApp])]) {
        sourcesFixture = true
        sources = list.map(\.0)
        sourceBuilds = Dictionary(list.map { ($0.0.id, $0.1) }, uniquingKeysWith: { a, _ in a })
        sourceRows = sourceBuilds.mapValues(SourceParse.rows)
        sourceSkipped = Dictionary(list.map { ($0.0.id, $0.2) }, uniquingKeysWith: { a, _ in a })
        refreshingSources = []
        regroup()
    }
    #endif

    // MARK: Fetching

    enum SourceOutcome: Sendable {
        case fresh(ParsedSource, Data, String?)
        case notModified(etag: String?)
        case failed(SourceProblem)
        /// The page that asked went away first. Says nothing about the source.
        case cancelled
    }

    /// One fetch and parse, off the main actor. Never logs the file.
    /// - saving: a new file is on disk before its ETag is handed back. The other way round, FastSign closed in between
    ///   would keep the old file under the new ETag, and be told "not modified" from then on.
    /// - held: what's showing is the file on disk, so the same bytes again (many servers send no ETag) are no change.
    nonisolated static func fetch(_ url: URL, id: String, etag: String?, saving: Bool = false, held: Bool = false) async -> SourceOutcome {
        let got: SourceFetch.Response
        do throws(SourceProblem) { got = try await SourceFetch.get(url, etag: etag) } catch {
            return Task.isCancelled ? .cancelled : .failed(error)
        }
        guard let data = got.data else { return .notModified(etag: got.etag) }
        return await Task.detached(priority: .utility) { () -> SourceOutcome in
            if held, SourceCache.load(id) == data { return .notModified(etag: got.etag) }
            do throws(SourceProblem) {
                let source = try SourceParse.parse(data, sourceURL: url, sourceID: id)
                let etag = !saving || SourceCache.save(data, id) ? got.etag : nil
                return .fresh(source, data, etag)
            } catch {
                return .failed(error)
            }
        }.value
    }
}

/// HTTPS GET with a size cap, timeouts and ETags. Its own ephemeral session: no cookies, no shared URL cache
/// (the last good copy lives in SourceCache).
enum SourceFetch {
    struct Response: Sendable {
        var data: Data?        // nil = not modified since `etag`
        var etag: String?
    }

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = SourceRules.requestTimeout
        config.timeoutIntervalForResource = SourceRules.totalTimeout
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }()

    static func get(_ url: URL, etag: String?) async throws(SourceProblem) -> Response {
        guard url.scheme?.lowercased() == "https" else { throw .notHTTPS }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: SourceRules.requestTimeout)
        request.setValue("application/json, text/plain;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw SourceProblem.unreachable }
            if http.statusCode == 304, etag != nil { return Response(data: nil, etag: etag) }
            guard (200..<300).contains(http.statusCode) else { throw SourceProblem.status(http.statusCode) }
            if http.expectedContentLength > Int64(SourceRules.maxBytes) { throw SourceProblem.tooBig }
            var data = Data()
            data.reserveCapacity(Int(min(max(http.expectedContentLength, 0), Int64(SourceRules.maxBytes))))
            var chunk: [UInt8] = []
            chunk.reserveCapacity(1 << 16)
            for try await byte in bytes {
                chunk.append(byte)
                if chunk.count == 1 << 16 {
                    data.append(contentsOf: chunk)
                    chunk.removeAll(keepingCapacity: true)
                    if data.count > SourceRules.maxBytes { throw SourceProblem.tooBig }
                }
            }
            data.append(contentsOf: chunk)
            if data.count > SourceRules.maxBytes { throw SourceProblem.tooBig }
            return Response(data: data, etag: http.value(forHTTPHeaderField: "ETag"))
        } catch let problem as SourceProblem {
            throw problem
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: throw .offline
            case .timedOut: throw .timedOut
            case .appTransportSecurityRequiresSecureConnection: throw .notHTTPS
            default: throw .unreachable
            }
        } catch {
            throw .unreachable
        }
    }
}

/// The last good file of each source, in Caches/sources (iOS may clear it; the next refresh brings it back).
enum SourceCache {
    static var dir: URL { URL.cachesDirectory.appending(path: "sources", directoryHint: .isDirectory) }

    static func file(_ id: String) -> URL {
        let digest = SHA256.hash(data: Data(id.utf8)).prefix(12).hexString
        return dir.appending(path: digest + ".json")
    }

    static func exists(_ id: String) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

    static func load(_ id: String) -> Data? {
        guard let data = try? Data(contentsOf: file(id)), data.count <= SourceRules.maxBytes else { return nil }
        return data
    }

    static func save(_ data: Data, _ id: String) -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do { try data.write(to: file(id), options: .atomic) } catch { return false }
        return true
    }

    static func remove(_ id: String) { try? FileManager.default.removeItem(at: file(id)) }
}
