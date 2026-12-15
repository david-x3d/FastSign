#if DEBUG
import Foundation

/// DEBUG lenses for Library's certificate fan, on top of `-FSLens library-*` (fake, in memory only):
///   library-fan-1     one certificate, no edges
///   library-fan-2     two, one edge
///   library-fan-5     five, two edges: Alex Morgan Ad hoc 212 days (active), Brightline Media Ad hoc 96,
///                     Alex Morgan Development 41, Alex Morgan Ad hoc revoked 3 Dec (12 days ago), Kestrel Apps
///                     Development ended 28 Nov (17 days ago)
///   library-fan-open  fan-5, fanned out once it's on screen (CertificateFan.openForLens)
/// The lens apps are all signed by Alex Morgan's team, so switching to Brightline drops "keeps your data".
/// Nothing here reaches the engine: Check with Apple, Remove and switching stay in memory.
extension AppModel {
    static func fanLensCertificates(_ state: String, team: String) -> [Certificate] {
        func cert(_ id: String, _ holder: String, team: String, _ kind: Certificate.Kind, days: Int,
                  revoked: Bool = false, checkedDaysAgo: Int = 0) -> Certificate {
            let role = kind == .development ? "Apple Development" : "Apple Distribution"
            return Certificate(id: "lens-fan-" + id, name: "\(role): \(holder) (\(team))", teamID: team, teamName: holder,
                               kind: kind, applicationIdentifier: "\(team).*",
                               expires: Date.now.addingTimeInterval(Double(days) * 86_400 + 3_600),
                               deviceCount: 3, includesThisDevice: true, grantedEntitlements: [], appGroups: [],
                               revoked: revoked,
                               checkedAt: Date.now.addingTimeInterval(-Double(checkedDaysAgo) * 86_400 - 7_200))
        }
        let main = cert("adhoc", "Alex Morgan", team: team, .adHoc, days: 212)
        let bright = cert("bright", "Brightline Media", team: "B7R2L9M4XQ", .adHoc, days: 96)
        switch state {
        case "fan-1": return [main]
        case "fan-2": return [bright, main]
        default:
            // The active one last (the lens makes `certs.last` active).
            return [bright,
                    cert("dev", "Alex Morgan", team: team, .development, days: 41),
                    cert("rev", "Alex Morgan", team: team, .adHoc, days: 90, revoked: true, checkedDaysAgo: 12),
                    cert("ended", "Kestrel Apps", team: "K3S7T2R9LA", .development, days: -17),
                    main]
        }
    }
}
#endif
