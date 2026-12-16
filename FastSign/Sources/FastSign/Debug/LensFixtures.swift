#if DEBUG
import Foundation

/// Shared fakes for the DEBUG lenses, in memory only.
enum LensFixture {
    /// Alex Morgan's team, which signs most lens apps.
    static let team = "QX7M2K4L9A"

    /// A fake certificate ending `days` from now; the extra hour keeps the day count from rounding down.
    static func certificate(id: String, holder: String = "Alex Morgan", team: String = LensFixture.team,
                            kind: Certificate.Kind, days: Int, revoked: Bool = false,
                            checkedDaysAgo: Int = 0) -> Certificate {
        let role = kind == .development ? "Apple Development" : "Apple Distribution"
        return Certificate(id: id, name: "\(role): \(holder) (\(team))", teamID: team, teamName: holder,
                           kind: kind, applicationIdentifier: "\(team).*",
                           expires: Date.now.addingTimeInterval(Double(days) * 86_400 + 3_600),
                           deviceCount: 3, includesThisDevice: true, grantedEntitlements: [], appGroups: [],
                           revoked: revoked,
                           checkedAt: Date.now.addingTimeInterval(-Double(checkedDaysAgo) * 86_400 - 7_200))
    }
}

extension AppGroup {
    /// A short plain name and Apple's artwork, so a fixture reads like a real library.
    var isLensFriendly: Bool {
        name.count <= 16 && !name.contains { "()[]-".contains($0) }
            && iconURL.map { AppGroup.iconTier($0) <= 1 } == true
    }
}

extension AppModel {
    /// A fake library record for `build`, installed `daysAgo` days ago. With no `signer` it carries only the team.
    func lensApp(_ group: AppGroup, build: CatalogueBuild, signer: Certificate?, daysAgo: Int,
                 installedID: String? = nil, originalID: String? = nil, version: String? = nil,
                 secondCopy: Bool = false) -> InstalledApp {
        InstalledApp(installedBundleID: installedID ?? group.id, originalBundleID: originalID ?? build.bundleID,
                     name: group.name, variant: catalogue.variant(of: build), version: version ?? build.version,
                     sizeBytes: build.size, iconURL: group.iconURL, iconPNG: nil, sourceName: build.sourceName,
                     downloadURL: build.downloadURL, teamID: signer?.teamID ?? LensFixture.team,
                     secondCopy: secondCopy, installedAt: Date.now.addingTimeInterval(-Double(daysAgo) * 86_400),
                     certificateID: signer?.id, signerName: signer.map { Pass.holder($0) },
                     signerExpires: signer?.expires)
    }
}

extension AppModel {
    /// The app a lens shows: `-FSLensApp <bundle ID>`, else `fallback`. `-FSLensApp fastsign` adds FastSign itself to
    /// the catalogue as an ordinary app first, for screenshots of it being customised and installed.
    func lensAppID(default fallback: String) async -> String {
        let wanted = UserDefaults.standard.string(forKey: "FSLensApp") ?? fallback
        guard wanted == "fastsign" else { return wanted }
        let id = "dev.fastsign.app"
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = CatalogueBuild(rawName: "FastSign", bundleID: id, developer: "FastSign", version: version,
                                   date: "", size: 7_456_587, minOS: "17.0",
                                   iconURL: Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
                                   downloadURL: URL(string: "https://fastsign.dev/ios/FastSign.ipa")!,
                                   sourceName: "FastSign", sourceURL: nil, appURL: nil, pickNote: nil,
                                   feedID: nil, displayName: "FastSign", facts: nil)
        catalogue.sourceBuilds["lens-fastsign"] = [build]
        catalogue.regroup()
        for _ in 0..<50 where catalogue.group(for: id) == nil { try? await Task.sleep(for: .milliseconds(100)) }
        return id
    }
}
#endif
