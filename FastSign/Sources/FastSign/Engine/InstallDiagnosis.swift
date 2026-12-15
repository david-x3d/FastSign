import Foundation

// Pure decisions for the install path, kept free of UIKit so tools/engine-linux can test them:
//   InstallTitle      the name in Apple's prompt is never empty
//   InstallWatch      when an install has landed, been refused or run out of time
//   InstallDiagnosis  the most likely reason iOS refused an install, in plain words
//   SignerSelfCheck   FastSign's own bundle ID against its profile
//   DownloadCopy      HTTP failures without codes on screen

// MARK: - A16: the install title

enum InstallTitle {
    /// The first candidate with something in it once trimmed. Apple's prompt with an empty title fails the install
    /// (F#556), so the last resort is the bundle ID's last part, then "App".
    static func pick(_ candidates: [String?], bundleID: String = "") -> String {
        for c in candidates {
            let t = (c ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        let tail = bundleID.split(separator: ".").last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return tail.isEmpty ? "App" : tail
    }

    /// CFBundleDisplayName, then CFBundleName, then CFBundleExecutable, skipping empty strings.
    static func fromInfo(_ info: [String: Any], preferred: String? = nil) -> String {
        pick([preferred, info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String,
              info["CFBundleExecutable"] as? String], bundleID: info["CFBundleIdentifier"] as? String ?? "")
    }
}

// MARK: - H4, H6: watching iOS install the app

/// After iOS has every byte, decides between "landed", "refused" and "still going" from what FastSign can see.
///
/// Trust order: the check scheme injected into the signed app answering is proof; LSApplicationProxy showing
/// the new build is proof only where the proxy works for FastSign itself (it doesn't on some iOS 27 builds).
/// "Unable to Install" has no direct signal, so it's inferred, and only from evidence that can't come from a
/// successful install: iOS's progress for the app appeared and then vanished without the app landing, or FastSign
/// went inactive (iOS's alert), came back and nothing is installing or landing.
struct InstallWatch {
    enum Verdict: Equatable {
        case waiting
        case installed(String)
        /// Nothing can confirm an install on this iOS: the transfer finished, assume it worked.
        case assumed
        case refused(String)
        case timedOut
    }

    struct Tick {
        var elapsed: TimeInterval            // since iOS had the whole app
        var schemeAnswers = false
        var proxyShowsNewBuild = false       // LSApplicationProxy: installed, not a placeholder, our build
        var progress: Double?                // iOS's install progress for the bundle ID, nil when none
        var sinceActiveAgain: TimeInterval?  // seconds since FastSign came back after going inactive mid-install
    }

    var hasScheme: Bool
    var proxyReliable: Bool
    var limit: TimeInterval
    /// Seconds with no progress after it was seen before calling it refused. A landed app answers its scheme
    /// within a second or two of progress ending; 12 s leaves room for a slow LaunchServices update.
    var vanishGrace: TimeInterval = 12
    /// Seconds back in FastSign, after going inactive mid-install, with nothing happening.
    var alertGrace: TimeInterval = 8

    private(set) var sawProgress = false
    private var progressGoneAt: TimeInterval?

    init(hasScheme: Bool, proxyReliable: Bool, limit: TimeInterval) {
        self.hasScheme = hasScheme
        self.proxyReliable = proxyReliable
        self.limit = limit
    }

    /// Bytes per second iOS takes, roughly: 60 s plus 60 s per GB (RyukSign's figure).
    static func limit(bytes: Int64) -> TimeInterval { 60 + 60 * Double(max(0, bytes)) / 1_000_000_000 }

    mutating func step(_ t: Tick) -> Verdict {
        if t.schemeAnswers { return .installed("check scheme answers") }
        if proxyReliable && t.proxyShowsNewBuild { return .installed("new build installed") }
        let canConfirm = hasScheme || proxyReliable
        if !canConfirm { return t.elapsed > 5 ? .assumed : .waiting }

        if let p = t.progress, p >= 0 {
            sawProgress = true
            progressGoneAt = nil
        } else if sawProgress {
            if progressGoneAt == nil { progressGoneAt = t.elapsed }
            if let gone = progressGoneAt, t.elapsed - gone >= vanishGrace {
                return .refused("iOS's progress ended and the app didn't land")
            }
        }
        // Back from iOS's alert: only when progress reporting works on this iOS, so a long install with no
        // progress API isn't called refused just because the user looked away.
        if sawProgress, t.progress == nil, let back = t.sinceActiveAgain, back >= alertGrace {
            return .refused("back in FastSign and nothing is installing")
        }
        return t.elapsed > limit ? .timedOut : .waiting
    }
}

// MARK: - A11, A13, A15: why iOS refused

enum InstallDiagnosis {
    /// Where the install stopped.
    enum Moment: String, Sendable {
        case refused        // iOS fetched the app, then didn't install it ("Unable to Install")
        case tooLong        // iOS fetched the app and never finished
        case notFetched     // Apple's prompt was up and iOS never asked for the app
    }

    enum Cause: String, CaseIterable, Sendable {
        case revoked, expired, deviceNotInProfile, otherTeam, storage, entitlement, developerMode, maybeOtherTeam,
             iOS270, iOS272, unexplained
    }

    struct Facts: Sendable {
        var moment: Moment
        var revoked: Bool?                   // OCSP, re-asked after the failure when possible
        var expired = false
        var deviceIncluded: Bool?            // DeviceContext against the signing profile
        var signingTeam = ""
        var installedTeam: String?           // the copy on this iPhone before we started, when known
        var replacing = false                // a copy with this bundle ID was there before we started
        var kind: Certificate.Kind = .unknown
        /// FastSign itself runs from a device-listed profile, which needs Developer Mode, so it is on.
        var developerModeOn = false
        var freeBytes: Int64?
        var appBytes: Int64 = 0              // the signed app, about what installd unpacks
        var riskyEntitlements: [String] = [] // kept because the profile grants them, but installd has refused them
        var iOS = ""                         // "27.2"
    }

    struct Verdict: Equatable, Sendable {
        var cause: Cause
        var title: String
        var reason: String                   // one sentence
        var action: String                   // what to do, shown after the reason
        var others: [Cause]                  // the other causes that fit, most likely first (log only)
    }

    /// Every cause that fits, most likely first. Certain facts (revoked, expired, not in the profile, another
    /// team's copy) beat likely ones; "unexplained" closes the list so there is always one answer.
    static func rank(_ f: Facts) -> [Cause] {
        var out: [Cause] = []
        let fetched = f.moment != .notFetched
        if fetched {
            if f.revoked == true { out.append(.revoked) }
            if f.expired { out.append(.expired) }
            if f.deviceIncluded == false { out.append(.deviceNotInProfile) }
            if let t = f.installedTeam, !t.isEmpty, !f.signingTeam.isEmpty, t != f.signingTeam { out.append(.otherTeam) }
            if let free = f.freeBytes, f.appBytes > 0, Double(free) < Double(f.appBytes) * 1.1 + 200_000_000 {
                out.append(.storage)
            }
            if !f.riskyEntitlements.isEmpty { out.append(.entitlement) }
            if (f.kind == .development || f.kind == .adHoc) && !f.developerModeOn { out.append(.developerMode) }
            if f.replacing && (f.installedTeam ?? "").isEmpty { out.append(.maybeOtherTeam) }
        } else {
            if version(f.iOS, is: 27, 0) { out.append(.iOS270) }
            if atLeast(f.iOS, 27, 2) { out.append(.iOS272) }
        }
        out.append(.unexplained)
        return out
    }

    static func verdict(_ f: Facts) -> Verdict {
        let ranked = rank(f)
        let top = ranked[0]
        let (title, reason, action) = copy(top, f)
        return Verdict(cause: top, title: title, reason: reason, action: action, others: Array(ranked.dropFirst()))
    }

    /// Title, one-sentence reason and what to do. No error codes, no jargon.
    static func copy(_ c: Cause, _ f: Facts) -> (String, String, String) {
        switch c {
        case .revoked:
            return ("Certificate revoked", "Apple has revoked this certificate, so iOS refused the app.",
                    "Add a new certificate in Library")
        case .expired:
            return ("Certificate expired", "This certificate has expired, so iOS refused the app.",
                    "Add a new certificate in Library")
        case .deviceNotInProfile:
            return ("This iPhone isn't in the profile", "The certificate's profile doesn't list this iPhone, so iOS refused the app.",
                    "Ask for this iPhone to be added, then add the new profile")
        case .otherTeam:
            return ("Another copy is in the way", "A copy of this app from another developer is installed, and iOS won't replace it.",
                    "Delete the old copy first; that clears its data")
        case .storage:
            return ("Not enough space", "iOS ran out of space while installing the app.",
                    "Free up \(SpacePlan.format(max(0, Int64(Double(f.appBytes) * 1.1) + 200_000_000 - (f.freeBytes ?? 0)))) and Try Again")
        case .entitlement:
            let what = f.riskyEntitlements.first.map(friendlyEntitlement) ?? "a capability"
            return ("iOS refused the app", "The app asks for \(what), which iOS can refuse even when the profile allows it.",
                    "Try another build of the app, or a different certificate")
        case .developerMode:
            return ("Developer Mode may be off", "Apps signed with this kind of certificate only install with Developer Mode on.",
                    "Turn it on in Settings, Privacy & Security, then Try Again")
        case .maybeOtherTeam:
            return ("iOS didn't install the app", "A copy of this app is already installed, and iOS won't replace one from another developer.",
                    "If it didn't come from this certificate, delete the old copy first; that clears its data")
        case .iOS270:
            return ("iOS didn't fetch the app", "iOS 27.0 sometimes blocks the hand-off from Apple's prompt.",
                    "Restart this iPhone and Try Again, or update iOS")
        case .iOS272:
            return ("iOS didn't fetch the app", "iOS 27.2 sometimes asks to try again without fetching anything.",
                    "Try Again; if it happens twice, restart this iPhone")
        case .unexplained:
            return ("iOS didn't install the app", "iOS refused it without saying why.",
                    "Ask the certificate's owner to accept Apple's latest agreement at developer.apple.com, then Try Again")
        }
    }

    /// One line per cause for the copyable log.
    static func logLines(_ v: Verdict) -> [String] {
        ["Most likely: \(v.cause.rawValue)"] + (v.others.filter { $0 != .unexplained }.isEmpty ? []
            : ["Also possible: " + v.others.filter { $0 != .unexplained }.map(\.rawValue).joined(separator: ", ")])
    }

    static func friendlyEntitlement(_ key: String) -> String {
        switch key {
        case "com.apple.developer.media-device-discovery-extension": return "media device discovery"
        default:
            let last = key.split(separator: ".").last.map(String.init) ?? key
            return last.replacingOccurrences(of: "-", with: " ")
        }
    }

    static func version(_ v: String, is major: Int, _ minor: Int) -> Bool {
        let p = v.split(separator: ".").compactMap { Int($0) }
        return p.count >= 1 && p[0] == major && (p.count > 1 ? p[1] : 0) == minor
    }

    static func atLeast(_ v: String, _ major: Int, _ minor: Int) -> Bool {
        let p = v.split(separator: ".").compactMap { Int($0) }
        guard let a = p.first else { return false }
        let b = p.count > 1 ? p[1] : 0
        return a > major || (a == major && b >= minor)
    }
}

// MARK: - C8: FastSign's own identity

enum SignerSelfCheck {
    /// nil when FastSign's own profile covers its bundle ID (or there's no profile to read). Otherwise one plain
    /// paragraph: Open in, the share sheet and file pickers key on application-identifier, so they reach the wrong
    /// app or nothing (F#571, F#581, K#5).
    static func problem(bundleID: String, profileAppID: String?, teamID: String?) -> String? {
        guard let appID = profileAppID, let team = teamID, !appID.isEmpty, !team.isEmpty else { return nil }
        if Entitlements.matches(pattern: appID, value: team + "." + bundleID) { return nil }
        let pinned = appID.hasPrefix(team + ".") ? String(appID.dropFirst(team.count + 1)) : appID
        return "This copy of FastSign runs as \(bundleID), but its profile is for \(pinned). Open in, the share sheet and file pickers may not reach FastSign. Ask whoever signed it to use the profile's own bundle ID."
    }
}

// MARK: - Download failures, no codes on screen

enum DownloadCopy {
    /// Reason and action for an HTTP status. The code itself goes to the log only.
    static func http(_ code: Int) -> (reason: String, action: String) {
        switch code {
        case 404, 410: return ("The source no longer has this build.", "Try another build or source")
        case 401, 403: return ("The source refused the download.", "Try another build or source")
        case 429: return ("The source is limiting downloads right now.", "Try Again in a few minutes")
        case 500...599: return ("The source's server had a problem.", "Try Again later")
        default: return ("The source didn't send the app.", "Try Again")
        }
    }
}
