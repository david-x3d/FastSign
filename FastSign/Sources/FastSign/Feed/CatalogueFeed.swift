import Foundation

/// A catalogue that arrives as events: from its last saved copy first, then from its server.
///
/// FastSign's own store isn't part of this repository. Official builds add its client (Package.swift defines
/// OFFICIAL_BUILD when the files are there). Any other build has no store, only the sources people add.
protocol CatalogueFeed: Sendable {
    func restore(_ emit: @Sendable (FeedEvent) async -> Void) async
    /// Asks the server for anything new. Not forced, it may decide that it asked recently enough.
    func refresh(force: Bool, emit: @Sendable (FeedEvent) async -> Void) async throws(FeedFailure)
}

enum FeedEvent: Sendable {
    case index(FeedIndex)
    /// Every build, newest first. `complete` is false while they are still streaming in.
    case builds([CatalogueBuild], complete: Bool)
    /// What each app is, by group key.
    case apps([String: FeedAppLine])
}

enum FeedFailure: Error, Equatable {
    case unreachable
    case http(Int, String?)         // status, error code from the JSON body
    case packet(String)             // what is wrong with a file that arrived

    /// Plain line for the app, only when the user can act on it.
    var notice: String? {
        if case .http(401, "unknown_key") = self { return "Update FastSign to keep the catalogue current." }
        return nil
    }
}

enum OfficialFeed {
    #if OFFICIAL_BUILD
    static let isIncluded = true
    #else
    static let isIncluded = false
    #endif

    static func make() -> (any CatalogueFeed)? {
        #if OFFICIAL_BUILD
        FeedClient()
        #else
        nil
        #endif
    }
}
