import Foundation

/// A store, loaded bit by bit: first the copy we saved, then whatever's new.
///
/// My own store isn't in this repo. Official builds add it (see OFFICIAL_BUILD in Package.swift). Without it you
///  only have the sources you add.
protocol CatalogueFeed: Sendable {
    func restore(_ emit: @Sendable (FeedEvent) async -> Void) async
    /// Ask for anything new. Without `force` it can decide that it only just asked.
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
