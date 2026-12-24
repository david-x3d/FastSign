// What FastSign's own catalogue feed says about apps and builds. Pure and platform-neutral (tested in tools/feed-linux).

import Foundation

/// One build. Unknown fields are absent, never null.
struct FeedRow: Codable, Hashable, Sendable {
    struct Extension: Codable, Hashable, Sendable {
        var name: String?
        var bundleID: String?
        var point: String?
    }
    struct Nested: Codable, Hashable, Sendable {
        var name: String?
        var bundleID: String?
    }
    struct Slice: Codable, Hashable, Sendable {
        var arch: String?
        var encrypted: Bool?
    }

    var id: String
    var displayName: String?
    var tweak: String?
    var bundleID: String?
    var app: String?
    var version: String?
    var date: String?
    var ts: Int64?
    var dev: String?
    /// The build's own note, already cleaned by the server ("" when there is nothing to say).
    var desc: String?
    /// Optional unified FastSign overview for this build, replacing About + This build on the fly.
    var overview: String?
    var hosted: String?
    var ipa: String?
    var icon: String?
    var source: String?
    var size: Int64?
    var category: String?
    var ipaBundleID: String?
    var build: String?
    var minOS: String?
    var sha256: String?
    var unpacked: Int64?
    var encrypted: Bool?
    var arm64e: Bool?
    var slices: [Slice]?
    var tweaks: [String]?
    /// Canonical fork identities by injected filename key (spotifyglass, eeveespotify, bhtwitter).
    var tweakIds: [String: String]?
    /// Whether the app page suggests installing under the profile's certificate ID. Absent: client default.
    var suggestCertificateID: Bool?
    var patched: Bool?
    var injected: [String]?
    var extensions: [Extension]?
    var watch: Nested?
    var appClip: Nested?
    var deviceFamily: [Int]?
    var capabilities: [String]?
    // Index lists only.
    var pickName: String?
    var pickNote: String?
    var downloads: Int?
    // Tombstones in since/ files.
    var removed: String?

    /// `encrypted` for the code today's devices run. The feed's own counts every slice, and decrypting tools often
    /// leave the 32-bit one encrypted, which no device from iOS 11 on loads.
    var runsEncrypted: Bool? {
        let wide = slices?.filter { $0.arch?.hasPrefix("arm64") == true } ?? []
        return wide.isEmpty ? encrypted : wide.contains { $0.encrypted == true }
    }
}

/// The front page: picks, trending and the newest builds, with where the rest of the feed is.
struct FeedIndex: Codable, Sendable {
    var v: Int
    var generated: String
    var feedVersion: String
    var count: Int
    var hostedBase: String?
    var all: String?
    var deltas: [String]?
    var delta: String?
    var categories: [[String]]?
    var picks: [FeedRow]?
    var trending: [FeedRow]?
    var newest: [FeedRow]?
    /// The file of app lines (FeedAppLine) and its version.
    var apps: String?
    var appsVersion: String?
}

enum FeedRules {
    static func parseDate(_ iso: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: iso) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: iso)
    }

    /// UTC day of an ISO timestamp, "YYYY-MM-DD".
    static func utcDay(_ iso: String) -> String? {
        parseDate(iso).map { utcDay($0) }
    }

    /// UTC day of a date, "YYYY-MM-DD".
    static func utcDay(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }
}

/// What an app is, keyed like AppGroup (`app`, lower-cased).
struct FeedAppLine: Codable, Hashable, Sendable {
    var app: String
    var about: String?
    /// "appstore" (the App Store description's opening), "build" (the app's own builds' text), or a custom FastSign source.
    var aboutSource: String?
    /// Optional unified FastSign overview for the app, replacing About + This build on the fly.
    var overview: String?
    var storeID: Int64?
    var genre: String?
    var seller: String?
    /// The storefront the details come from, only when it isn't the US one.
    var country: String?
}

/// What the app page says the app is.
struct AppAbout: Hashable, Sendable {
    var text: String
    /// The App Store's own words, shown with an attribution and a link to the store.
    var fromAppStore: Bool
    /// Written by FastSign as a unified overview (suppresses raw uploader notes and App Store attribution).
    var isCustom: Bool = false
    var storeID: Int64?
    var genre: String?
    var seller: String?

    /// The attribution line beside the heading; nil for FastSign's own or a repo's words.
    var sourceLabel: String? { fromAppStore ? "From the App Store" : nil }

    var storeURL: URL? { storeID.flatMap { URL(string: "https://apps.apple.com/app/id\($0)") } }

    /// The feed's line for the app first; else the text a user-added source gives the app (its newest build that
    /// has some). `builds` newest first, as AppGroup holds them.
    static func resolve(line: FeedAppLine?, builds: [CatalogueBuild]) -> AppAbout? {
        if let line, let overview = line.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !overview.isEmpty {
            return AppAbout(text: overview, fromAppStore: false, isCustom: true, storeID: line.storeID,
                            genre: line.genre, seller: line.seller)
        }
        if let line, let text = line.about, !text.isEmpty {
            let source = line.aboutSource?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let custom = source != nil && !source!.isEmpty && source != "appstore" && source != "build"
            return AppAbout(text: text, fromAppStore: source == "appstore", isCustom: custom, storeID: line.storeID,
                            genre: line.genre, seller: line.seller)
        }
        if let text = builds.lazy.compactMap({ $0.about }).first(where: { !$0.isEmpty }) {
            return AppAbout(text: text, fromAppStore: false, isCustom: false, storeID: line?.storeID,
                            genre: line?.genre, seller: line?.seller)
        }
        return nil
    }
}
