// What our own store says about apps and builds.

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
    /// One text about this build, instead of About and This build.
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
    /// Which fork a file belongs to, by its name (spotifyglass, eeveespotify, bhtwitter).
    var tweakIds: [String: String]?
    /// Whether to suggest the certificate's own ID. If it's not there we decide ourselves.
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

    /// Whether the part your iPhone actually runs is encrypted. Some tools leave the 32-bit part encrypted, but
    /// nothing since iOS 11 runs that.
    var runsEncrypted: Bool? {
        let wide = slices?.filter { $0.arch?.hasPrefix("arm64") == true } ?? []
        return wide.isEmpty ? encrypted : wide.contains { $0.encrypted == true }
    }
}

/// The front page: picks, what's popular, what's new, and where to find the rest.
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
    /// Where the text is from: "appstore", "build", or one of our sources.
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
    /// We wrote this one ourselves, so the uploader's notes aren't shown.
    var isCustom: Bool = false
    var storeID: Int64?
    var genre: String?
    var seller: String?

    /// The attribution line beside the heading; nil for FastSign's own or a repo's words.
    var sourceLabel: String? { fromAppStore ? "From the App Store" : nil }

    var storeURL: URL? { storeID.flatMap { URL(string: "https://apps.apple.com/app/id\($0)") } }

    /// What our store says first, otherwise the newest text from a source.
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
