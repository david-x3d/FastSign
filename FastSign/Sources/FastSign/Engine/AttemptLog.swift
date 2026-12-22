import Foundation
import UIKit

/// The iPhone side of install reports: where attempts are kept, this phone's tag salt and model, and the text to copy.
/// The records and the wording are in InstallAttempt.swift and AttemptReport.swift (checked on Linux).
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

    /// "iPhone17,2".
    static let model: String = {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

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
