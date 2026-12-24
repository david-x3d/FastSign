// User-added sources: links, limits and a tolerant parser. Reads everything Feather reads: AltStore
// sources and the "standard" (Feather) shape that lists one bundle ID many times (docs/SOURCES-FORMAT.md).
// Pure Foundation, no UIKit, so tools/sources-linux runs it on Linux. Nothing here logs a feed's content.

import Foundation

/// Limits for fetching a source. Most are a few KB to a couple of MB, but some list tens of thousands of apps in 300 MB.
enum SourceRules {
    /// Bigger than this and it isn't treated as a source.
    static let maxBytes = 512 * 1024 * 1024
    /// Idle timeout per request, and the most one fetch may take in all.
    static let requestTimeout: TimeInterval = 20
    static let totalTimeout: TimeInterval = 15 * 60
    /// A source that answered this recently isn't fetched again (pull to refresh always is).
    static let freshFor: TimeInterval = 15 * 60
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
        case .builtIn:
            #if OFFICIAL_BUILD
            "FastSign's own catalogue is already in."
            #else
            "FastSign's own catalogue only comes with the official app."
            #endif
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
        guard var components = URLComponents(string: token), let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty, host.contains(".") || host == "localhost"
        else { return .failure(.notALink) }
        if scheme == "http" { return .failure(.notHTTPS) }
        guard scheme == "https" else { return .failure(.notALink) }
        components.scheme = "https"
        components.host = host.lowercased()
        components.fragment = nil
        if components.path.isEmpty { components.path = "/" }
        guard let url = components.url else { return .failure(.notALink) }
        if isBuiltIn(url) { return .failure(.builtIn) }
        return .success(url)
    }

    struct Pasted: Equatable, Sendable {
        /// The link as it was pasted, for a row that has nothing better to call it.
        var text: String
        var result: Result<URL, SourceProblem>
    }

    /// The most links one paste may add.
    static let mostAtOnce = 50

    /// Every link in pasted text, each source once, in order: a list with one per line, a chat message, or a file's
    /// JSON array. Words around the links are ignored; a line that is only "example.com/repo.json" counts.
    static func all(in text: String) -> [Pasted] {
        let glued = "[,;|\"'<>\\[\\](){}]+(?=(?:https?|" + schemes.sorted().joined(separator: "|") + ")://)"
        let spaced = text.replacingOccurrences(of: glued, with: " ", options: [.regularExpression, .caseInsensitive])
        let edges = CharacterSet(charactersIn: "\"'<>[](){},;|")
        var out: [Pasted] = []
        var seen = Set<String>()
        for line in spaced.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: edges) }.filter { !$0.isEmpty }
            let links = words.contains { $0.contains("://") } ? words.filter { $0.contains("://") }
                : words.count == 1 && words[0].contains(".") ? words : []
            for link in links {
                let result = parse(link)
                let known: String
                if case .success(let url) = result { known = key(url) } else { known = link }
                guard seen.insert(known).inserted else { continue }
                out.append(Pasted(text: link, result: result))
                if out.count == mostAtOnce { return out }
            }
        }
        return out
    }

    /// Two addresses for the same source: host, path without a trailing slash, and query.
    static func key(_ url: URL) -> String {
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        return (url.host?.lowercased() ?? "") + path + (url.query.map { "?" + $0 } ?? "")
    }

    static func isBuiltIn(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "fastsign.dev" || host == "www.fastsign.dev"
    }

    /// The first word that looks like a link: "Add my repo: https://x/y.json" -> the link.
    private static func firstLinkToken(_ text: String) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
        let picked = words.first(where: { $0.contains("://") }) ?? (words.count == 1 ? words[0] : nil)
        guard var token = picked else { return nil }
        // Punctuation from a sentence or a chat message.
        while let last = token.last, "\"'<>).,;".contains(last) { token.removeLast() }
        while let first = token.first, "\"'<(".contains(first) { token.removeFirst() }
        return token.isEmpty ? nil : token
    }

    /// The address inside another app's link: after `url=`, `addRepo=`, `source/`, or else the first http(s).
    private static func innerAddress(_ link: String, after start: String.Index) -> String? {
        let rest = link[start...]
        var raw: Substring?
        for marker in ["url=", "addrepo=", "repo=", "source/", "add-source/", "addsource/"] {
            if let found = rest.range(of: marker, options: .caseInsensitive) {
                raw = rest[found.upperBound...]
                break
            }
        }
        if raw == nil, let found = rest.range(of: "http", options: .caseInsensitive) {
            raw = rest[found.lowerBound...]
        }
        guard var inner = raw.map(String.init), !inner.isEmpty else { return nil }
        let lower = inner.lowercased()
        if lower.hasPrefix("http%3a") || lower.hasPrefix("https%3a") {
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
struct SkippedApp: Error, Hashable, Sendable {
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
    /// Those rows in order, until they have been grouped with the rest of the catalogue.
    var page: SourcePage
    /// The same download listed more than once: kept once.
    var repeatedLinks: Int

    init(name: String, identifier: String?, iconURL: URL?, builds: [CatalogueBuild], skipped: [SkippedApp], repeatedLinks: Int = 0) {
        self.name = name
        self.identifier = identifier
        self.iconURL = iconURL
        self.builds = builds
        self.skipped = skipped
        self.repeatedLinks = repeatedLinks
        let groups = Grouping.groups(builds)
        rows = SourceParse.rows(builds, groups: groups)
        page = SourcePage(rows: rows, groups: groups)
    }

    /// Apps FastSign offers from this source, as its page lists them: one per app and build line.
    var appCount: Int { rows.count }
}

enum SourceParse {
    /// Parse a fetched source. A bad app is skipped and flagged, never the source. Throws only when the file
    /// isn't an AltStore source at all (too big, not JSON, no `apps` list).
    /// `sourceID` marks every build as this source's (CatalogueBuild.sourceID).
    static func parse(_ data: Data, sourceURL: URL, sourceID: String) throws(SourceProblem) -> ParsedSource {
        try parse(SourceFile(data), sourceURL: sourceURL, sourceID: sourceID)
    }

    static func parse(_ file: SourceFile, sourceURL: URL, sourceID: String) throws(SourceProblem) -> ParsedSource {
        guard file.count <= SourceRules.maxBytes else { throw .tooBig }
        if let encoding = wideEncoding(file.data) {
            guard let text = String(data: file.data, encoding: encoding) else { throw .notASource }
            return try parse(Data(text.utf8), sourceURL: sourceURL, sourceID: sourceID)
        }
        let wanted = RawSource.CodingKeys.self
        guard let scan = file.data.withUnsafeBytes({ SourceScan($0, wanted: [wanted.name.rawValue, wanted.identifier.rawValue, wanted.iconURL.rawValue]) }),
              let places = scan.apps else { throw .notASource }
        let doc = RawSource(file, scan.fields)
        let name = shortLabel(doc.name) ?? sourceURL.host ?? sourceURL.absoluteString

        let read = batches(places).parallelMap { apps(in: $0, places: places, file: file, sourceName: name, sourceURL: sourceURL, sourceID: sourceID) }
        var builds: [CatalogueBuild] = []
        builds.reserveCapacity(places.count)
        var skipped: [SkippedApp] = []
        var links = Set<String>(minimumCapacity: places.count)   // downloads already kept: the same file listed twice is one build
        var repeated = 0
        for result in read.joined() {
            switch result {
            case .success(let build):
                // The same bundle ID listed again (a tweak, an older version, another name) is another build, as in
                // Feather; the catalogue's build lines decide what a row shows and what an update moves to.
                if links.insert(build.id).inserted { builds.append(build) } else { repeated += 1 }
            case .failure(let app): skipped.append(app)
            }
        }
        return ParsedSource(name: name, identifier: shortLabel(doc.identifier), iconURL: httpsURL(doc.iconURL),
                            builds: builds, skipped: skipped, repeatedLinks: repeated)
    }

    /// Which UTF-16 the file is in, as JSON may be; nil for UTF-8, as nearly all of it is.
    private static func wideEncoding(_ data: Data) -> String.Encoding? {
        let start = Array(data.prefix(2))
        guard start.count == 2 else { return nil }
        if start == [0xFF, 0xFE] || start == [0xFE, 0xFF] { return .utf16 }   // says which itself
        if start[0] == 0 { return .utf16BigEndian }
        return start[1] == 0 ? .utf16LittleEndian : nil
    }

    /// Neighbouring apps, a few hundred KB at a time: what one core decodes in one go.
    private static func batches(_ places: [Range<Int>]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var first = 0
        while first < places.count {
            var next = first + 1
            while next < places.count, next - first < 128, places[next].upperBound - places[first].lowerBound < 256 * 1024 { next += 1 }
            out.append(first..<next)
            first = next
        }
        return out
    }

    private static func apps(in batch: Range<Int>, places: [Range<Int>], file: SourceFile, sourceName: String, sourceURL: URL,
                             sourceID: String) -> [Result<CatalogueBuild, SkippedApp>] {
        let decoder = JSONDecoder()
        var raw = (try? decoder.decode([LossyApp].self, from: file.list(places[batch.lowerBound].lowerBound..<places[batch.upperBound - 1].upperBound)))?.map(\.app)
        // One of them isn't even JSON: only that one is lost.
        if raw?.count != batch.count { raw = batch.map { (try? decoder.decode([LossyApp].self, from: file.list(places[$0])))?.first?.app } }
        var icons: [String: URL?] = [:]
        return zip(batch, raw ?? []).map { position, app in
            let fallbackName = "App \(position + 1)"
            guard let app else { return .failure(SkippedApp(name: fallbackName, reason: .unreadable)) }
            let place = places[position]
            let words = SourceWords(file: file, start: place.lowerBound, length: place.count,
                                    hasAbout: !(app.subtitle ?? "").isEmpty || !(app.localizedDescription ?? "").isEmpty,
                                    hasNote: app.versions?.contains { !($0?.localizedDescription ?? "").isEmpty } == true)
            // Many apps share an icon.
            let icon = app.iconURL.flatMap { text in
                if let known = icons[text] { return known }
                let url = httpsURL(text)
                icons[text] = .some(url)
                return url
            }
            return build(from: app, icon: icon, words: words.hasAbout || words.hasNote ? words : nil,
                         sourceName: sourceName, sourceURL: sourceURL, sourceID: sourceID)
                .mapError { SkippedApp(name: label(app.name) ?? label(app.bundleIdentifier) ?? fallbackName, reason: $0) }
        }
    }

    /// One row per app and build line: the newest build on each line (AppGroup's rule: tweaks are lines of their
    /// own, a line's newest version wins), in the source's order. Lines are worked out from this source alone; the
    /// catalogue may still point a row at a newer build on the same line from elsewhere (AppGroup.freshest(like:)).
    static func rows(_ builds: [CatalogueBuild]) -> [CatalogueBuild] { rows(builds, groups: Grouping.groups(builds)) }

    static func rows(_ builds: [CatalogueBuild], groups: [String: AppGroup]) -> [CatalogueBuild] {
        guard builds.count > 1 else { return builds }
        var picked = Set<String>()
        for group in groups.values {
            for line in group.lineNames {
                if let newest = group.newest(onLine: line.line) { picked.insert(newest.id) }
            }
        }
        var seen = Set<String>()
        return builds.filter { picked.contains($0.id) && seen.insert($0.id).inserted }
    }

    /// One app's newest build: the highest version (then build number, then date) among its `versions`, or the
    /// legacy top-level fields when it has none.
    static func build(from app: RawApp, icon: URL?, words: SourceWords?, sourceName: String, sourceURL: URL,
                      sourceID: String) -> Result<CatalogueBuild, SkippedApp.Reason> {
        guard let bundleID = label(app.bundleIdentifier), !(isPlain(bundleID) ? bundleID.utf8.contains(0x20) : bundleID.contains(where: \.isWhitespace)) else { return .failure(.noBundleID) }
        if label(app.marketplaceID) != nil { return .failure(.marketplace) }
        let best: RawVersion, downloadURL: URL
        switch newest(of: app) {
        case .success(let found): (best, downloadURL) = found
        case .failure(let reason): return .failure(reason)
        }
        let name = label(app.name)
        let buildNumber = label(best.buildVersion)
        let date = day(best.date)
        return .success(CatalogueBuild(
            rawName: name ?? bundleID,
            bundleID: bundleID,
            developer: label(app.developerName) ?? "",
            version: label(best.version) ?? label(app.version) ?? "",
            date: date.isEmpty ? day(app.versionDate) : date,
            size: positive(best.size) ?? positive(app.size),
            minOS: label(best.minOSVersion) ?? label(app.minOSVersion) ?? minOS(inName: app.name),
            iconURL: icon,
            downloadURL: downloadURL,
            sourceName: sourceName,
            sourceURL: sourceURL,
            facts: buildNumber.map { BuildFacts(build: $0) },
            sourceID: sourceID,
            words: words))
    }

    private static func newest(of app: RawApp) -> Result<(RawVersion, URL), SkippedApp.Reason> {
        var candidates = (app.versions ?? []).compactMap { $0 }
        if candidates.isEmpty || !candidates.contains(where: { label($0.downloadURL) != nil }) {
            candidates = [RawVersion(version: app.version, buildVersion: nil, date: app.versionDate, downloadURL: app.downloadURL,
                                     size: app.size, minOSVersion: app.minOSVersion, localizedDescription: nil)]
        }
        let withLink = candidates.filter { label($0.downloadURL) != nil }
        guard !withLink.isEmpty else { return .failure(.noDownload) }
        var best: (version: RawVersion, url: URL)?
        for version in withLink {
            if let best, compare(version, best.version) <= 0 { continue }
            if let url = httpsURL(version.downloadURL) { best = (version, url) }
        }
        return best.map { .success(($0.version, $0.url)) } ?? .failure(.notHTTPS)
    }

    /// What the source says about an app and about its newest version (SourceWords).
    static func words(of app: RawApp) -> (about: String?, note: String?) {
        let about = SourceNotes.about(subtitle: app.subtitle, description: app.localizedDescription)
        guard case .success(let best) = newest(of: app), let note = SourceNotes.note(best.0.localizedDescription) else { return (about, nil) }
        if let about, SourceNotes.same(note, about) { return (about, nil) }
        return (about, note)
    }

    private static func positive(_ size: Int64?) -> Int64? {
        size.flatMap { $0 > 0 ? $0 : nil }
    }

    private static func compare(_ a: RawVersion, _ b: RawVersion) -> Int {
        VersionOrder.compare(version: label(a.version) ?? "", build: label(a.buildVersion), date: day(a.date),
                             version: label(b.version) ?? "", build: label(b.buildVersion), date: day(b.date))
    }

    /// The minimum iOS a standard source writes into the name instead of minOSVersion: "YouTube Plus (iOS15+)",
    /// "RyukGram (No Plugins, iOS 16)", "ASJTube (2.1 - iOS 16+ Support)" -> "15.0", "16.0", "16.0". The engine
    /// checks the real one inside the IPA; this lets pre-flight say so before the download.
    static func minOS(inName name: String?) -> String? {
        guard let name, PlainText(name)?.contains("ios") ?? true,
              let match = name.range(of: #"(?i)(?<![a-z])ios\s?\d{2}(?:\.\d)?\s*(?:\+|(?=[),]))"#, options: .regularExpression)
        else { return nil }
        let digits = name[match].split(whereSeparator: { !$0.isNumber })
        guard let major = digits.first.flatMap({ Int($0) }), (9...40).contains(major) else { return nil }
        return "\(major).\(digits.count > 1 ? String(digits[1]) : "0")"
    }

    /// A date as yyyy-MM-dd, or "" when it can't be read. Sources write "2026-12-01T10:00:00Z", "2026-1-5" and
    /// Unix seconds (Feather reads all three); anything else ("unknown") would sort above every real date.
    static func day(_ text: String?) -> String {
        guard let text = label(text) else { return "" }
        if let day = plainDay(text) { return day }
        let parts = text.prefix(10).split(separator: "-", maxSplits: 2).map { $0.prefix { $0.isNumber } }
        if parts.count == 3, parts[0].count == 4, (1...2).contains(parts[1].count), (1...2).contains(parts[2].count),
           let month = Int(parts[1]), let day = Int(parts[2]), (1...12).contains(month), (1...31).contains(day) {
            return parts[0] + "-" + (month < 10 ? "0" : "") + String(month) + "-" + (day < 10 ? "0" : "") + String(day)
        }
        if let seconds = Double(text), seconds > 1e8, seconds < 1e11 {
            return FeedRules.utcDay(Date(timeIntervalSince1970: seconds))
        }
        return ""
    }

    /// The day when it's already written in full ("2026-12-01T10:00:00Z"), as nearly all are.
    private static func plainDay(_ text: String) -> String? {
        let bytes = text.utf8.prefix(10)
        guard bytes.count == 10 else { return nil }
        var digits: [Int] = []
        for (i, byte) in bytes.enumerated() {
            if i == 4 || i == 7 {
                guard byte == UInt8(ascii: "-") else { return nil }
            } else {
                guard PlainText.isDigit(byte) else { return nil }
                digits.append(Int(byte) - 0x30)
            }
        }
        guard (1...12).contains(digits[4] * 10 + digits[5]), (1...31).contains(digits[6] * 10 + digits[7]) else { return nil }
        return text.utf8.count == 10 ? text : String(Substring(bytes))
    }

    /// Printable ASCII with nothing to trim: most of what a source says.
    private static func isPlain(_ text: String) -> Bool {
        text.utf8.first.map { $0 > 0x20 } == true && text.utf8.last.map { $0 > 0x20 } == true && text.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
    }

    /// Trimmed, single-line, capped; nil when empty.
    static func label(_ text: String?) -> String? {
        guard let text else { return nil }
        if text.utf8.count <= SourceRules.maxNameLength * 4, isPlain(text) { return text }
        var line = text.split(whereSeparator: { $0.isNewline }).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if line.count > SourceRules.maxNameLength * 4 { line = String(line.prefix(SourceRules.maxNameLength * 4)) }
        return line.isEmpty ? nil : line
    }

    /// Source names are labels: capped at SourceRules.maxNameLength.
    static func shortLabel(_ text: String?) -> String? {
        label(text).map { $0.count > SourceRules.maxNameLength ? String($0.prefix(SourceRules.maxNameLength)) : $0 }
    }

    static func httpsURL(_ text: String?) -> URL? {
        guard let raw = text else { return nil }
        let text = isPlain(raw) ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              let url = URL(string: text)
                ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

// MARK: - Descriptions

/// A source's own words about an app and a version, lightly cleaned: links, @ signs, emoji, invisible characters
/// and FastSign's own repo footers go, long dashes become hyphens, and the text is cut at a sentence. Sources
/// write for a list, so nothing more is rewritten.
enum SourceNotes {
    static let aboutLimit = 320
    static let noteLimit = 600

    /// The subtitle, else the first paragraph of the description.
    static func about(subtitle: String?, description: String?) -> String? {
        if let line = SourceParse.label(subtitle).map(clean), !line.isEmpty { return clip(line, aboutLimit) }
        guard let text = description.map(clean), !text.isEmpty else { return nil }
        let first = text.components(separatedBy: "\n\n").first ?? text
        return clip(first.replacingOccurrences(of: "\n", with: " "), aboutLimit)
    }

    /// A version's notes.
    static func note(_ text: String?) -> String? {
        guard let text = text.map(clean), !text.isEmpty else { return nil }
        return clip(text, noteLimit)
    }

    /// Whether two texts say the same, ignoring case, spacing and punctuation.
    static func same(_ a: String, _ b: String) -> Bool {
        func letters(_ text: String) -> String { String(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init)) }
        let left = letters(a), right = letters(b)
        return !left.isEmpty && (left == right || left.hasPrefix(right) || right.hasPrefix(left))
    }

    // FastSign's own repos end every description with two footers: who runs FastSign and a link, and where to be
    // told about updates. Matched by shape, so the names in them never need to be spelt out here.
    private static let footers = [
        #"(?im)^[^\S\n]*FastSign is operated by [^\n]*\n[^\S\n]*The easy way to sideload:?[^\n]*$"#,
        #"(?im)^[^\S\n]*Get pinged when any of your tweaks update\.[^\n]*(?:\n[^\S\n]*\S*discord\.gg\S*)?[^\S\n]*$"#,
    ]
    private static let replacements: [(String, String)] = [
        // Markdown, which many repos write release notes in: links keep their text, headings and emphasis lose
        // their marks, list items become bullets.
        (#"\[([^\]\n]+)\]\([^)\n]*\)"#, "$1"),
        (#"(?m)^[ \t]*#{1,6}[ \t]+"#, ""),
        (#"(?m)^[ \t]*[-*+][ \t]+"#, "\u{2022} "),
        (#"\*\*([^*\n]+)\*\*|__([^_\n]+)__"#, "$1$2"),
        (#"`([^`\n]+)`"#, "$1"),
        (#"(?i)\b(?:https?://|www\.)\S+"#, ""),                          // links
        (#"(?i)\b(?:t\.me|discord\.gg)/\S+"#, ""),
        (#"(?<![\w.])@(\w{2,32})"#, "$1"),                                 // @handles keep their name
        (#"[ \t]*(?:\x{2014}|--)[ \t]*"#, " - "),                               // long dashes
        (#"[\x{200B}-\x{200F}\x{2060}\x{FEFF}\x{00AD}]"#, ""),          // invisible characters
        (#"[\x{1F000}-\x{1FAFF}\x{2600}-\x{27BF}\x{FE0F}\x{20E3}]"#, ""),  // emoji
    ]

    static func clean(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for pattern in footers { text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression) }
        for (pattern, replacement) in replacements {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        // Tidy lines; at most one blank line between paragraphs.
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            let tidy = line.replacingOccurrences(of: #"[ \t\x{00A0}]{2,}"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if tidy.isEmpty {
                if let last = lines.last, !last.isEmpty { lines.append("") }
            } else if tidy.rangeOfCharacter(from: .alphanumerics) != nil {
                lines.append(tidy)
            }
        }
        while lines.last == "" { lines.removeLast() }
        return withoutAppleIDAdvice(lines.joined(separator: "\n"))
    }

    // Advice for Apple ID signers ("Use the No Plugins build if you use SideStore", "Does not work with
    // AltStore") doesn't apply in FastSign, which signs with a certificate: those sentences go.
    private static let appleIDAdvice = try! NSRegularExpression(
        pattern: #"(?i)side ?store|alt ?store|sideloadly|apple ?id|free (?:developer )?account"#)

    static func withoutAppleIDAdvice(_ text: String) -> String {
        guard appleIDAdvice.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else { return text }
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            guard !line.isEmpty else {
                if let last = lines.last, !last.isEmpty { lines.append("") }
                continue
            }
            let sentences = line.replacingOccurrences(of: #"([.!?]+)\s+"#, with: "$1\n", options: .regularExpression)
                .components(separatedBy: "\n")
                .filter { appleIDAdvice.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) == nil }
            let kept = sentences.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if kept.rangeOfCharacter(from: .alphanumerics) != nil { lines.append(kept) }
        }
        while lines.last == "" { lines.removeLast() }
        while lines.first == "" { lines.removeFirst() }
        return lines.joined(separator: "\n")
    }

    /// At most `limit` characters: cut at a line, then a sentence, then a word with an ellipsis.
    static func clip(_ text: String, _ limit: Int) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > limit else { return text }
        let head = String(text.prefix(limit))
        let floor = limit / 2
        if let cut = head.lastIndex(of: "\n"), head.distance(from: head.startIndex, to: cut) >= floor {
            return String(head[..<cut]).trimmingCharacters(in: .whitespaces)
        }
        var end: String.Index?
        var index = head.startIndex
        while index < head.endIndex {
            let next = head.index(after: index)
            if ".!?\u{2026}".contains(head[index]), next == head.endIndex || head[next].isWhitespace { end = next }
            index = next
        }
        if let end, head.distance(from: head.startIndex, to: end) >= floor { return String(head[..<end]) }
        var cut = head.endIndex
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) >= floor { cut = space }
        else { cut = head.index(before: head.endIndex) }
        return String(head[..<cut]).trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-")) + "\u{2026}"
    }
}

// MARK: - Raw shapes (every field optional and loosely typed)

/// The parts of a source itself that FastSign reads. News and featured apps are ignored.
struct RawSource: Decodable, Sendable {
    var name: String?
    var identifier: String?
    var iconURL: String?

    enum CodingKeys: String, CodingKey { case name, identifier, iconURL }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = container.loose(.name)
        identifier = container.loose(.identifier)
        iconURL = container.loose(.iconURL)
    }

    /// From the fields a scan found. One that isn't JSON is left out.
    init(_ file: SourceFile, _ fields: [(key: String, value: Range<Int>)]) {
        func text(_ key: CodingKeys) -> String? {
            guard let place = fields.first(where: { $0.key == key.rawValue })?.value else { return nil }
            var object = Data(#"{"\#(key.rawValue)":"#.utf8)
            object.append(file.data[file.data.startIndex + place.lowerBound ..< file.data.startIndex + place.upperBound])
            object.append(UInt8(ascii: "}"))
            guard let source = try? JSONDecoder().decode(RawSource.self, from: object) else { return nil }
            return switch key { case .name: source.name; case .identifier: source.identifier; case .iconURL: source.iconURL }
        }
        (name, identifier, iconURL) = (text(.name), text(.identifier), text(.iconURL))
    }
}

/// An app as a source lists it. Permissions and screenshots are ignored.
struct RawApp: Decodable, Sendable {
    var name: String?
    var bundleIdentifier: String?
    var developerName: String?
    var iconURL: String?
    var subtitle: String?
    var localizedDescription: String?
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
             marketplaceID, subtitle, localizedDescription
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = container.loose(.name)
        bundleIdentifier = container.loose(.bundleIdentifier)
        developerName = container.loose(.developerName)
        iconURL = container.loose(.iconURL)
        subtitle = container.loose(.subtitle)
        localizedDescription = container.loose(.localizedDescription)
        version = container.loose(.version)
        versionDate = container.loose(.versionDate)
        downloadURL = container.loose(.downloadURL)
        size = container.looseInt(.size)
        minOSVersion = container.loose(.minOSVersion)
        versions = container.lossyArray(RawVersion.self, .versions)
        marketplaceID = container.loose(.marketplaceID)
    }
}

struct RawVersion: Decodable, Sendable {
    var version: String?
    var buildVersion: String?
    var date: String?
    var downloadURL: String?
    var size: Int64?
    var minOSVersion: String?
    var localizedDescription: String?

    init(version: String?, buildVersion: String?, date: String?, downloadURL: String?, size: Int64?, minOSVersion: String?,
         localizedDescription: String?) {
        self.version = version
        self.buildVersion = buildVersion
        self.date = date
        self.downloadURL = downloadURL
        self.size = size
        self.minOSVersion = minOSVersion
        self.localizedDescription = localizedDescription
    }

    enum CodingKeys: String, CodingKey { case version, buildVersion, date, downloadURL, size, minOSVersion, localizedDescription }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = container.loose(.version)
        buildVersion = container.loose(.buildVersion)
        date = container.loose(.date)
        downloadURL = container.loose(.downloadURL)
        size = container.looseInt(.size)
        minOSVersion = container.loose(.minOSVersion)
        localizedDescription = container.loose(.localizedDescription)
    }
}

/// Decodes anything and keeps nothing: steps an unkeyed container past an element that couldn't be read.
private struct SkipValue: Decodable { init(from decoder: Decoder) throws {} }

extension KeyedDecodingContainer {
    /// A string, or a number as text; nil for anything else. Never throws.
    func loose(_ key: Key) -> String? {
        if let string = try? decodeIfPresent(String.self, forKey: key) { return string }
        if let int = try? decodeIfPresent(Int64.self, forKey: key) { return String(int) }
        if let double = try? decodeIfPresent(Double.self, forKey: key) { return String(double) }
        return nil
    }

    /// A whole number, or one written as text ("12598584", "12.5"); nil otherwise. Never throws.
    func looseInt(_ key: Key) -> Int64? {
        if let int = try? decodeIfPresent(Int64.self, forKey: key) { return int }
        if let double = try? decodeIfPresent(Double.self, forKey: key) { return Self.whole(double) }
        if let string = try? decodeIfPresent(String.self, forKey: key) {
            let text = string.trimmingCharacters(in: .whitespaces)
            if let int = Int64(text) { return int }
            if let double = Double(text) { return Self.whole(double) }
        }
        return nil
    }

    private static func whole(_ value: Double) -> Int64? {
        value.isFinite && abs(value) < 9e18 ? Int64(value) : nil
    }

    /// An array whose unreadable elements come back as nil instead of failing the whole array. nil when the key
    /// is missing or isn't an array.
    func lossyArray<T: Decodable>(_ type: T.Type, _ key: Key) -> [T?]? {
        guard var items = try? nestedUnkeyedContainer(forKey: key) else { return nil }
        var out: [T?] = []
        while !items.isAtEnd {
            if let value = try? items.decode(T.self) {
                out.append(value)
            } else {
                out.append(nil)
                // Step past the bad element; if even that fails, stop rather than loop forever.
                if (try? items.decode(SkipValue.self)) == nil { break }
            }
        }
        return out
    }
}
