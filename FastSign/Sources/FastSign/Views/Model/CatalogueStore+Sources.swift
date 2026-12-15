import CryptoKit
import Foundation

/// A user-added source, AltStore or standard (Feather) shape. Saved in Documents/sources.json; its last good file is kept in
/// Caches/sources so it paints offline and at launch. Fields after `addedAt` are optional so records written
/// before them decode unchanged.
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
        var seen = Set<String>()
        let rows = (sourceRows[id] ?? []).filter { seen.insert(current($0).id).inserted }
        let named = rows.map { (build: $0, name: displayName(for: $0.bundleID, fallback: $0.rawName)) }
        return named.sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order != .orderedSame ? order == .orderedAscending : a.build.rawName.localizedStandardCompare(b.build.rawName) == .orderedAscending
        }.map(\.build)
    }

    /// The newest builds across every user source (by date, then name), for Browse's "From your sources".
    func newestFromSources(limit: Int) -> [CatalogueBuild] {
        let all = sources.flatMap { sourceRows[$0.id] ?? [] }
        return Array(all.sorted { $0.date != $1.date ? $0.date > $1.date : $0.rawName < $1.rawName }.prefix(limit))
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
            list.compactMap { r -> (String, ParsedSource)? in
                guard let data = SourceCache.load(r.id), let p = try? SourceParse.parse(data, sourceURL: r.url, sourceID: r.id) else { return nil }
                return (r.id, p)
            }
        }.value
        for (id, p) in parsed { keep(p, for: id) }
        if !parsed.isEmpty { regroup() }
    }

    /// Launch and the public-file path: the cache, then a refresh of anything not fetched in the last few minutes.
    func loadUserSources() async {
        await restoreSources()
        await refreshSources()
    }

    /// Fetches every source last refreshed more than `age` ago (all of them with `force`), four at a time. Each
    /// source stands alone: one that fails keeps its last good copy and says why; the others carry on.
    /// `only`: just these sources (a source's own page).
    func refreshSources(force: Bool = false, olderThan age: TimeInterval = SourceRules.freshFor, only: Set<String>? = nil) async {
        guard !sourcesFixture else { return }
        await restoreSources()
        let due = sources.filter { r in
            (only?.contains(r.id) ?? true) && !refreshingSources.contains(r.id)
                && (force || r.refreshedAt.map { Date.now.timeIntervalSince($0) > age } ?? true)
        }
        guard !due.isEmpty else { return }
        for r in due { refreshingSources.insert(r.id) }
        let cached = Set(due.filter { SourceCache.exists($0.id) }.map(\.id))
        await withTaskGroup(of: (String, SourceOutcome).self) { group in
            var next = 0
            func start(_ r: SourceRecord) -> @Sendable () async -> (String, SourceOutcome) {
                let etag = cached.contains(r.id) ? r.etag : nil
                return { (r.id, await Self.fetch(r.url, id: r.id, etag: etag)) }
            }
            while next < min(4, due.count) { group.addTask(operation: start(due[next])); next += 1 }
            while let (id, outcome) = await group.next() {
                apply(outcome, to: id)
                if next < due.count { group.addTask(operation: start(due[next])); next += 1 }
            }
        }
        saveSources()
        regroup()
    }

    private func apply(_ outcome: SourceOutcome, to id: String) {
        refreshingSources.remove(id)
        guard let i = sources.firstIndex(where: { $0.id == id }) else { return }   // removed while it loaded
        switch outcome {
        case .fresh(let p, let data, let etag):
            keep(p, for: id)
            sources[i].name = p.name
            sources[i].iconURL = p.iconURL
            sources[i].identifier = p.identifier
            sources[i].appCount = p.appCount
            sources[i].skipped = p.skipped.count
            sources[i].etag = etag
            sources[i].refreshedAt = .now
            sources[i].problem = nil
            Task.detached(priority: .utility) { SourceCache.save(data, id) }
        case .notModified:
            sources[i].refreshedAt = .now
            sources[i].problem = nil
        case .failed(let problem):
            sources[i].problem = problem.message
        }
    }

    private func keep(_ p: ParsedSource, for id: String) {
        sourceBuilds[id] = p.builds
        sourceRows[id] = p.rows
        sourceSkipped[id] = p.skipped
    }

    // MARK: Adding and removing

    /// Reads a pasted address or link, fetches and parses it: the confirmation shows the result before anything
    /// is added.
    func checkSource(_ text: String) async -> Result<SourceCandidate, SourceProblem> {
        let url: URL
        switch SourceLink.parse(text) {
        case .success(let u): url = u
        case .failure(let p): return .failure(p)
        }
        if hasSource(url) { return .failure(.duplicate) }
        if sourcesFixture { return .failure(.unreachable) }   // a lens never touches the network
        let id = url.absoluteString
        switch await Self.fetch(url, id: id, etag: nil) {
        case .fresh(let parsed, let data, let etag):
            guard parsed.appCount > 0 else { return .failure(.noApps) }
            return .success(SourceCandidate(url: url, parsed: parsed, data: data, etag: etag))
        case .notModified: return .failure(.unreachable)
        case .failed(let p): return .failure(p)
        }
    }

    func hasSource(_ url: URL) -> Bool {
        let key = SourceLink.key(url)
        return sources.contains { SourceLink.key($0.url) == key }
    }

    @discardableResult
    func addSource(_ c: SourceCandidate) -> SourceRecord {
        if let have = sources.first(where: { SourceLink.key($0.url) == SourceLink.key(c.url) }) { return have }
        let record = SourceRecord(url: c.url, name: c.parsed.name, iconURL: c.parsed.iconURL, appCount: c.parsed.appCount,
                                  addedAt: .now, identifier: c.parsed.identifier, refreshedAt: .now, problem: nil,
                                  skipped: c.parsed.skipped.count, etag: c.etag)
        sources.append(record)
        keep(c.parsed, for: record.id)
        if !sourcesFixture {
            let data = c.data, id = record.id
            Task.detached(priority: .utility) { SourceCache.save(data, id) }
        }
        saveSources()
        regroup()
        return record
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
        case notModified
        case failed(SourceProblem)
    }

    /// One fetch and parse, off the main actor. Never logs the file.
    nonisolated static func fetch(_ url: URL, id: String, etag: String?) async -> SourceOutcome {
        let got: SourceFetch.Response
        do throws(SourceProblem) { got = try await SourceFetch.get(url, etag: etag) } catch { return .failed(error) }
        guard let data = got.data else { return .notModified }
        let parsed = await Task.detached(priority: .utility) { () -> Result<ParsedSource, SourceProblem> in
            do throws(SourceProblem) { return .success(try SourceParse.parse(data, sourceURL: url, sourceID: id)) } catch { return .failure(error) }
        }.value
        switch parsed {
        case .success(let p): return .fresh(p, data, got.etag)
        case .failure(let p): return .failed(p)
        }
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
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = SourceRules.requestTimeout
        c.timeoutIntervalForResource = SourceRules.totalTimeout
        c.waitsForConnectivity = false
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: c)
    }()

    static func get(_ url: URL, etag: String?) async throws(SourceProblem) -> Response {
        guard url.scheme?.lowercased() == "https" else { throw .notHTTPS }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: SourceRules.requestTimeout)
        req.setValue("application/json, text/plain;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        if let etag { req.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        do {
            let (bytes, response) = try await session.bytes(for: req)
            guard let http = response as? HTTPURLResponse else { throw SourceProblem.unreachable }
            if http.statusCode == 304, etag != nil { return Response(data: nil, etag: etag) }
            guard (200..<300).contains(http.statusCode) else { throw SourceProblem.status(http.statusCode) }
            if http.expectedContentLength > Int64(SourceRules.maxBytes) { throw SourceProblem.tooBig }
            var data = Data()
            data.reserveCapacity(Int(min(max(http.expectedContentLength, 0), Int64(SourceRules.maxBytes))))
            var chunk: [UInt8] = []
            chunk.reserveCapacity(1 << 16)
            for try await b in bytes {
                chunk.append(b)
                if chunk.count == 1 << 16 {
                    data.append(contentsOf: chunk)
                    chunk.removeAll(keepingCapacity: true)
                    if data.count > SourceRules.maxBytes { throw SourceProblem.tooBig }
                }
            }
            data.append(contentsOf: chunk)
            if data.count > SourceRules.maxBytes { throw SourceProblem.tooBig }
            return Response(data: data, etag: http.value(forHTTPHeaderField: "ETag"))
        } catch let p as SourceProblem {
            throw p
        } catch let e as URLError {
            switch e.code {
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
        let digest = SHA256.hash(data: Data(id.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return dir.appending(path: digest + ".json")
    }

    static func exists(_ id: String) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

    static func load(_ id: String) -> Data? {
        guard let d = try? Data(contentsOf: file(id)), d.count <= SourceRules.maxBytes else { return nil }
        return d
    }

    static func save(_ data: Data, _ id: String) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: file(id), options: .atomic)
    }

    static func remove(_ id: String) { try? FileManager.default.removeItem(at: file(id)) }
}
