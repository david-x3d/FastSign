import Foundation

// Pure decisions for the install path, kept free of UIKit so tools/engine-linux can test them:
//   InstallTitle      the name in Apple's prompt is never empty
//   InstallWatch      when an install has landed, been refused or run out of time
//   QueueWatch        when iOS keeps an install waiting for its turn
//   HoldWatch         when an update looks held by the app still being open
//   InstallDiagnosis  the most likely reason iOS refused an install, in plain words
//   DownloadCopy      HTTP failures without codes on screen

// MARK: - The install title

enum InstallTitle {
    /// The first candidate with something in it once trimmed. Apple's prompt with an empty title fails the install,
    /// so the last resort is the bundle ID's last part, then "App".
    static func pick(_ candidates: [String?], bundleID: String = "") -> String {
        for candidate in candidates {
            let trimmed = (candidate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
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

// MARK: - Watching iOS install the app

/// After iOS has every byte, decides between "landed", "refused" and "still going" from what FastSign can see.
///
/// Trust order: the check scheme injected into the signed app answering is proof; LSApplicationProxy showing the new
/// build is proof only where the proxy works for FastSign itself (it doesn't on some iOS 27 builds).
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
    var workingLimit: TimeInterval
    /// Seconds with no progress after it was seen before calling it refused. A landed app answers its scheme
    /// within a second or two of progress ending; 12 s leaves room for a slow LaunchServices update.
    var vanishGrace: TimeInterval = 12
    /// Seconds back in FastSign, after going inactive mid-install, with nothing happening.
    var alertGrace: TimeInterval = 8

    private(set) var sawProgress = false
    private var progressGoneAt: TimeInterval?

    init(hasScheme: Bool, proxyReliable: Bool, limit: TimeInterval, workingLimit: TimeInterval) {
        self.hasScheme = hasScheme
        self.proxyReliable = proxyReliable
        self.limit = limit
        self.workingLimit = max(limit, workingLimit)
    }

    /// How long iOS may take to install an app of `bytes` when it reports nothing meanwhile: 2 minutes plus 3 per GB.
    /// Giving up early is the worse mistake: it calls an install that is about to land a failure.
    static func limit(bytes: Int64) -> TimeInterval { 120 + 180 * gigabytes(bytes) }

    /// The same while iOS still reports the app as installing: 10 minutes plus 10 per GB. It can sit on one figure for
    /// minutes and then land (a 2 GB app on an iPhone 15 took over three), so this only ends one that is truly stuck.
    static func workingLimit(bytes: Int64) -> TimeInterval { 600 + 600 * gigabytes(bytes) }

    private static func gigabytes(_ bytes: Int64) -> Double { Double(max(0, bytes)) / 1_000_000_000 }

    /// An update iOS holds until the old copy closes: the user needs time to read the screen and close it.
    static func updateLimit(bytes: Int64) -> TimeInterval { 300 + limit(bytes: bytes) }

    mutating func step(_ tick: Tick) -> Verdict {
        if tick.schemeAnswers { return .installed("check scheme answers") }
        if proxyReliable && tick.proxyShowsNewBuild { return .installed("new build installed") }
        let canConfirm = hasScheme || proxyReliable
        if !canConfirm { return tick.elapsed > 5 ? .assumed : .waiting }

        if let progress = tick.progress, progress >= 0 {
            sawProgress = true
            progressGoneAt = nil
        } else if sawProgress {
            let gone = progressGoneAt ?? tick.elapsed
            progressGoneAt = gone
            if tick.elapsed - gone >= vanishGrace {
                return .refused("iOS's progress ended and the app didn't land")
            }
        }
        // Back from iOS's alert: only when progress reporting works on this iOS, so a long install with no
        // progress API isn't called refused just because the user looked away.
        if sawProgress, tick.progress == nil, let back = tick.sinceActiveAgain, back >= alertGrace {
            return .refused("back in FastSign and nothing is installing")
        }
        let working = (tick.progress ?? -1) >= 0
        return tick.elapsed > (working ? workingLimit : limit) ? .timedOut : .waiting
    }
}

/// iOS installs a few apps at a time and keeps the rest waiting, App Store updates included. It asks how big an app is
/// (HEAD) straight away, but only fetches it (GET) when its turn comes. Giving up in between takes the app away just
/// before iOS wants it, and iOS then won't try again for five minutes.
enum QueueWatch {
    /// iOS starts fetching within a second when nothing is ahead.
    static let quiet: TimeInterval = 8
    static let limit: TimeInterval = 600

    enum Verdict: Equatable { case starting, queued, gaveUp }

    /// `elapsed`: seconds since iOS asked for the size, with no fetch yet.
    static func judge(elapsed: TimeInterval) -> Verdict {
        elapsed > limit ? .gaveUp : elapsed >= quiet ? .queued : .starting
    }
}

/// iOS 26 and later keep an update to an open app waiting until that app closes, and say nothing. FastSign can't see
/// whether the app is open, so this only spots the symptom: an update iOS has in full that has stopped moving.
struct HoldWatch {
    /// Replacing a copy iOS would accept an update to, on an iOS that holds updates.
    var possible: Bool
    /// Seconds without movement: 8, and more for big apps, which iOS checks for a while without reporting anything.
    var quiet: TimeInterval

    private var lastProgress: Double?
    private var movedAt: TimeInterval = 0

    init(possible: Bool, bytes: Int64) {
        self.possible = possible
        quiet = 8 + 10 * Double(max(0, bytes)) / 1_000_000_000
    }

    static func possible(replacing: Bool, installedTeam: String?, signingTeam: String, iOS: String) -> Bool {
        guard replacing, InstallDiagnosis.atLeast(iOS, 26, 0) else { return false }
        guard let installedTeam, !installedTeam.isEmpty, !signingTeam.isEmpty else { return true }
        return installedTeam == signingTeam
    }

    /// `elapsed`: seconds since iOS had the whole app.
    mutating func isHeld(elapsed: TimeInterval, progress: Double?) -> Bool {
        if let progress, abs(progress - (lastProgress ?? -1)) >= 0.005 {
            lastProgress = progress
            movedAt = elapsed
        }
        return possible && elapsed - movedAt >= quiet
    }
}

// MARK: - Why iOS refused

enum InstallDiagnosis {
    /// Where the install stopped.
    enum Moment: String, Sendable {
        case refused        // iOS fetched the app, then didn't install it ("Unable to Install")
        case tooLong        // iOS fetched the app and never finished
        case notFetched     // Apple's prompt was up and iOS never asked for the app
    }

    enum Cause: String, CaseIterable, Sendable {
        case revoked, expired, deviceNotInProfile, otherTeam, otherAppID, storage, updateHeld, entitlement, maybeOtherTeam,
             certificateIDInUse, stillInstalling, unseenCopy, iOS270, iOS272, unexplained, developerMode
    }

    struct Facts: Sendable {
        var moment: Moment
        var revoked: Bool?                   // OCSP, re-asked after the failure when possible
        var expired = false
        var deviceIncluded: Bool?            // DeviceContext against the signing profile
        var signingTeam = ""
        var installedTeam: String?           // the copy on this iPhone before we started, when known
        var replacing = false                // a copy with this bundle ID was there before we started
        /// No copy was seen, on an iOS that hides other apps from FastSign, so there may still be one.
        var copyMayBeHidden = false
        var kind: Certificate.Kind = .unknown
        /// FastSign itself runs from a device-listed profile, which needs Developer Mode, so it is on.
        var developerModeOn = false
        var freeBytes: Int64?
        var appBytes: Int64 = 0              // the signed app, about what installd unpacks
        var riskyEntitlements: [String] = [] // kept because the profile grants them, but installd has refused them
        var iOS = ""                         // "27.2"
        /// This install used the profile's explicit ID through Use certificate ID.
        var usesCertificateID = false
        /// The certificate ID was authorised to replace the user's own same-team copy, not an unknown one.
        var replacingCertificateApp = false
        /// The whole App IDs of the copy that was there and of this build, when known.
        var installedAppID: String?
        var signingAppID: String?
        /// The update sat still with the old copy possibly open (HoldWatch).
        var held = false
        /// iOS still reported the app as installing when FastSign stopped waiting, so it hasn't refused anything.
        var stillInstalling = false
        var appName = ""

        /// Free space installd wants: the app plus 10% and 200 MB.
        var spaceNeeded: Double { Double(appBytes) * 1.1 + 200_000_000 }
    }

    struct Verdict: Equatable, Sendable {
        var cause: Cause
        var title: String
        var reason: String                   // one sentence
        var action: String                   // what to do, shown after the reason
        var others: [Cause]                  // the other causes that fit, most likely first (log only)
    }

    /// Every cause that fits, most likely first. Certain facts (revoked, expired, not in the profile, another
    /// team's copy) beat likely ones; "unexplained" always fits, so there is always one answer.
    static func rank(_ facts: Facts) -> [Cause] {
        var causes: [Cause] = []
        if facts.moment != .notFetched {
            if facts.revoked == true { causes.append(.revoked) }
            if facts.expired { causes.append(.expired) }
            if facts.deviceIncluded == false { causes.append(.deviceNotInProfile) }
            if let installed = facts.installedTeam, !installed.isEmpty, !facts.signingTeam.isEmpty,
               installed != facts.signingTeam {
                causes.append(.otherTeam)
            } else if facts.replacing, let old = facts.installedAppID, let new = facts.signingAppID,
                      !old.isEmpty, !new.isEmpty, old != new {
                causes.append(.otherAppID)
            }
            if let free = facts.freeBytes, facts.appBytes > 0, Double(free) < facts.spaceNeeded { causes.append(.storage) }
            if facts.held { causes.append(.updateHeld) }
            if !facts.riskyEntitlements.isEmpty { causes.append(.entitlement) }
            if facts.replacing && (facts.installedTeam ?? "").isEmpty && !facts.replacingCertificateApp {
                causes.append(.maybeOtherTeam)
            }
            // Only when a copy was already seen using this ID: never blame the ID without that evidence.
            if certificateIDConflict(facts), !causes.contains(.otherTeam), !causes.contains(.maybeOtherTeam) {
                causes.append(.certificateIDInUse)
            }
            if facts.moment == .tooLong, facts.stillInstalling { causes.append(.stillInstalling) }
            // The certificate's own ID is never an App Store app's, so an unseen copy says nothing there.
            if facts.copyMayBeHidden, !facts.replacing, !facts.usesCertificateID { causes.append(.unseenCopy) }
        } else {
            if version(facts.iOS, is: 27, 0) { causes.append(.iOS270) }
            if atLeast(facts.iOS, 27, 2) { causes.append(.iOS272) }
        }
        causes.append(.unexplained)
        // After "unexplained", so it's only ever in the log: FastSign can't tell that Developer Mode is off, only
        // that it can't prove it's on.
        if facts.moment != .notFetched, facts.kind == .development || facts.kind == .adHoc, !facts.developerModeOn {
            causes.append(.developerMode)
        }
        return causes
    }

    static func verdict(_ facts: Facts) -> Verdict {
        let ranked = rank(facts)
        let top = ranked[0]
        let (title, reason, action) = copy(top, facts)
        return Verdict(cause: top, title: title, reason: reason, action: action, others: Array(ranked.dropFirst()))
    }

    /// Title, one-sentence reason and what to do. No error codes, no jargon.
    static func copy(_ cause: Cause, _ facts: Facts) -> (String, String, String) {
        switch cause {
        case .revoked:
            return ("Certificate revoked", "Apple has revoked this certificate, so iOS refused the app.",
                    "Add a new certificate in Library")
        case .expired:
            return ("Certificate expired", "This certificate has expired, so iOS refused the app.",
                    "Add a new certificate in Library")
        case .deviceNotInProfile:
            return ("This certificate isn't for this iPhone", "It was made for other devices, so iOS refused the app.",
                    "Use a certificate made for this iPhone")
        case .otherTeam:
            return ("Another copy is in the way", "A copy of this app from another developer is installed, and iOS won't replace it.",
                    certificateIDConflict(facts)
                        ? "Turn off Use certificate ID to install alongside it, or delete the old copy first; that clears its data"
                        : "Delete the old copy first; that clears its data")
        case .otherAppID:
            return ("This certificate can't update the app", "The copy on this iPhone was signed under a different App ID, and iOS won't replace it.",
                    "Use the certificate and profile it was installed with, or delete the old copy first; that clears its data")
        case .updateHeld:
            return ("The update didn't finish", "iOS has the update but didn't finish it, which usually means the app is still open.",
                    "Close \(name(facts)) in the app switcher, then Try Again")
        case .storage:
            return ("Not enough space", "iOS ran out of space while installing the app.",
                    "Free up \(SpacePlan.format(max(0, Int64(facts.spaceNeeded) - (facts.freeBytes ?? 0)))) and Try Again")
        case .entitlement:
            let what = facts.riskyEntitlements.first.map(friendlyEntitlement) ?? "a capability"
            return ("iOS refused the app", "The app asks for \(what), which iOS can refuse even when the profile allows it.",
                    "Try another build of the app, or a different certificate")
        case .developerMode:
            return ("Developer Mode may be off", "Apps signed with this kind of certificate only install with Developer Mode on.",
                    "Turn it on in Settings, Privacy & Security, then Try Again")
        case .maybeOtherTeam:
            return ("iOS didn't install the app", "A copy of this app is already installed, and iOS won't replace one from another developer.",
                    certificateIDConflict(facts)
                        ? "Turn off Use certificate ID to install alongside it"
                        : "If it didn't come from this certificate, delete the old copy first; that clears its data")
        case .certificateIDInUse:
            return ("Certificate ID in use", "A copy is already installed with this ID, and iOS didn't replace it.",
                    "Turn off Use certificate ID to install alongside it")
        case .stillInstalling:
            return ("iOS hasn't finished installing the app", "It's taking much longer than usual.",
                    "Check your Home Screen before trying again")
        case .unseenCopy:
            return ("iOS didn't install the app", "iOS refused it without saying why.",
                    "If you already have \(facts.appName.isEmpty ? "this app" : facts.appName), delete it first; that clears its data")
        case .iOS270:
            return ("iOS didn't fetch the app", "iOS 27.0 sometimes blocks the hand-off from Apple's prompt.",
                    "Restart this iPhone and Try Again, or update iOS")
        case .iOS272:
            return ("iOS didn't fetch the app", "iOS 27.2 sometimes asks to try again without fetching anything.",
                    "Try Again; if it happens twice, restart this iPhone")
        case .unexplained where facts.replacing:
            return ("iOS didn't update the app", "iOS refused the update without saying why.",
                    "Close \(name(facts)) in the app switcher, then Try Again")
        case .unexplained:
            return ("iOS didn't install the app", "iOS refused it without saying why.",
                    "Ask the certificate's owner to accept Apple's latest agreement at developer.apple.com, then Try Again")
        }
    }

    private static func name(_ facts: Facts) -> String { facts.appName.isEmpty ? "the app" : facts.appName }

    /// One line per cause for the copyable log.
    static func logLines(_ verdict: Verdict) -> [String] {
        let others = verdict.others.filter { $0 != .unexplained }
        return ["Most likely: \(verdict.cause.rawValue)"]
            + (others.isEmpty ? [] : ["Also possible: " + others.map(\.rawValue).joined(separator: ", ")])
    }

    /// A certificate-ID conflict needs both the explicit-ID install and a copy already seen with that ID.
    /// An authorised replacement of the user's own same-team copy is not a conflict unless a different team shows up.
    private static func certificateIDConflict(_ facts: Facts) -> Bool {
        guard facts.usesCertificateID else { return false }
        let installed = facts.installedTeam ?? ""
        let otherTeam = !installed.isEmpty && !facts.signingTeam.isEmpty && installed != facts.signingTeam
        if facts.replacingCertificateApp && !otherTeam { return false }
        return facts.replacing || !installed.isEmpty
    }

    static func friendlyEntitlement(_ key: String) -> String {
        switch key {
        case "com.apple.developer.media-device-discovery-extension": return "media device discovery"
        default:
            let last = key.split(separator: ".").last.map(String.init) ?? key
            return last.replacingOccurrences(of: "-", with: " ")
        }
    }

    /// Major and minor of a dotted version ("27" is 27.0), nil when there's no number.
    private static func majorMinor(_ version: String) -> (Int, Int)? {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard let major = parts.first else { return nil }
        return (major, parts.count > 1 ? parts[1] : 0)
    }

    static func version(_ version: String, is major: Int, _ minor: Int) -> Bool {
        majorMinor(version).map { $0 == (major, minor) } ?? false
    }

    static func atLeast(_ version: String, _ major: Int, _ minor: Int) -> Bool {
        majorMinor(version).map { $0 >= (major, minor) } ?? false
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
