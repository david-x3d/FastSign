import Foundation

// Model inputs the picker logic reads. The picker source itself is extracted unchanged from ConfigurePage.swift.
struct AppPageContext {
    let group: AppGroup
    let build: CatalogueBuild
}

struct BuildTweaks {
    let isEmpty: Bool
    init(_ build: CatalogueBuild) {
        isEmpty = (build.facts?.tweaks ?? []).isEmpty
    }
}

// Types Catalogue.swift and AltSourceParse.swift refer to from Contract.swift and FeedModel.swift.
struct AppInspection {
    var name: String
    var bundleID: String
    var version: String
    var build: String
    var minimumOS: String
    var sizeBytes: Int64
    var encrypted: Bool
    var injectedLibraries: [String]
    var extensions: [String]
    var iconPNG: Data?
}

struct FeedRow {
    struct Extension {
        var name: String?
        var bundleID: String?
    }
    struct Nested {
        var name: String?
        var bundleID: String?
    }
    struct Slice {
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
    var dev: String?
    var desc: String?
    var overview: String? = nil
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
    var runsEncrypted: Bool? { encrypted }
    var arm64e: Bool?
    var slices: [Slice]?
    var tweaks: [String]?
    var tweakIds: [String: String]?
    var suggestCertificateID: Bool?
    var injected: [String]?
    var extensions: [Extension]?
    var watch: Nested?
    var appClip: Nested?
    var deviceFamily: [Int]?
    var capabilities: [String]?
    var pickName: String?
    var pickNote: String?
}

/// SourceParse.day's fallback for dates written as seconds.
enum FeedRules {
    static func utcDay(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day())
    }
}
