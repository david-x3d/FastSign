#if DEBUG
import Foundation

/// DEBUG lens: `-FSLens library-<state>` shows Library with fake certificates and a fake library,
/// in memory only (AppModel.lensFixture), built from real catalogue builds so icons, names and updates are real.
/// States: full, one, empty, ending, revoked, ended, stack, stack2, settings, nocert, and the certificate fan:
/// fan-1, fan-2, fan-5 (one revoked, one ended) and fan-open (fan-5, fanned out). See FanLens.swift.
/// The apps section: apps-8, apps-needs, apps-40, apps-empty, apps-fan. See LibraryAppsLens.swift.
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

        func cert(_ id: String, _ kind: Certificate.Kind, days: Int, revoked: Bool = false,
                  checkedDaysAgo: Int = 0) -> Certificate {
            LensFixture.certificate(id: id, kind: kind, days: days, revoked: revoked, checkedDaysAgo: checkedDaysAgo)
        }
        let main = cert("lens-main", .adHoc, days: 212)
        var certs = [main]
        var active: Certificate? = main
        func only(_ certificate: Certificate) { active = certificate; certs = [certificate] }
        switch state {
        case "ending": only(cert("lens-main", .adHoc, days: 6))
        case "revoked": only(cert("lens-main", .adHoc, days: 212, revoked: true, checkedDaysAgo: 12))
        case "ended": only(cert("lens-main", .adHoc, days: -3))
        case "stack":
            certs = [cert("lens-dev", .development, days: 41),
                     cert("lens-old", .adHoc, days: 90, revoked: true, checkedDaysAgo: 12),
                     main]
        case "stack2": certs = [cert("lens-dev", .development, days: 41), main]
        case "nocert": certs = []; active = nil
        case let fan where fan.hasPrefix("fan-"): certs = Self.fanLensCertificates(fan); active = certs.last
        default: break
        }

        var apps: [InstalledApp] = []
        if state != "empty" {
            let wanted = ["com.reddit.Reddit", "com.google.ios.youtube", "com.burbn.instagram", "com.spotify.client",
                          "com.zhiliaoapp.musically", "ph.telegra.Telegraph", "net.whatsapp.WhatsApp", "com.atebits.Tweetie2",
                          "com.toyopagroup.picaboo", "com.facebook.Facebook"]
            var groups = wanted.compactMap { catalogue.group(for: $0) }
            for item in catalogue.trending {
                guard let id = item.build?.bundleID, let group = catalogue.group(for: id),
                      !groups.contains(where: { $0.id == group.id }),
                      !group.name.contains(where: { "()[]".contains($0) }), group.name.count <= 16 else { continue }
                groups.append(group)
            }
            if groups.count < 8 {
                let extra = catalogue.groups.values.sorted { $0.builds.count > $1.builds.count }
                    .filter { group in !groups.contains { $0.id == group.id } && group.isLensFriendly }
                groups += extra.prefix(8 - groups.count)
            }
            if groups.count > 8 { groups = Array(groups.prefix(8)) }
            if state == "one" { groups = Array(groups.dropFirst().prefix(1)) }
            var madeUpdate = state == "one"
            for (index, group) in groups.enumerated() {
                let newest = group.builds.max { VersionOrder.compare($0.version, $1.version) < 0 } ?? group.newest
                var build = newest
                // One app (the first with an older build in the feed) sits a version behind, so it has an update.
                if !madeUpdate,
                   let older = group.builds.first(where: { VersionOrder.newer(newest.version, than: $0.version) }) {
                    build = older
                    madeUpdate = true
                }
                apps.append(lensApp(group, build: build, signer: nil, daysAgo: index))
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
