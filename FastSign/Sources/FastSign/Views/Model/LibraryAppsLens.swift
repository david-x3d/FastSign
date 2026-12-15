#if DEBUG
import Foundation

/// DEBUG lenses for Library's apps, direction D "Triage", on top of `-FSLens library-*`
/// (fake certificates and library, in memory only; nothing installs, opens or reaches the engine):
///   library-apps-8      8 apps, all signed by the active Alex Morgan Ad hoc, nothing to do
///   library-apps-needs  one update keeping data, one update from another team (Brightline), one app on the
///                       revoked Alex Morgan (same team: plain Reinstall), one on the ended Kestrel Apps
///                       development pass (another team: Reinstall needs a delete first), one on Kestrel Apps
///                       ending in 6 days; the rest in two grid groups
///   library-apps-40     32 on the active pass (two same-named YouTube copies), 6 Brightline, 2 revoked
///   library-apps-empty  the certificates, no apps
///   library-apps-fan    8 apps (5 active, 2 Brightline, 1 revoked), the fan opened: cards count their apps
/// Certificates are the fan lens's five (FanLens.swift), plus Kestrel Apps Ad hoc ending in 6 days for `needs`.
extension AppModel {
    func openLibraryAppsLens(_ state: String) {
        let team = "QX7M2K4L9A"
        var certs = Self.fanLensCertificates("fan-5", team: team)
        func find(_ id: String) -> Certificate { certs.first { $0.id == "lens-fan-" + id }! }
        if state == "apps-needs" {
            let k = "K3S7T2R9LA"
            certs.insert(Certificate(id: "lens-fan-ending", name: "Apple Distribution: Kestrel Apps (\(k))", teamID: k,
                                     teamName: "Kestrel Apps", kind: .adHoc, applicationIdentifier: "\(k).*",
                                     expires: Date.now.addingTimeInterval(6 * 86_400 + 3_600), deviceCount: 3,
                                     includesThisDevice: true, grantedEntitlements: [], appGroups: [], revoked: false,
                                     checkedAt: Date.now.addingTimeInterval(-7_200)), at: 0)
        }
        let main = find("adhoc"), bright = find("bright"), revoked = find("rev")

        let need = state == "apps-40" ? 40 : state == "apps-needs" ? 11 : 10
        let groups = lensGroups(need)
        // Clamped, so a thin catalogue (offline) gives a smaller lens instead of a crash.
        func pick(_ list: [AppGroup], _ r: Range<Int>) -> ArraySlice<AppGroup> {
            list[min(r.lowerBound, list.count)..<min(r.upperBound, list.count)]
        }
        var apps: [InstalledApp] = []
        var day = 0
        /// An older build the update check (same line only) offers an update for. The newest build overall is
        /// often a one-off tweak upload with nothing older on its line, so any line will do.
        func olderOnLine(_ g: AppGroup) -> CatalogueBuild? {
            g.builds.first { g.update(from: $0.version, variant: g.variant(of: $0)) != nil }
        }
        func add(_ g: AppGroup, _ signer: Certificate, older: Bool = false, copyOf: Bool = false) {
            let newest = g.newest
            let build = older ? olderOnLine(g) ?? newest : newest
            // A second copy imported from a file: its own bundle ID and an older version, the same name.
            let original = copyOf ? build.bundleID + ".lens" : build.bundleID
            let version = copyOf ? (g.builds.first { VersionOrder.newer(newest.version, than: $0.version) }?.version ?? "1.0")
                                 : build.version
            apps.append(InstalledApp(installedBundleID: copyOf ? g.id + ".copy" : g.id, originalBundleID: original,
                                     name: g.name, variant: catalogue.variant(of: build), version: version,
                                     sizeBytes: build.size, iconURL: g.iconURL, iconPNG: nil, sourceName: build.sourceName,
                                     downloadURL: build.downloadURL, teamID: signer.teamID, secondCopy: copyOf,
                                     installedAt: Date.now.addingTimeInterval(-Double(day) * 86_400),
                                     certificateID: signer.id, signerName: Pass.holder(signer),
                                     signerExpires: signer.expires))
            day += 1
        }

        switch state {
        case "apps-8":
            groups.prefix(8).forEach { add($0, main) }
        case "apps-needs":
            let withOlder = groups.filter { olderOnLine($0) != nil }
            let updates = Array(withOlder.prefix(2))
            let rest = groups.filter { g in !updates.contains { $0.id == g.id } }
            if let a = updates.first { add(a, main, older: true) }
            if updates.count > 1 { add(updates[1], bright, older: true) }
            pick(rest, 0..<1).forEach { add($0, revoked) }
            pick(rest, 1..<2).forEach { add($0, find("ended")) }
            pick(rest, 2..<3).forEach { add($0, find("ending")) }
            pick(rest, 3..<7).forEach { add($0, main) }
            pick(rest, 7..<9).forEach { add($0, bright) }
        case "apps-40":
            groups.prefix(31).forEach { add($0, main) }
            if let yt = groups.first(where: { $0.id == "com.google.ios.youtube" }) ?? groups.first { add(yt, main, copyOf: true) }
            pick(groups, 31..<37).forEach { add($0, bright) }
            pick(groups, 37..<39).forEach { add($0, revoked) }
        case "apps-fan":
            groups.prefix(5).forEach { add($0, main) }
            pick(groups, 5..<7).forEach { add($0, bright) }
            pick(groups, 7..<8).forEach { add($0, revoked) }
        default:
            break   // apps-empty
        }
        applyLibraryFixture(certificates: certs, active: main, library: apps)
    }

    /// Real catalogue apps with clean names and Apple's artwork, the familiar ones first.
    private func lensGroups(_ n: Int) -> [AppGroup] {
        let wanted = ["com.spotify.client", "com.google.ios.youtube", "ph.telegra.Telegraph", "com.reddit.Reddit",
                      "com.burbn.instagram", "net.whatsapp.WhatsApp", "com.zhiliaoapp.musically", "com.atebits.Tweetie2",
                      "com.toyopagroup.picaboo", "com.facebook.Facebook", "com.hammerandchisel.discord"]
        var groups = wanted.compactMap { catalogue.group(for: $0) }
        func clean(_ g: AppGroup) -> Bool {
            g.name.count <= 16 && !g.name.contains { "()[]-".contains($0) } && g.iconURL != nil
        }
        for item in catalogue.trending where groups.count < n {
            guard let id = item.build?.bundleID, let g = catalogue.group(for: id), clean(g),
                  !groups.contains(where: { $0.id == g.id }) else { continue }
            groups.append(g)
        }
        if groups.count < n {
            let extra = catalogue.groups.values.sorted { $0.builds.count > $1.builds.count }
                .filter { g in clean(g) && !groups.contains { $0.id == g.id }
                    && g.iconURL.map { AppGroup.iconTier($0) <= 1 } == true }
            groups += extra.prefix(n - groups.count)
        }
        return Array(groups.prefix(n))
    }
}
#endif
