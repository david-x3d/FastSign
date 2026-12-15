#if DEBUG
import Foundation

/// DEBUG lens: `-FSLens library-<state>` shows Library with fake certificates and a fake library,
/// in memory only (AppModel.lensFixture), built from real catalogue builds so icons, names and updates are real.
/// States: full, one, empty, ending, revoked, ended, stack, stack2, settings, nocert, and the certificate fan:
/// fan-1, fan-2, fan-5 (one revoked, one ended) and fan-open (fan-5, fanned out). See FanLens.swift.
/// The apps section (D "Triage"): apps-8, apps-needs, apps-40, apps-empty, apps-fan. See LibraryAppsLens.swift.
/// Summary, manage list and Reinstall all: summary, manage, reinstall-all, reinstall-running, reinstall-failed,
/// after-revoke. See LibraryRecoveryLens.swift.
extension AppModel {
    func openLibraryLens(_ name: String) async {
        showOnboarding = false
        tab = .library
        var state = String(name.dropFirst("library-".count))
        let light = state.hasSuffix("-light")
        if light { state = String(state.dropLast("-light".count)) }
        // groupsComplete, not fullyLoaded: the apps lenses read groups, which land a moment after the builds.
        for _ in 0..<300 where !catalogue.groupsComplete { try? await Task.sleep(for: .milliseconds(100)) }
        if state.hasPrefix("apps-") { return openLibraryAppsLens(state) }   // LibraryAppsLens.swift
        if ["summary", "manage"].contains(state) || state.hasPrefix("reinstall-") || state == "after-revoke" {
            return openLibraryRecoveryLens(state)                             // LibraryRecoveryLens.swift
        }

        let team = "QX7M2K4L9A"
        func cert(_ id: String, _ kind: Certificate.Kind, days: Int, revoked: Bool? = false, checkedDaysAgo: Int = 0) -> Certificate {
            Certificate(id: id, name: "Apple Distribution: Alex Morgan (\(team))", teamID: team, teamName: "Alex Morgan",
                        kind: kind, applicationIdentifier: "\(team).*",
                        expires: Date.now.addingTimeInterval(Double(days) * 86_400 + 3_600),
                        deviceCount: 3, includesThisDevice: true, grantedEntitlements: [], appGroups: [],
                        revoked: revoked, checkedAt: Date.now.addingTimeInterval(-Double(checkedDaysAgo) * 86_400 - 7_200))
        }
        let main = cert("lens-main", .adHoc, days: 212)
        var certs = [main]
        var active: Certificate? = main
        switch state {
        case "ending": active = cert("lens-main", .adHoc, days: 6); certs = [active!]
        case "revoked": active = cert("lens-main", .adHoc, days: 212, revoked: true, checkedDaysAgo: 12); certs = [active!]
        case "ended": active = cert("lens-main", .adHoc, days: -3); certs = [active!]
        case "stack":
            certs = [cert("lens-dev", .development, days: 41),
                     cert("lens-old", .adHoc, days: 90, revoked: true, checkedDaysAgo: 12),
                     main]
        case "stack2": certs = [cert("lens-dev", .development, days: 41), main]
        case "nocert": certs = []; active = nil
        case let s where s.hasPrefix("fan-"): certs = Self.fanLensCertificates(s, team: team); active = certs.last
        default: break
        }

        var apps: [InstalledApp] = []
        if state != "empty" {
            let wanted = ["com.reddit.Reddit", "com.google.ios.youtube", "com.burbn.instagram", "com.spotify.client",
                          "com.zhiliaoapp.musically", "ph.telegra.Telegraph", "net.whatsapp.WhatsApp", "com.atebits.Tweetie2",
                          "com.toyopagroup.picaboo", "com.facebook.Facebook"]
            var groups = wanted.compactMap { catalogue.group(for: $0) }
            for item in catalogue.trending {
                guard let id = item.build?.bundleID, let g = catalogue.group(for: id), !groups.contains(where: { $0.id == g.id }),
                      !g.name.contains(where: { "()[]".contains($0) }), g.name.count <= 16 else { continue }
                groups.append(g)
            }
            if groups.count < 8 {
                // Clean names with Apple's artwork only, so the fixture reads like a real library.
                let extra = catalogue.groups.values.sorted { $0.builds.count > $1.builds.count }
                    .filter { g in !groups.contains { $0.id == g.id } }
                    .filter { g in g.name.count <= 16 && !g.name.contains { "()[]-".contains($0) }
                        && g.iconURL.map { AppGroup.iconTier($0) <= 1 } == true }
                groups += extra.prefix(8 - groups.count)
            }
            if groups.count > 8 { groups = Array(groups.prefix(8)) }
            if state == "one" { groups = Array(groups.dropFirst().prefix(1)) }
            var madeUpdate = state == "one"
            for (i, g) in groups.enumerated() {
                let newest = g.builds.max { VersionOrder.compare($0.version, $1.version) < 0 } ?? g.newest
                var build = newest
                // One app (the first with an older build in the feed) sits a version behind, so it has an update.
                if !madeUpdate, let older = g.builds.first(where: { VersionOrder.newer(newest.version, than: $0.version) }) {
                    build = older
                    madeUpdate = true
                }
                apps.append(InstalledApp(installedBundleID: g.id, originalBundleID: build.bundleID, name: g.name,
                                         variant: catalogue.variant(of: build), version: build.version,
                                         sizeBytes: build.size, iconURL: g.iconURL, iconPNG: nil,
                                         sourceName: build.sourceName, downloadURL: build.downloadURL, teamID: team,
                                         secondCopy: false, installedAt: Date.now.addingTimeInterval(-Double(i) * 86_400)))
            }
        }
        applyLibraryFixture(certificates: certs, active: active, library: apps)
        if light { updatePrefs { $0.appearance = .light } }   // in memory only while the fixture is on
        switch state {
        case "settings": librarySheet = .settings
        default: break
        }
    }
}
#endif
