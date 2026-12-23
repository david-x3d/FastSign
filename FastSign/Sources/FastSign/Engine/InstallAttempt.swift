import Foundation

// One install, kept on disk while it runs, so its report survives FastSign being closed (AttemptReport turns it
// into text). Foundation only, so tools/engine-linux can test it. Nothing here ever leaves the phone by itself.

/// Everything worth knowing about one Get. Team, App ID, certificate and profile IDs are kept whole here so two
/// copies can be compared; the report only ever shows short tags for them.
public struct InstallAttempt: Codable, Equatable, Sendable, Identifiable {
    /// How far it got. In order: a later stage is further.
    enum Stage: Int, Codable, Sendable, Comparable {
        case starting, downloading, preparing, signing, checking, openingPrompt, prompt, copying, installing
        static func < (a: Stage, b: Stage) -> Bool { a.rawValue < b.rawValue }

        var label: String {
            switch self {
            case .starting: "getting ready"
            case .downloading: "downloading"
            case .preparing: "preparing"
            case .signing: "signing"
            case .checking: "checking the signature"
            case .openingPrompt: "opening Apple's prompt"
            case .prompt: "waiting at Apple's prompt"
            case .copying: "iOS copying the app"
            case .installing: "installing to Home Screen"
            }
        }
    }

    enum Outcome: String, Codable, Sendable {
        case running
        case installed
        case failed
        case cancelled
        /// FastSign was closed (by the user, iOS or a crash) before the install ended.
        case interrupted
        /// It ended without the app landing, and the app was found on the phone later.
        case landedLate
    }

    /// A copy of the app: the one that was there, or the one being installed. nil fields are not known.
    struct Copy: Codable, Equatable, Sendable {
        var present: Bool?
        var version: String?
        var build: String?
        var teamID: String?
        var appID: String?               // the whole App ID it's signed as, never a wildcard
        var certificateID: String?
        var profileID: String?
        var kind: String?
        var expires: Date?
        var revoked: Bool?
        var deviceIncluded: Bool?
        var installedAt: Date?
    }

    public var id: UUID
    var startedAt: Date
    var lastAliveAt: Date
    var endedAt: Date?
    var stage: Stage = .starting
    var outcome: Outcome = .running
    var message: String?                 // what the screen said when it failed

    // Phone
    var model = ""
    var iOS = ""
    var fastSign = ""
    var freeBytes: Int64?

    // App
    var name = ""
    var bundleID = ""
    var signedBytes: Int64?
    var source = ""                      // "imported" or the download's host
    var customised = false

    var replacing = false
    var old = Copy()
    var new = Copy()

    // Hand-off to iOS
    var linkOpenedAt: Date?
    var firstRequestAt: Date?
    var lastByteAt: Date?
    var sentPercent = 0

    // What FastSign could see afterwards
    var checkScheme: String?
    var proxyWorks: Bool?
    var developerModeOn: Bool?           // true when proven, nil when FastSign can't tell
    var progressFirst: Double?
    var progressLast: Double?
    var progressGoneAt: Date?
    var timesAway = 0
    var askedToCloseAt: Date?
    var landedAt: Date?

    var lines: [String] = []

    init(id: UUID = UUID(), startedAt: Date = Date()) {
        self.id = id
        self.startedAt = startedAt
        lastAliveAt = startedAt
    }

    static let maxLines = 300
    static let maxLineBytes = 40_000

    /// Adds one step line. Over the limit the middle goes: the start says what it was, the end what went wrong.
    mutating func add(_ line: String) {
        lines.append(String(line.prefix(400)))
        while lines.count > Self.maxLines || (lines.count > 21 && lines.reduce(0) { $0 + $1.utf8.count } > Self.maxLineBytes) {
            lines.remove(at: 20)
        }
    }

    /// iOS had some or all of the app and FastSign stopped watching: it can still land.
    func mayStillLand(now: Date = Date()) -> Bool {
        (outcome == .failed || outcome == .interrupted) && stage >= .copying && checkScheme != nil
            && now.timeIntervalSince(startedAt) < Self.landingWindow
    }
    static let landingWindow: TimeInterval = 48 * 3600

    /// Whether an app installed with one profile would change its App ID when signed with `cert`. iOS won't install that
    /// over the copy that's there, whoever's it is.
    static func changesAppID(profile: String, team: String, to cert: Certificate, bundleID: String) -> Bool {
        let old = appID(profile: profile, team: team, bundleID: bundleID)
        let new = appID(profile: cert.applicationIdentifier, team: cert.teamID, bundleID: bundleID)
        return !old.isEmpty && !new.isEmpty && old != new
    }

    /// The App ID an app is signed as: a wildcard profile gives TEAM.<bundle ID>, an explicit one its own ID.
    /// A wildcard can cover only some IDs ("TEAM.com.*"), and iOS refuses an app signed as one outside it. Such an app
    /// gets an ID inside it ("TEAM.com.app.x.y"); as with an explicit profile, its bundle ID stays its own.
    static func appID(profile: String, team: String, bundleID: String) -> String {
        guard profile.hasSuffix("*") else { return profile }
        let own = "\(team).\(bundleID)", covered = String(profile.dropLast())
        return own.hasPrefix(covered) || !covered.hasPrefix(team + ".") ? own : covered + bundleID
    }
}

// MARK: - On disk

/// One small JSON file per attempt, the newest ten kept.
struct AttemptStore: Sendable {
    let folder: URL
    static let keep = 10

    private func file(_ attempt: InstallAttempt) -> URL { folder.appendingPathComponent(attempt.id.uuidString + ".json") }

    func save(_ attempt: InstallAttempt) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            #if canImport(Darwin)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var dir = folder
            try? dir.setResourceValues(values)
            #endif
        }
        guard let data = try? JSONEncoder().encode(attempt) else { return }
        try? data.write(to: file(attempt), options: .atomic)
    }

    /// Newest first. A file that can't be read is skipped.
    func all() -> [InstallAttempt] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(InstallAttempt.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    func prune() {
        let kept = Set(all().prefix(Self.keep).map { $0.id.uuidString + ".json" })
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where !kept.contains(file.lastPathComponent) { try? FileManager.default.removeItem(at: file) }
    }

    /// At launch nothing is running, so an attempt still marked as running was cut off.
    func closeInterrupted() {
        for var attempt in all() where attempt.outcome == .running {
            attempt.outcome = .interrupted
            attempt.endedAt = attempt.lastAliveAt
            save(attempt)
        }
    }

    /// Marks attempts whose app has turned up since, and returns them. `answers` asks iOS about a check scheme.
    func noteLateLandings(now: Date = Date(), answers: (String) -> Bool) -> [InstallAttempt] {
        var landed: [InstallAttempt] = []
        for var attempt in all() where attempt.mayStillLand(now: now) {
            guard let scheme = attempt.checkScheme, answers(scheme) else { continue }
            attempt.outcome = .landedLate
            attempt.landedAt = now
            save(attempt)
            landed.append(attempt)
        }
        return landed
    }

    /// Check schemes an unfinished install may still land with. Another app using one would look like that install.
    func reservedSchemes(now: Date = Date()) -> Set<String> {
        Set(all().filter { $0.mayStillLand(now: now) }.compactMap(\.checkScheme))
    }

    /// The first scheme no app answers, passing over reserved ones while there are others.
    static func freeScheme(_ schemes: [String], reserved: Set<String>, answers: (String) -> Bool) -> String? {
        let free = schemes.filter { !answers($0) }
        return free.first { !reserved.contains($0) } ?? free.first
    }
}

// MARK: - Nothing private in a log

/// Takes identities out of log lines before they're kept, and out of the finished report again.
struct LogScrubber: Sendable {
    var salt: String
    /// Team IDs, App IDs, certificate and profile IDs: shown as short tags.
    var ids: [String] = []
    /// The certificate holder's and team's names: removed.
    var names: [String] = []

    /// Four hex digits that only mean something next to another tag from the same phone.
    func tag(_ value: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in (salt + "|" + value).utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        hash ^= hash >> 32
        return "#" + String(format: "%04x", UInt32(truncatingIfNeeded: (hash ^ (hash >> 16)) & 0xffff))
    }

    func scrub(_ text: String) -> String {
        var text = text
        for name in Set(names).sorted(by: { $0.count > $1.count }) where name.count >= 3 {
            text = text.replacingOccurrences(of: name, with: "[name]", options: .caseInsensitive)
        }
        for id in Set(ids).sorted(by: { $0.count > $1.count }) where id.count >= 8 {
            text = text.replacingOccurrences(of: id, with: tag(id))
        }
        for (pattern, replacement) in Self.patterns {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text
    }

    private static let patterns: [(String, String)] = [
        ("(https?://)(?:[^/\\s@]*@)?([^/\\s:?#]+)[^\\s)\"']*", "$1$2"),
        ("file://\\S+", "[path]"),
        ("/(?:private|var|Users|Applications|System|Library|tmp|home)/[^\\s\"')]*(?: [^\\s\"':)]*/[^\\s\"')]*)*", "[path]"),
        ("shared with [A-Za-z0-9._-]*\\.[A-Za-z0-9._-]*[A-Za-z0-9]", "shared with another app"),
        ("(?:iPhone|Apple) (?:Distribution|Development|Developer): [^\\n]*", "[name]"),
        ("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", "[email]"),
        ("\\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}\\b", "[device]"),
        ("\\b[0-9A-Fa-f]{8}-(?:[0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}\\b", "[id]"),
        ("\\b[0-9A-Fa-f]{24,}\\b", "[id]"),
        // A team ID nobody told us about: ten capitals and digits with at least one of each.
        ("\\b(?=[A-Z0-9]*[0-9])(?=[A-Z0-9]*[A-Z])[A-Z0-9]{10}\\b", "[team]"),
    ]
}
