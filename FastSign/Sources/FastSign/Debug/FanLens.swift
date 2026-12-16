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
    static func fanLensCertificates(_ state: String) -> [Certificate] {
        let main = LensFixture.certificate(id: "lens-fan-adhoc", kind: .adHoc, days: 212)
        let bright = LensFixture.certificate(id: "lens-fan-bright", holder: "Brightline Media", team: "B7R2L9M4XQ",
                                             kind: .adHoc, days: 96)
        switch state {
        case "fan-1": return [main]
        case "fan-2": return [bright, main]
        default:
            // The active one last (the lens makes `certs.last` active).
            return [bright,
                    LensFixture.certificate(id: "lens-fan-dev", kind: .development, days: 41),
                    LensFixture.certificate(id: "lens-fan-rev", kind: .adHoc, days: 90, revoked: true, checkedDaysAgo: 12),
                    LensFixture.certificate(id: "lens-fan-ended", holder: "Kestrel Apps", team: "K3S7T2R9LA",
                                            kind: .development, days: -17),
                    main]
        }
    }
}
#endif
