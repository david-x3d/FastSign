import Foundation
import UIKit

/// Keeps the install reports, and makes the text for Copy Log. What's in them is up to InstallAttempt.swift and
/// AttemptReport.swift.
enum AttemptLog {
    /// Out of Documents, which Files can show.
    static let store = AttemptStore(folder: URL.applicationSupportDirectory.appending(path: "FastSign/Installs", directoryHint: .isDirectory))

    /// Random per install of FastSign, so tags in two people's reports can't be matched up.
    static let salt: String = {
        let key = "engine.reportSalt"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let made = UUID().uuidString
        UserDefaults.standard.set(made, forKey: key)
        return made
    }()

    static func scrubber() -> LogScrubber { LogScrubber(salt: salt) }

    /// Every way a certificate names its holder.
    static func names(_ cert: Certificate) -> [String] {
        let holder = cert.name.split(separator: ":", maxSplits: 1).last.map(String.init) ?? cert.name
        let bare = holder.split(separator: "(").first.map(String.init) ?? holder
        return [cert.name, cert.teamName, bare, cert.profileName ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func report(_ attempt: InstallAttempt) -> String {
        AttemptReport.text(attempt, recent: store.all(), salt: salt)
    }
}
