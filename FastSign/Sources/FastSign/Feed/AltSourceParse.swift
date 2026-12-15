// User-added sources: links, limits and a tolerant parser. Reads everything Feather reads: AltStore
// sources and the "standard" (Feather) shape that lists one bundle ID many times (docs/SOURCES-FORMAT.md).
// Pure Foundation, no UIKit, so tools/sources-linux runs it on Linux. Nothing here logs a feed's content.

import Foundation

/// Limits for fetching a source. Sources are a few KB to a couple of MB; FastSign's own repo.json, the biggest
/// AltStore file we know of, is about 40 MB unpacked and isn't fetched through this path.
enum SourceRules {
    /// Bigger than this and it isn't treated as a source (memory on older phones; D9).
    static let maxBytes = 20 * 1024 * 1024
    /// Idle timeout per request, and the most one fetch may take in all.
    static let requestTimeout: TimeInterval = 20
    static let totalTimeout: TimeInterval = 60
    /// A source refreshed this recently isn't fetched again on launch or foreground (pull to refresh always is).
    static let freshFor: TimeInterval = 15 * 60
    /// Back in the foreground: sources older than this refresh.
    static let staleAfter: TimeInterval = 60 * 60
    /// Names longer than this are cut (a source's name is a label, not a paragraph).
    static let maxNameLength = 60
}

/// Why a source couldn't be added or refreshed, in plain words.
enum SourceProblem: Error, Equatable, Sendable {
    case notALink
    case notHTTPS
    case builtIn
    case duplicate
    case offline
    case unreachable
    case timedOut
    case status(Int)
    case tooBig
    case notASource
    case noApps

    var message: String {
        switch self {
        case .notALink: "That isn't a link."
        case .notHTTPS: "FastSign only adds sources that start with https."
        case .builtIn: "FastSign's own catalogue is already in."
        case .duplicate: "You already have this source."
        case .offline: "You're offline."
        case .unreachable: "Couldn't reach it."
        case .timedOut: "Couldn't reach it. It took too long to answer."
        case .status(let code): code == 404 ? "Couldn't reach it. Nothing is at that link." : "Couldn't reach it. The server answered \(code)."
        case .tooBig: "This link isn't a source. It's far too big."
        case .notASource: "This link isn't a source."
        case .noApps: "This source has no apps FastSign can read."
        }
    }
}

// MARK: - Links

/// Source links from other signers, and pasted text. Only `fastsign` is claimed in Info.plist (claiming another
/// app's scheme would steal its links); the others work when pasted into Add Source.
///   feather://source/<url>                 (Feather, KSign: the address must start with https)
///   altstore://source?url=<url>            (AltStore; also altstore-classic, altstore-pal, sidestore, fastsign)
///   https://example.com/repo.json          (or without https://)
enum SourceLink {
    static let schemes: Set<String> = ["fastsign", "feather", "ksign", "altstore", "altstore-classic", "altstore-pal",
                                       "sidestore", "esign", "scarlet"]

    /// The source's address in a link or pasted text, checked and tidied.
    static func parse(_ text: String) -> Result<URL, SourceProblem> {
        guard var token = firstLinkToken(text) else { return .failure(.notALink) }
        if let schemeEnd = token.range(of: "://") {
            let scheme = token[..<schemeEnd.lowerBound].lowercased()
            if schemes.contains(scheme) {
                guard let inner = innerAddress(token, after: schemeEnd.upperBound) else { return .failure(.notASource) }
                token = inner
            }
        } else if token.lowercased().hasPrefix("www.") || token.contains(".") {
            token = "https://" + token
        } else {
            return .failure(.notALink)
        }
        guard var c = URLComponents(string: token), let scheme = c.scheme?.lowercased(),
              let host = c.host, !host.isEmpty, host.contains(".") || host == "localhost" else { return .failure(.notALink) }
        if scheme == "http" { return .failure(.notHTTPS) }
        guard scheme == "https" else { return .failure(.notALink) }
        c.scheme = "https"
        c.host = host.lowercased()
        c.fragment = nil
        if c.path.isEmpty { c.path = "/" }
        guard let url = c.url else { return .failure(.notALink) }
        if isBuiltIn(url) { return .failure(.builtIn) }
        return .success(url)
    }

    /// Two addresses for the same source: host, path without a trailing slash, and query.
    static func key(_ url: URL) -> String {
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        return (url.host?.lowercased() ?? "") + path + (url.query.map { "?" + $0 } ?? "")
    }

    static func isBuiltIn(_ url: URL) -> Bool {
        let h = url.host?.lowercased() ?? ""
        return h == "fastsign.dev" || h == "www.fastsign.dev"
    }

    /// The first word that looks like a link: "Add my repo: https://x/y.json" -> the link.
    private static func firstLinkToken(_ text: String) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
        let picked = words.first(where: { $0.contains("://") }) ?? (words.count == 1 ? words[0] : nil)
        guard var t = picked else { return nil }
        // Trailing punctuation from a sentence or a chat message.
        while let last = t.last, "\"'<>).,;".contains(last) { t.removeLast() }
        while let first = t.first, "\"'<(".contains(first) { t.removeFirst() }
        return t.isEmpty ? nil : t
    }

    /// The address inside another app's link: after `url=`, `addRepo=`, `source/`, or else the first http(s).
    private static func innerAddress(_ link: String, after start: String.Index) -> String? {
        let rest = String(link[start...])
        let lower = rest.lowercased()
        var raw: Substring?
        for marker in ["url=", "addrepo=", "repo=", "source/", "add-source/", "addsource/"] {
            if let r = lower.range(of: marker) {
                raw = rest[rest.index(rest.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: r.upperBound))...]
                break
            }
        }
        if raw == nil, let r = lower.range(of: "http") {
            raw = rest[rest.index(rest.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: r.lowerBound))...]
        }
        guard var inner = raw.map(String.init), !inner.isEmpty else { return nil }
        let l = inner.lowercased()
        if l.hasPrefix("http%3a") || l.hasPrefix("https%3a") {
            // Encoded: a raw & ends the parameter. Unencoded: the address keeps its own query, & and all.
            if let amp = inner.firstIndex(of: "&") { inner = String(inner[..<amp]) }
            inner = inner.removingPercentEncoding ?? inner
        }
        if !inner.contains("://") { inner = "https://" + inner }
        return inner
    }
}

// MARK: - Parsing

/// An app the source lists that FastSign left out, and why. Shown as a count on the source's page.
struct SkippedApp: Hashable, Sendable {
    enum Reason: String, Error, Sendable {
        case unreadable      // not an object
        case noBundleID
        case noDownload      // no version with a download link
        case notHTTPS        // only http downloads
        case marketplace     // AltStore PAL: Apple's marketplace package, not an IPA (Feather refuses these too)
    }
    var name: String
    var reason: Reason
}

/// A source as FastSign keeps it: its label, and one build per app it lists.
struct ParsedSource: Sendable {
    var name: String
    var identifier: String?
    var iconURL: URL?
    /// Every app the source lists, one build each, in the source's order: the same bundle ID many times over
    /// (tweaks, older versions, other names) stays many builds. They join the catalogue, which sorts them into
    /// build lines (AppGroup).
    var builds: [CatalogueBuild]
    var skipped: [SkippedApp]
    /// What the source's page lists: the newest build on each of its apps' build lines (SourceParse.rows).
    var rows: [CatalogueBuild]
    /// The same download listed more than once: kept once.
    var repeatedLinks: Int

    init(name: String, identifier: String?, iconURL: URL?, builds: [CatalogueBuild], skipped: [SkippedApp], repeatedLinks: Int = 0) {
        self.name = name
        self.identifier = identifier
        self.iconURL = iconURL
        self.builds = builds
        self.skipped = skipped
        self.repeatedLinks = repeatedLinks
        rows = SourceParse.rows(builds)
    }

    /// Apps FastSign offers from this source, as its page lists them: one per app and build line.
    var appCount: Int { rows.count }
}

enum SourceParse {
    /// Parse a fetched source. A bad app is skipped and flagged, never the source. Throws only when the file
    /// isn't an AltStore source at all (too big, not JSON, no `apps` list).
    /// `sourceID` marks every build as this source's (CatalogueBuild.sourceID).
    static func parse(_ data: Data, sourceURL: URL, sourceID: String) throws(SourceProblem) -> ParsedSource {
        guard data.count <= SourceRules.maxBytes else { throw .tooBig }
        let doc: RawSource
        do { doc = try JSONDecoder().decode(RawSource.self, from: data) } catch { throw .notASource }
        guard let rawApps = doc.apps else { throw .notASource }

        let name = shortLabel(doc.name) ?? sourceURL.host ?? sourceURL.absoluteString
        var builds: [CatalogueBuild] = []
        var skipped: [SkippedApp] = []
        var links = Set<String>()         // downloads already kept: the same file listed twice is one build
        var repeated = 0
        for (i, item) in rawApps.enumerated() {
            guard let app = item else {
                skipped.append(SkippedApp(name: "App \(i + 1)", reason: .unreadable))
                continue
            }
            switch build(from: app, sourceName: name, sourceURL: sourceURL, sourceID: sourceID) {
            case .success(let b):
                // The same bundle ID listed again (a tweak, an older version, another name) is another build, as in
                // Feather; the catalogue's build lines decide what a row shows and what an update moves to.
                if links.insert(b.id).inserted { builds.append(b) } else { repeated += 1 }
            case .failure(let reason):
                skipped.append(SkippedApp(name: label(app.name) ?? label(app.bundleIdentifier) ?? "App \(i + 1)", reason: reason))
            }
        }
        return ParsedSource(name: name, identifier: shortLabel(doc.identifier), iconURL: httpsURL(doc.iconURL),
                            builds: builds, skipped: skipped, repeatedLinks: repeated)
    }

    /// One row per app and build line: the newest build on each line (AppGroup's rule: tweaks are lines of their
    /// own, a line's newest version wins), in the source's order. Lines are worked out from this source alone; the
    /// catalogue may still point a row at a newer build on the same line from elsewhere (AppGroup.freshest(like:)).
    static func rows(_ builds: [CatalogueBuild]) -> [CatalogueBuild] {
        guard builds.count > 1 else { return builds }
        var picked = Set<String>()
        for g in Grouping.groups(builds).values {
            for l in g.lineNames { if let b = g.newest(onLine: l.line) { picked.insert(b.id) } }
        }
        var seen = Set<String>()
        return builds.filter { picked.contains($0.id) && seen.insert($0.id).inserted }
    }

    /// One app's newest build: the highest version (then build number, then date) among its `versions`, or the
    /// legacy top-level fields when it has none.
    static func build(from app: RawApp, sourceName: String, sourceURL: URL, sourceID: String) -> Result<CatalogueBuild, SkippedApp.Reason> {
        guard let bundleID = label(app.bundleIdentifier), !bundleID.contains(where: \.isWhitespace) else { return .failure(.noBundleID) }
        if let m = label(app.marketplaceID), !m.isEmpty { return .failure(.marketplace) }
        var candidates = (app.versions ?? []).compactMap { $0 }
        if candidates.isEmpty || !candidates.contains(where: { label($0.downloadURL) != nil }) {
            candidates = [RawVersion(version: app.version, buildVersion: nil, date: app.versionDate, downloadURL: app.downloadURL,
                                     size: app.size, minOSVersion: app.minOSVersion)]
        }
        let withLink = candidates.filter { label($0.downloadURL) != nil }
        guard !withLink.isEmpty else { return .failure(.noDownload) }
        let usable = withLink.filter { httpsURL($0.downloadURL) != nil }
        guard !usable.isEmpty else { return .failure(.notHTTPS) }
        var best = usable[0]
        for v in usable.dropFirst() where compare(v, best) > 0 { best = v }
        guard let downloadURL = httpsURL(best.downloadURL) else { return .failure(.notHTTPS) }
        let build = label(best.buildVersion)
        return .success(CatalogueBuild(
            rawName: label(app.name) ?? bundleID,
            bundleID: bundleID,
            developer: label(app.developerName) ?? "",
            version: label(best.version) ?? label(app.version) ?? "",
            date: day(best.date).isEmpty ? day(app.versionDate) : day(best.date),
            size: best.size.flatMap { $0 > 0 ? $0 : nil } ?? app.size.flatMap { $0 > 0 ? $0 : nil },
            minOS: label(best.minOSVersion) ?? label(app.minOSVersion) ?? minOS(inName: app.name),
            iconURL: httpsURL(app.iconURL),
            downloadURL: downloadURL,
            sourceName: sourceName,
            sourceURL: sourceURL,
            appURL: nil,
            pickNote: nil,
            facts: build.map { BuildFacts(build: $0) },
            sourceID: sourceID))
    }

    private static func compare(_ a: RawVersion, _ b: RawVersion) -> Int {
        VersionOrder.compare(version: label(a.version) ?? "", build: label(a.buildVersion), date: day(a.date),
                             version: label(b.version) ?? "", build: label(b.buildVersion), date: day(b.date))
    }

    /// The minimum iOS a standard source writes into the name instead of minOSVersion: "YouTube Plus (iOS15+)",
    /// "RyukGram (No Plugins, iOS 16)", "ASJTube (2.1 - iOS 16+ Support)" -> "15.0", "16.0", "16.0". The engine
    /// checks the real one inside the IPA; this lets pre-flight say so before the download.
    static func minOS(inName name: String?) -> String? {
        guard let name, let r = name.range(of: #"(?i)(?<![a-z])ios\s?\d{2}(?:\.\d)?\s*(?:\+|(?=[),]))"#, options: .regularExpression) else { return nil }
        let digits = name[r].split(whereSeparator: { !$0.isNumber })
        guard let major = digits.first.flatMap({ Int($0) }), (9...40).contains(major) else { return nil }
        return "\(major).\(digits.count > 1 ? String(digits[1]) : "0")"
    }

    /// A date as yyyy-MM-dd, or "" when it can't be read. Sources write "2026-12-01T10:00:00Z", "2026-1-5" and
    /// Unix seconds (Feather reads all three); anything else ("unknown") would sort above every real date.
    static func day(_ s: String?) -> String {
        guard let t = label(s) else { return "" }
        let parts = t.prefix(10).split(separator: "-", maxSplits: 2).map { $0.prefix { $0.isNumber } }
        if parts.count == 3, parts[0].count == 4, (1...2).contains(parts[1].count), (1...2).contains(parts[2].count),
           let m = Int(parts[1]), let d = Int(parts[2]), (1...12).contains(m), (1...31).contains(d) {
            return parts[0] + "-" + (m < 10 ? "0" : "") + String(m) + "-" + (d < 10 ? "0" : "") + String(d)
        }
        if let n = Double(t), n > 1e8, n < 1e11 {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "UTC")!
            let c = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: n))
            if let y = c.year, let m = c.month, let d = c.day { return String(format: "%04d-%02d-%02d", y, m, d) }
        }
        return ""
    }

    /// Trimmed, single-line, capped; nil when empty.
    static func label(_ s: String?) -> String? {
        guard let s else { return nil }
        var t = s.split(whereSeparator: { $0.isNewline }).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if t.count > SourceRules.maxNameLength * 4 { t = String(t.prefix(SourceRules.maxNameLength * 4)) }
        return t.isEmpty ? nil : t
    }

    /// Source names are labels: capped at SourceRules.maxNameLength.
    static func shortLabel(_ s: String?) -> String? {
        label(s).map { $0.count > SourceRules.maxNameLength ? String($0.prefix(SourceRules.maxNameLength)) : $0 }
    }

    static func httpsURL(_ s: String?) -> URL? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty,
              let url = URL(string: s) ?? s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

// MARK: - Raw shapes (every field optional and loosely typed)

/// The parts of a source FastSign reads. News, featured apps, permissions and screenshots are ignored.
struct RawSource: Decodable, Sendable {
    var name: String?
    var identifier: String?
    var iconURL: String?
    /// nil = no `apps` list (not a source). An element is nil when it couldn't be read at all.
    var apps: [RawApp?]?

    enum CodingKeys: String, CodingKey { case name, identifier, iconURL, apps }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.loose(.name)
        identifier = c.loose(.identifier)
        iconURL = c.loose(.iconURL)
        apps = c.lossyArray(RawApp.self, .apps)
    }
}

struct RawApp: Decodable, Sendable {
    var name: String?
    var bundleIdentifier: String?
    var developerName: String?
    var iconURL: String?
    // Legacy single-version fields (AltStore before 2.0, and many sources still).
    var version: String?
    var versionDate: String?
    var downloadURL: String?
    var size: Int64?
    var minOSVersion: String?
    var versions: [RawVersion?]?
    /// AltStore PAL's App Marketplace ID: its downloads are Apple's marketplace packages, not IPAs.
    var marketplaceID: String?

    enum CodingKeys: String, CodingKey {
        case name, bundleIdentifier, developerName, iconURL, version, versionDate, downloadURL, size, minOSVersion, versions,
             marketplaceID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.loose(.name)
        bundleIdentifier = c.loose(.bundleIdentifier)
        developerName = c.loose(.developerName)
        iconURL = c.loose(.iconURL)
        version = c.loose(.version)
        versionDate = c.loose(.versionDate)
        downloadURL = c.loose(.downloadURL)
        size = c.looseInt(.size)
        minOSVersion = c.loose(.minOSVersion)
        versions = c.lossyArray(RawVersion.self, .versions)
        marketplaceID = c.loose(.marketplaceID)
    }
}

struct RawVersion: Decodable, Sendable {
    var version: String?
    var buildVersion: String?
    var date: String?
    var downloadURL: String?
    var size: Int64?
    var minOSVersion: String?

    init(version: String?, buildVersion: String?, date: String?, downloadURL: String?, size: Int64?, minOSVersion: String?) {
        self.version = version
        self.buildVersion = buildVersion
        self.date = date
        self.downloadURL = downloadURL
        self.size = size
        self.minOSVersion = minOSVersion
    }

    enum CodingKeys: String, CodingKey { case version, buildVersion, date, downloadURL, size, minOSVersion }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = c.loose(.version)
        buildVersion = c.loose(.buildVersion)
        date = c.loose(.date)
        downloadURL = c.loose(.downloadURL)
        size = c.looseInt(.size)
        minOSVersion = c.loose(.minOSVersion)
    }
}

/// Decodes anything and keeps nothing: steps an unkeyed container past an element that couldn't be read.
private struct SkipValue: Decodable { init(from decoder: Decoder) throws {} }

extension KeyedDecodingContainer {
    /// A string, or a number as text; nil for anything else. Never throws.
    func loose(_ key: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? decodeIfPresent(Int64.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return String(d) }
        return nil
    }

    /// A whole number, or one written as text ("12598584", "12.5"); nil otherwise. Never throws.
    func looseInt(_ key: Key) -> Int64? {
        if let i = try? decodeIfPresent(Int64.self, forKey: key) { return i }
        if let d = try? decodeIfPresent(Double.self, forKey: key), d.isFinite, abs(d) < 9e18 { return Int64(d) }
        if let s = try? decodeIfPresent(String.self, forKey: key) {
            let t = s.trimmingCharacters(in: .whitespaces)
            if let i = Int64(t) { return i }
            if let d = Double(t), d.isFinite, abs(d) < 9e18 { return Int64(d) }
        }
        return nil
    }

    /// An array whose unreadable elements come back as nil instead of failing the whole array. nil when the key
    /// is missing or isn't an array.
    func lossyArray<T: Decodable>(_ type: T.Type, _ key: Key) -> [T?]? {
        guard var u = try? nestedUnkeyedContainer(forKey: key) else { return nil }
        var out: [T?] = []
        while !u.isAtEnd {
            if let v = try? u.decode(T.self) {
                out.append(v)
            } else {
                out.append(nil)
                // Step past the bad element; if even that fails, stop rather than loop forever.
                if (try? u.decode(SkipValue.self)) == nil { break }
            }
        }
        return out
    }
}
