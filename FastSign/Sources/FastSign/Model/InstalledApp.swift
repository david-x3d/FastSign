import Foundation

/// An app FastSign installed. Our own record, keyed by the installed bundle ID.
struct InstalledApp: Codable, Hashable, Identifiable, Sendable {
    var id: String { installedBundleID }
    var installedBundleID: String
    var originalBundleID: String
    /// The app it really is, if the listing said something else. Optional, because older records don't have it.
    var canonicalBundleID: String? = nil
    var name: String
    var variant: String?
    var version: String
    var sizeBytes: Int64?
    var iconURL: URL?
    var iconPNG: Data?
    var sourceName: String?
    var downloadURL: URL?
    var teamID: String?
    var secondCopy: Bool
    var installedAt: Date
    /// The certificate it was signed with, whose it was and when it ends. Saved here so we still know after you remove
    /// the certificate. Older records don't have it, and then we go by the team.
    var certificateID: String? = nil
    var signerName: String? = nil
    var signerExpires: Date? = nil
    /// What was picked when it was signed, so we can tell if you've changed something since.
    var options: SignOptions? = nil
    var iconID: String? { options?.iconID }
    /// The scheme we gave it (fsck00 to fsck19). If it answers, the app's still there. nil for old records.
    var checkScheme: String? = nil
    /// Where its file is, if it came from one, so Reinstall still works.
    var importedIPA: String? = nil
    /// The libraries it came with, so we find the right updates whatever they're called. nil for old records.
    var inside: [String]? = nil
    /// Which fork a shared file name is, where the catalogue knew (BuildFacts.tweakIds).
    var insideIDs: [String: String]? = nil

    /// What it is, by what was inside (TweakLine).
    var tweak: String? { inside.map { TweakLine.of(injected: $0, tweakIds: insideIDs, title: variant) } }
}

extension InstalledApp {
    /// It only looks like a copy because the source had the wrong ID. Nobody picked another one.
    var mislisted: Bool { secondCopy && options.map { $0.bundleID == nil } == true }

    /// Records by bundle ID, lower case, the first one wins. Not for copies.
    static func index(_ library: [InstalledApp]) -> [String: InstalledApp] {
        var index: [String: InstalledApp] = [:]
        for app in library where !app.secondCopy || app.mislisted {
            let key = (app.mislisted ? app.installedBundleID : app.originalBundleID).lowercased()
            if index[key] == nil { index[key] = app }
        }
        return index
    }

    /// Whose app this turned out to be. `bundleID` is what we asked for, `app` is where the store has it.
    static func identity(bundleID: String, app: String?, options: SignOptions, installedID: String,
                         groupFor: (String) -> AppGroup?) -> (original: String, canonical: String, isCopy: Bool) {
        let filed = app ?? bundleID
        let canonical = groupFor(filed)?.id ?? options.certificateApp ?? filed
        // It's listed under another app and was signed with the ID it came with, so go with that.
        let doubted = filed.caseInsensitiveCompare(bundleID) != .orderedSame && options.bundleID == nil
        let original = doubted ? installedID : bundleID
        // A copy is any install under another bundle ID: Library shows it as its own app.
        let isCopy = installedID.caseInsensitiveCompare(original) != .orderedSame
        return (original, canonical.lowercased(), isCopy)
    }

    /// The app it came from, for updates. Go by where the build was listed first, because the bundle ID alone can be
    /// another app's.
    func group(_ groupFor: (String) -> AppGroup?) -> AppGroup? {
        let filed = canonicalBundleID.flatMap(groupFor) ?? groupFor(originalBundleID)
        guard mislisted, let own = groupFor(installedBundleID) else { return filed }
        // The store might have moved it since. Its tweak tells us who has it now.
        if let filed, filed.newest(onLine: filed.line(ofVariant: variant)) != nil { return filed }
        return own
    }
}

/// Installs iOS took but hasn't finished. It might still do it after we've given up. If it's a new app, there's nothing
/// in Library to correct yet.
enum LateRecords {
    static let file = "landing.json"

    /// The ones that could still turn up. We keep an imported file as long as one's waiting, so don't wait forever.
    static func current(_ waiting: [InstalledApp], now: Date = Date()) -> [InstalledApp] {
        waiting.filter { now.timeIntervalSince($0.installedAt) < InstallAttempt.landingWindow }
    }

    /// `record` waits with the others, one per bundle ID.
    static func adding(_ record: InstalledApp, to waiting: [InstalledApp]) -> [InstalledApp] {
        [record] + removing(record.installedBundleID, from: waiting)
    }

    static func removing(_ bundleID: String, from waiting: [InstalledApp]) -> [InstalledApp] {
        waiting.filter { !same($0.installedBundleID, bundleID) }
    }

    /// Library after an install turned up late. Uses the waiting record, or corrects the old copy's. nil if there's
    /// nothing to do.
    static func landed(_ attempt: InstallAttempt, waiting: [InstalledApp], library: [InstalledApp]) -> [InstalledApp]? {
        guard let scheme = attempt.checkScheme else { return nil }
        let old = library.firstIndex { same($0.installedBundleID, attempt.bundleID) }
        let own = waiting.first { $0.checkScheme == scheme && same($0.installedBundleID, attempt.bundleID) }
        guard var record = own ?? old.map({ library[$0] }) else { return nil }
        // Update the old record. What was inside the old copy doesn't count any more.
        if own == nil { record.inside = nil; record.insideIDs = nil }
        record.checkScheme = scheme
        if let version = attempt.new.version { record.version = version }
        record.teamID = attempt.new.teamID ?? record.teamID
        record.installedAt = attempt.landedAt ?? .now
        var library = library
        if let old { library[old] = record } else { library.insert(record, at: 0) }
        // The scheme was free when we started, so whoever else has it was deleted.
        for i in library.indices where library[i].checkScheme == scheme && !same(library[i].installedBundleID, attempt.bundleID) {
            library[i].checkScheme = nil
        }
        return library
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
}
