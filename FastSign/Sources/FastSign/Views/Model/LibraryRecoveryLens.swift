#if DEBUG
import Foundation

/// DEBUG lenses for Library as a status and recovery screen, on top of `-FSLens library-*` (fake certificates and
/// library, in memory only; nothing installs, opens or reaches the engine). Every lens app counts as on the phone.
///   library-summary            8 apps on the active Alex Morgan Ad hoc, 3 on Brightline Media (another team, so
///                              nothing to offer): two calm lines under the pass
///   library-manage             the same, with the manage list open
///   library-reinstall-all      6 apps on Alex Morgan Development ending in 6 days, 2 on the active Ad hoc, 1 on
///                              Brightline (skipped: another team): "Reinstall 6 apps with Alex Morgan"
///   library-after-revoke       FastSign reinstalled with a new certificate: the old Alex Morgan Ad hoc revoked with
///                              8 apps on it, a new Alex Morgan Ad hoc active, and one app imported from a file that
///                              wasn't kept (skipped)
///   library-reinstall-running  after-revoke, Reinstall all at 4 of 8
///   library-reinstall-failed   after-revoke, the fourth install failed and the rest wait
extension AppModel {
    func openLibraryRecoveryLens(_ state: String) {
        let team = "QX7M2K4L9A"
        func cert(_ id: String, _ holder: String, team: String, _ kind: Certificate.Kind, days: Int,
                  revoked: Bool = false) -> Certificate {
            let role = kind == .development ? "Apple Development" : "Apple Distribution"
            return Certificate(id: "lens-rec-" + id, name: "\(role): \(holder) (\(team))", teamID: team, teamName: holder,
                               kind: kind, applicationIdentifier: "\(team).*",
                               expires: Date.now.addingTimeInterval(Double(days) * 86_400 + 3_600),
                               deviceCount: 3, includesThisDevice: true, grantedEntitlements: [], appGroups: [],
                               revoked: revoked, checkedAt: Date.now.addingTimeInterval(-7_200))
        }
        let main = cert("adhoc", "Alex Morgan", team: team, .adHoc, days: 212)
        let bright = cert("bright", "Brightline Media", team: "B7R2L9M4XQ", .adHoc, days: 96)
        let dev = cert("dev", "Alex Morgan", team: team, .development, days: 6)
        let old = cert("old", "Alex Morgan", team: team, .adHoc, days: 150, revoked: true)

        let groups = lensGroups(11)
        func pick(_ r: Range<Int>) -> ArraySlice<AppGroup> {
            groups[min(r.lowerBound, groups.count)..<min(r.upperBound, groups.count)]
        }
        var apps: [InstalledApp] = []
        func add(_ g: AppGroup, _ signer: Certificate) {
            let b = g.newest
            apps.append(InstalledApp(installedBundleID: g.id, originalBundleID: b.bundleID, name: g.name,
                                     variant: catalogue.variant(of: b), version: b.version, sizeBytes: b.size,
                                     iconURL: g.iconURL, iconPNG: nil, sourceName: b.sourceName,
                                     downloadURL: b.downloadURL, teamID: signer.teamID, secondCopy: false,
                                     installedAt: Date.now.addingTimeInterval(-Double(apps.count + 1) * 86_400),
                                     certificateID: signer.id, signerName: Pass.holder(signer),
                                     signerExpires: signer.expires))
        }

        var certs = [bright, main]
        switch state {
        case "summary", "manage":
            pick(0..<8).forEach { add($0, main) }
            pick(8..<11).forEach { add($0, bright) }
        case "reinstall-all":
            certs = [bright, dev, main]
            pick(0..<6).forEach { add($0, dev) }
            pick(6..<8).forEach { add($0, main) }
            pick(8..<9).forEach { add($0, bright) }
        default:   // after-revoke, reinstall-running, reinstall-failed
            certs = [old, main]
            pick(0..<8).forEach { add($0, old) }
            // Imported from Files, and the IPA wasn't kept: nothing to sign again.
            apps.append(InstalledApp(installedBundleID: "dev.lens.ledger", originalBundleID: "dev.lens.ledger",
                                     name: "Ledger", variant: nil, version: "2.4", sizeBytes: 38_000_000, iconURL: nil,
                                     iconPNG: nil, sourceName: nil, downloadURL: nil, teamID: team, secondCopy: false,
                                     installedAt: Date.now.addingTimeInterval(-40 * 86_400), certificateID: old.id,
                                     signerName: Pass.holder(old), signerExpires: old.expires))
            selfResigned = true
        }
        applyLibraryFixture(certificates: certs, active: main, library: apps)
        installedBundles = Set(apps.map(\.installedBundleID))

        switch state {
        case "manage":
            libraryPath.append(LibraryRoute.manage)
        case "reinstall-running", "reinstall-failed":
            guard let offer = reinstallOffer() else { return }
            let run = ReinstallRun(target: offer.target, apps: offer.apps)
            for i in run.items.indices.prefix(3) { run.items[i].state = .done }
            if run.items.count > 3 {
                if state == "reinstall-failed" {
                    run.items[3].state = .failed
                    run.paused = .failed(run.items[3].app.name)
                } else {
                    run.items[3].state = .running
                }
            }
            reinstallRun = run
        default:
            break
        }
    }
}
#endif
