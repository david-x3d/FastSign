import Foundation
import UIKit

/// What FastSign installed, per bundle ID: the check scheme injected into that build, the team and the profile's
/// App ID. LSApplicationProxy can say "not installed" on iOS 27, but the scheme of a build we
/// installed answers canOpenURL for as long as that build is on the iPhone, so the ledger can still tell whether
/// it's there and whose it is. Small (a few dozen entries), kept in UserDefaults, written only on a confirmed
/// install.
enum InstallLedger {
    struct Entry: Codable, Equatable, Sendable {
        var scheme: String
        var teamID: String
        var appID: String          // the profile's application-identifier, "TEAM.*" or "TEAM.app.x"
        var at: Date
    }

    private static let key = "engine.installLedger"

    static func all() -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let map = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return map
    }

    private static func save(_ map: [String: Entry]) {
        if let data = try? JSONEncoder().encode(map) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func entry(_ bundleID: String) -> Entry? { all()[bundleID.lowercased()] }

    /// A confirmed install. The scheme now belongs to this build only: any other bundle ID that had it is
    /// forgotten (that app was deleted, or the scheme wouldn't have been free).
    static func record(bundleID: String, scheme: String, teamID: String, appID: String) {
        var map = all().filter { $0.value.scheme != scheme }
        map[bundleID.lowercased()] = Entry(scheme: scheme, teamID: teamID, appID: appID, at: Date())
        if map.count > 64 {
            for k in map.sorted(by: { $0.value.at < $1.value.at }).prefix(map.count - 64).map(\.key) { map[k] = nil }
        }
        save(map)
    }

    /// true when the build FastSign installed still answers its scheme, false when it doesn't (deleted, or
    /// replaced by a copy FastSign didn't sign), nil when FastSign never installed this bundle ID.
    @MainActor static func answers(_ bundleID: String) -> Bool? {
        guard let e = entry(bundleID), let url = URL(string: "\(e.scheme)://") else { return nil }
        return UIApplication.shared.canOpenURL(url)
    }

    /// Other bundle IDs FastSign installed with this explicit App ID that are still on the iPhone.
    @MainActor static func sharingIdentity(appID: String, except bundleID: String) -> [String] {
        all().filter { $0.key != bundleID.lowercased() && $0.value.appID == appID }
            .filter { URL(string: "\($0.value.scheme)://").map(UIApplication.shared.canOpenURL) ?? false }
            .map(\.key).sorted()
    }
}

extension Workspace {
    /// H4: LSApplicationProxy works on this iOS when it can see FastSign itself, installed and not a placeholder.
    /// On some iOS 27 builds it reports every app as not installed; then "not installed" proves nothing.
    static let proxyReliable: Bool = {
        guard let own = Bundle.main.bundleIdentifier, let me = installed(own) else { return false }
        return !me.isPlaceholder
    }()

    /// Is a copy of this bundle ID on the iPhone, and whose? Ledger first (it answers on every iOS), then the proxy
    /// where it works. `installed` nil means FastSign can't tell.
    @MainActor static func copy(_ bundleID: String) -> (installed: Bool?, teamID: String?, version: String?) {
        let ledger = InstallLedger.entry(bundleID)
        if InstallLedger.answers(bundleID) == true {
            let proxy = proxyReliable ? installed(bundleID) : nil
            return (true, proxy?.teamID ?? ledger?.teamID, proxy?.shortVersion)
        }
        if proxyReliable {
            guard let p = installed(bundleID), !p.isPlaceholder else { return (false, nil, nil) }
            return (true, p.teamID, p.shortVersion)
        }
        // Our build is gone; something else may be there, but this iOS won't say.
        if ledger != nil { return (nil, nil, nil) }
        if let p = installed(bundleID), !p.isPlaceholder { return (true, p.teamID, p.shortVersion) }
        return (nil, nil, nil)
    }
}
