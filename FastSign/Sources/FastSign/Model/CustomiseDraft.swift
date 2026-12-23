import Foundation

/// The Customise editor's working copy. One editor for both intents:
/// Customise keeps the bundle ID (installs over the same app, Get stays Get); Install a Copy changes it (Get a Copy).
struct CustomiseDraft: Equatable {
    var originalID: String
    var originalName: String
    var originalVersion: String
    var name: String
    var bundleID: String
    var version: String
    var iconID: String?
    /// The switches; its bundleID, displayName, version and iconID are ignored (the fields above win).
    var options: SignOptions
    /// What the fields held before anyone touched them, so a switch between the app and a duplicate brings the other's
    /// saved settings and keeps only real edits.
    private var untouched: Untouched
    /// Icons picked while this editor is open. Whichever isn't saved in the end is deleted.
    var pickedIcons: [String] = []
    /// A picked image is still being read. Saving now would keep the old icon.
    var savingIcon = false

    private struct Untouched: Equatable {
        var name: String
        var version: String
        var iconID: String?
        var options: SignOptions
    }

    var isCopy: Bool { bundleID.trimmed.caseInsensitiveCompare(originalID) != .orderedSame }

    init(originalID: String, originalName: String, originalVersion: String, remembered: SignOptions) {
        self.originalID = originalID
        self.originalName = originalName
        self.originalVersion = originalVersion
        name = remembered.displayName ?? originalName
        bundleID = remembered.bundleID ?? originalID
        version = remembered.version ?? originalVersion
        iconID = remembered.iconID
        options = remembered
        untouched = Untouched(name: name, version: version, iconID: iconID, options: remembered)
    }

    /// Continues from another app's saved settings. Anything edited here stays as edited.
    mutating func adopt(_ saved: SignOptions, name savedName: String) {
        let start = Untouched(name: savedName, version: saved.version ?? originalVersion, iconID: saved.iconID, options: saved)
        if name.trimmed.isEmpty || name == untouched.name { name = start.name }
        if version == untouched.version { version = start.version }
        if iconID == untouched.iconID { iconID = start.iconID }
        func follow<Value: Equatable>(_ setting: WritableKeyPath<SignOptions, Value>) {
            if options[keyPath: setting] == untouched.options[keyPath: setting] { options[keyPath: setting] = saved[keyPath: setting] }
        }
        follow(\.removeExtensions)
        follow(\.fileSharing)
        follow(\.proMotion)
        follow(\.gameMode)
        follow(\.liquidGlassOff)
        follow(\.keepURLSchemes)
        follow(\.notifications)
        follow(\.certificateID)
        untouched = start
    }

    /// A name FastSign gave the duplicate, which goes again with the duplicate unless it's edited.
    mutating func suggestName(_ suggestion: String) {
        name = suggestion
        untouched.name = suggestion
    }

    /// What gets remembered and signed. Untouched fields stay nil, so the app's own values pass through.
    func signOptions() -> SignOptions {
        var signed = options
        let newName = name.trimmed, newVersion = version.trimmed
        signed.displayName = newName.isEmpty || newName == originalName ? nil : newName
        signed.version = newVersion.isEmpty || newVersion == originalVersion ? nil : newVersion
        signed.iconID = iconID
        signed.bundleID = isCopy ? bundleID.trimmed : nil
        signed.secondCopy = isCopy
        signed.expectedSHA256 = nil
        // A copy can't get notifications; only the original keeps its URL schemes.
        if isCopy { signed.notifications = false } else { signed.keepURLSchemes = true }
        return signed
    }

    enum BundleIDProblem: Equatable { case characters, fastSign, taken }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension CustomiseDraft {
    /// Only an edited version has to be numbers and dots. The default is the catalogue's text ("1.1.0-beta.8"),
    /// which isn't written to the app unless it changes, so it must never block a save.
    var versionOK: Bool {
        let edited = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return edited == originalVersion || CustomiseRules.isValidVersion(edited)
    }
}
