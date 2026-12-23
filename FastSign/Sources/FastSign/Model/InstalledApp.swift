import Foundation

/// An app FastSign installed. Our own record, keyed by the installed bundle ID.
struct InstalledApp: Codable, Hashable, Identifiable, Sendable {
    var id: String { installedBundleID }
    var installedBundleID: String
    var originalBundleID: String
    /// Canonical app identity (CatalogueBuild.groupKey) when it differs from the listed bundle ID.
    /// Optional, so records written before this field decode unchanged; ownership also checks the catalogue group.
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
    /// The signing certificate (leaf SHA-256), its holder and its end, saved at install.
    /// Optional, so records written before these fields decode unchanged; those fall back to the team
    /// (AppModel.signer(for:)). The holder and end are cached so an app still groups and dates correctly after
    /// its certificate is removed from FastSign.
    var certificateID: String? = nil
    var signerName: String? = nil
    var signerExpires: Date? = nil
    /// What it was signed with, so the page can tell when a Customise hasn't been applied yet. nil before.
    var options: SignOptions? = nil
    var iconID: String? { options?.iconID }
    /// The private URL scheme the engine added (fsck00 to fsck19, InstallReceipt). While it answers canOpenURL,
    /// this copy is on the phone. nil for records from before it was saved.
    var checkScheme: String? = nil
    /// An app installed from a file: the kept IPA under Library/Imports ("<folder>/<name>.ipa"), so Reinstall can
    /// sign it again. nil for catalogue apps and when the file wasn't kept.
    var importedIPA: String? = nil
    /// The libraries the app came with (TweakLine.names), so its updates are the same tweak whatever they're called.
    /// nil for records from before it was saved.
    var inside: [String]? = nil
    /// Which fork a shared file name is, where the catalogue knew (BuildFacts.tweakIds).
    var insideIDs: [String: String]? = nil

    /// What it is, by what was inside (TweakLine).
    var tweak: String? { inside.map { TweakLine.of(injected: $0, tweakIds: insideIDs, title: variant) } }
}

extension InstalledApp {
    /// Down as a copy only because the listing's bundle ID wasn't the IPA's: nobody chose another ID for it, so the
    /// installed one is its own.
    var mislisted: Bool { secondCopy && options.map { $0.bundleID == nil } == true }

    /// Library's records by the bundle ID they stand for, lower-cased, the first in library order. Copies stand for
    /// themselves only, so they're left out.
    static func index(_ library: [InstalledApp]) -> [String: InstalledApp] {
        var index: [String: InstalledApp] = [:]
        for app in library where !app.secondCopy || app.mislisted {
            let key = (app.mislisted ? app.installedBundleID : app.originalBundleID).lowercased()
            if index[key] == nil { index[key] = app }
        }
        return index
    }

    /// Whose app an install that landed as `installedID` is. `bundleID` is what was asked for, `app` the catalogue's
    /// app the build is filed under.
    static func identity(bundleID: String, app: String?, options: SignOptions, installedID: String,
                         groupFor: (String) -> AppGroup?) -> (original: String, canonical: String, isCopy: Bool) {
        let filed = app ?? bundleID
        let canonical = groupFor(filed)?.id ?? options.certificateApp ?? filed
        // Filed under another app than its ID names, and signed under the ID it came with: what landed is that ID.
        let doubted = filed.caseInsensitiveCompare(bundleID) != .orderedSame && options.bundleID == nil
        let original = doubted ? installedID : bundleID
        // A copy is any install under another bundle ID: Library shows it as its own app.
        let isCopy = installedID.caseInsensitiveCompare(original) != .orderedSame
        return (original, canonical.lowercased(), isCopy)
    }

    /// The catalogue's app this copy came from, so where its updates are. The app its build was filed under comes first:
    /// a bundle ID alone can lead to another app.
    func group(_ groupFor: (String) -> AppGroup?) -> AppGroup? {
        let filed = canonicalBundleID.flatMap(groupFor) ?? groupFor(originalBundleID)
        guard mislisted, let own = groupFor(installedBundleID) else { return filed }
        // The listing may since have been filed under the app it really is. Its build line shows which one has it now.
        if let filed, filed.newest(onLine: filed.line(ofVariant: variant)) != nil { return filed }
        return own
    }
}

/// Library records of installs iOS has been handed and not finished. iOS can finish one after FastSign gave up on it or
/// was closed, and a first install has nothing in Library yet for the landing to correct.
enum LateRecords {
    static let file = "landing.json"

    /// The ones that may still land. An imported app's file is kept while its record waits, so none wait for ever.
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

    /// Library once `attempt` has landed: its waiting record, else the record of the copy it replaced, corrected.
    /// nil when Library has nothing to say about it.
    static func landed(_ attempt: InstallAttempt, waiting: [InstalledApp], library: [InstalledApp]) -> [InstalledApp]? {
        guard let scheme = attempt.checkScheme else { return nil }
        let old = library.firstIndex { same($0.installedBundleID, attempt.bundleID) }
        let own = waiting.first { $0.checkScheme == scheme && same($0.installedBundleID, attempt.bundleID) }
        guard var record = own ?? old.map({ library[$0] }) else { return nil }
        // The old copy's record, brought up to date: what was inside that copy says nothing about this one.
        if own == nil { record.inside = nil; record.insideIDs = nil }
        record.checkScheme = scheme
        if let version = attempt.new.version { record.version = version }
        record.teamID = attempt.new.teamID ?? record.teamID
        record.installedAt = attempt.landedAt ?? .now
        var library = library
        if let old { library[old] = record } else { library.insert(record, at: 0) }
        // The scheme was free when this install began, so another record holding it is of an app deleted since.
        for i in library.indices where library[i].checkScheme == scheme && !same(library[i].installedBundleID, attempt.bundleID) {
            library[i].checkScheme = nil
        }
        return library
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
}
