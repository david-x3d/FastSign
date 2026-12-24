import Foundation

/// When the catalogue and the user's sources are checked again. Foundation only, so tools/sources-linux tests it.
enum RefreshRules {
    /// On screen: how often FastSign asks. A source is asked at most every `SourceRules.freshFor`.
    static let checkEvery: TimeInterval = 5 * 60
    /// After a check that couldn't reach something: sooner, twice, then as usual, so a source that has gone for good
    /// isn't asked for ever more often than the rest.
    static let retries: [TimeInterval] = [15, 60]
    /// An app is being signed or installed: it has the phone to itself.
    static let whileBusy: TimeInterval = 30
    /// In the background: the soonest iOS may wake FastSign. It picks the real time itself.
    static let backgroundEvery: TimeInterval = 60 * 60

    static func wait(afterFailures failures: Int) -> TimeInterval {
        failures > 0 && failures <= retries.count ? retries[failures - 1] : checkEvery
    }

    /// A time ahead of now (the iPhone's clock was put back) counts as long ago, or nothing would be asked until then.
    static func isDue(last: Date?, failed: Bool = false, age: TimeInterval, now: Date = .now) -> Bool {
        guard let last, !failed else { return true }
        let passed = now.timeIntervalSince(last)
        return passed < 0 || passed > age
    }

    /// How long a source's answer is good for. A big one that can't say "not modified" is a whole download each time, so
    /// it's asked much less often. Pull to refresh always asks.
    /// - download: how much came over the network the last time it sent its file.
    static func age(download: Int64?, conditional: Bool) -> TimeInterval {
        guard let download, download > 8 * 1024 * 1024 else { return SourceRules.freshFor }
        return conditional ? 60 * 60 : 6 * 60 * 60
    }

    /// The background check's name, from Info.plist's BGTaskSchedulerPermittedIdentifiers: whoever signs FastSign can
    /// change its bundle ID and this with it.
    static func backgroundID(in info: [String: Any]?) -> String? {
        (info?["BGTaskSchedulerPermittedIdentifiers"] as? [String])?.first { $0.hasSuffix(".refresh") }
    }
}
