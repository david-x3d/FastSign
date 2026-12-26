import Foundation

/// When to look for something new.
enum RefreshRules {
    /// While FastSign's open. A single source is asked less often, see `SourceRules.freshFor`.
    static let checkEvery: TimeInterval = 5 * 60
    /// If something couldn't be reached, try again sooner. Only twice though, it might be gone for good.
    static let retries: [TimeInterval] = [15, 60]
    /// An app is being signed or installed: it has the phone to itself.
    static let whileBusy: TimeInterval = 30
    /// In the background: the soonest iOS may wake FastSign. It picks the real time itself.
    static let backgroundEvery: TimeInterval = 60 * 60

    static func wait(afterFailures failures: Int) -> TimeInterval {
        failures > 0 && failures <= retries.count ? retries[failures - 1] : checkEvery
    }

    /// If the clock was put back, a time in the future counts as ages ago. Otherwise we'd never ask again.
    static func isDue(last: Date?, failed: Bool = false, age: TimeInterval, now: Date = .now) -> Bool {
        guard let last, !failed else { return true }
        let passed = now.timeIntervalSince(last)
        return passed < 0 || passed > age
    }

    /// How long an answer stays good. Some big sources can't say "nothing's changed", so asking means downloading all
    /// of it. Ask those a lot less. Pull to refresh always asks. `download` is how much it was last time.
    static func age(download: Int64?, conditional: Bool) -> TimeInterval {
        guard let download, download > 8 * 1024 * 1024 else { return SourceRules.freshFor }
        return conditional ? 60 * 60 : 6 * 60 * 60
    }

    /// Whoever signs FastSign can change its bundle ID, and this changes with it. So look it up in Info.plist.
    static func backgroundID(in info: [String: Any]?) -> String? {
        (info?["BGTaskSchedulerPermittedIdentifiers"] as? [String])?.first { $0.hasSuffix(".refresh") }
    }
}
