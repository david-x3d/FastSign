import Foundation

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
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int64.self) { value = int }
        else if let double = try? container.decode(Double.self) { value = Int64(double) }
        else if let string = try? container.decode(String.self) { value = Int64(string) }
        else { value = nil }
    }
}

enum FeedParse {
    static func builds(from feed: AltSource, sourceURL: URL, fallbackSource: String?) -> [CatalogueBuild] {
        (feed.apps ?? []).compactMap { app in
            let latest = app.versions?.first
            guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty,
                  let link = latest?.downloadURL ?? app.downloadURL, let downloadURL = URL(string: link),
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
        guard let downloadURL = URL(string: link), let listed = row.bundleID, !listed.isEmpty else { return nil }
        let own = row.ipaBundleID.flatMap { $0.isEmpty ? nil : $0 }
        let inspected = row.slices != nil
        let known = { (list: [String]?) in list ?? (inspected ? [] : nil) }
        let facts = BuildFacts(
            build: row.build, ipaBundleID: row.ipaBundleID, sha256: row.sha256, encrypted: row.runsEncrypted, arm64e: row.arm64e,
            inspected: inspected, injected: known(row.injected), tweaks: row.tweaks, tweakIds: row.tweakIds,
            extensions: known(row.extensions?.compactMap { $0.name ?? $0.bundleID }),
            hasWatchApp: row.watch != nil ? true : (inspected ? false : nil),
            hasAppClip: row.appClip != nil ? true : (inspected ? false : nil),
            unpacked: row.unpacked, category: row.category, deviceFamily: row.deviceFamily, capabilities: row.capabilities,
            suggestCertificateID: row.suggestCertificateID)
        let name = (row.pickName ?? row.displayName).flatMap { $0.isEmpty ? nil : $0 }
        let developer = row.dev ?? ""
        return CatalogueBuild(
            rawName: row.tweak ?? name ?? listed,
            bundleID: own ?? listed,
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
            facts: facts,
            canonicalAppID: row.app.flatMap { $0.isEmpty ? nil : $0 },
            listedBundleID: own == nil ? nil : listed,
            note: row.desc.flatMap { $0.isEmpty ? nil : $0 },
            overview: row.overview.flatMap { $0.isEmpty ? nil : $0 })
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
