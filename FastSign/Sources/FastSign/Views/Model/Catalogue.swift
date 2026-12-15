import Foundation

/// One downloadable build from any source (FastSign catalogue or an AltStore-format repo).
struct CatalogueBuild: Codable, Hashable, Identifiable, Sendable {
    var id: String { downloadURL.absoluteString }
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

    var groupKey: String { bundleID.lowercased() }
}

/// All builds of one app, grouped by bundle ID, newest first.
struct AppGroup: Identifiable, Hashable, Sendable {
    var id: String                 // lowercased bundle ID
    var name: String               // clean app name
    var builds: [CatalogueBuild]   // newest first
    var iconURL: URL? { builds.first(where: { $0.iconURL != nil })?.iconURL }
    var newest: CatalogueBuild { builds[0] }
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
        var s = raw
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
    static func variant(_ build: CatalogueBuild, groupName: String) -> String? {
        if let note = build.pickNote, let first = note.components(separatedBy: " · ").first, !first.isEmpty {
            return first
        }
        let clean = stripSourceSuffix(build.rawName, source: build.sourceName)
        if clean.caseInsensitiveCompare(groupName) == .orderedSame { return nil }
        let prefixParen = groupName + " ("
        if clean.hasPrefix(prefixParen), clean.hasSuffix(")") {
            return String(clean.dropFirst(prefixParen.count).dropLast())
        }
        if clean.lowercased().hasPrefix(groupName.lowercased() + " ") {
            return String(clean.dropFirst(groupName.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        return clean
    }
}

// MARK: - Versions

enum VersionOrder {
    static func parts(_ v: String) -> [Int] {
        v.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }
    /// true when a is newer than b.
    static func newer(_ a: String, than b: String) -> Bool {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

// MARK: - Grouping

enum Grouping {
    static func groups(_ builds: [CatalogueBuild]) -> [String: AppGroup] {
        var byKey: [String: [CatalogueBuild]] = [:]
        var seen = Set<String>()
        for b in builds where seen.insert(b.id).inserted {
            byKey[b.groupKey, default: []].append(b)
        }
        var out: [String: AppGroup] = [:]
        out.reserveCapacity(byKey.count)
        for (key, list) in byKey {
            let sorted = list.sorted { l, r in
                if l.date != r.date { return l.date > r.date }
                return VersionOrder.newer(l.version, than: r.version)
            }
            out[key] = AppGroup(id: key, name: NameCleaner.groupName(sorted), builds: sorted)
        }
        return out
    }
}
