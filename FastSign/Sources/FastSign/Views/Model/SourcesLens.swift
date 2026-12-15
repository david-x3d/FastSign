#if DEBUG
import Foundation
import SwiftUI

/// DEBUG lenses for user sources: `-FSLens sources-<state>`, fake sources in memory only
/// (CatalogueStore.sourcesFixture): nothing is fetched, written to disk or installed while it's on.
///   sources-list    Browse > Sources with three sources (one checked today, one with skipped apps, one unreachable)
///   sources-empty   Sources with none added
///   sources-add     Add Source's confirmation for a found source
///   sources-apps    one source's page
///   sources-browse  Browse with "From your sources" under Latest
/// Apps are real catalogue builds relabelled as the fake sources' (real names and icons); with no catalogue
/// (offline) they're made up and have no icons.
extension AppModel {
    func openSourcesLens(_ name: String) async {
        showOnboarding = false
        for _ in 0..<300 where !catalogue.fullyLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        let fixture = Self.sourcesLensFixture(catalogue)
        catalogue.applySourceFixture(name == "sources-empty" ? [] : fixture)
        tab = .browse
        browsePath = NavigationPath()
        switch name {
        case "sources-browse":
            break
        case "sources-apps":
            browsePath.append(ListRoute.sources)
            if let first = fixture.first { browsePath.append(SourceRoute(id: first.0.id)) }
        case "sources-add":
            browsePath.append(ListRoute.sources)
            try? await Task.sleep(for: .milliseconds(500))
            sourceLink = SourceLinkRequest(text: "", candidate: Self.sourcesLensCandidate(catalogue))
        default:
            browsePath.append(ListRoute.sources)
        }
    }

    private struct LensSource {
        var name: String
        var host: String
        var iconFromApp: Bool
        var apps: Int
        var checkedAgo: TimeInterval
        var problem: String?
        var skipped: [String]
    }

    private static let lensSources = [
        LensSource(name: "Nightfall Repo", host: "repo.nightfall.example", iconFromApp: true, apps: 6, checkedAgo: 300,
                   problem: nil, skipped: []),
        LensSource(name: "Pocket Emulators", host: "pocket-emu.example", iconFromApp: false, apps: 4, checkedAgo: 26 * 3600,
                   problem: nil, skipped: ["Old Builder", "App 7"]),
        LensSource(name: "Studio Builds", host: "builds.studio.example", iconFromApp: true, apps: 3, checkedAgo: 3 * 86_400,
                   problem: SourceProblem.unreachable.message, skipped: []),
    ]

    /// Catalogue apps with clean names and Apple's artwork, most builds first.
    private static func lensGroups(_ c: CatalogueStore, skip: Int, count: Int) -> [AppGroup] {
        let clean = c.groups.values
            .filter { g in g.name.count <= 16 && !g.name.contains { "()[]-".contains($0) } && g.iconURL.map { AppGroup.iconTier($0) <= 1 } == true }
            .sorted { $0.builds.count != $1.builds.count ? $0.builds.count > $1.builds.count : $0.id < $1.id }
        return Array(clean.dropFirst(skip).prefix(count))
    }

    static func sourcesLensFixture(_ c: CatalogueStore) -> [(SourceRecord, [CatalogueBuild], [SkippedApp])] {
        var used = 0
        let day = { (ago: Int) in
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            f.locale = Locale(identifier: "en_US_POSIX")
            return f.string(from: Date.now.addingTimeInterval(-Double(ago) * 86_400))
        }
        return lensSources.map { s in
            let url = URL(string: "https://\(s.host)/apps.json")!
            let groups = lensGroups(c, skip: 20 + used, count: s.apps)
            used += s.apps
            var builds: [CatalogueBuild] = groups.enumerated().map { i, g in
                var b = g.newest
                b.sourceName = s.name
                b.sourceID = url.absoluteString
                b.sourceURL = url
                b.feedID = nil
                b.facts = nil
                b.pickNote = nil
                b.downloadURL = URL(string: "https://\(s.host)/ipa/\(g.id).ipa")!
                b.date = day(i + used)
                return b
            }
            if builds.isEmpty {
                builds = (0..<s.apps).map { i in
                    CatalogueBuild(rawName: ["Reader", "Notes", "Pixel Kit", "Arcade", "Weather Now", "Tasks"][i % 6],
                                   bundleID: "example.lens.\(s.host).\(i)", developer: s.name, version: "1.\(i).0",
                                   date: day(i), size: 24_000_000, minOS: "16.0", iconURL: nil,
                                   downloadURL: URL(string: "https://\(s.host)/ipa/\(i).ipa")!, sourceName: s.name,
                                   sourceURL: url, appURL: nil, pickNote: nil, sourceID: url.absoluteString)
                }
            }
            let record = SourceRecord(url: url, name: s.name, iconURL: s.iconFromApp ? builds.first?.iconURL : nil,
                                      appCount: builds.count, addedAt: .now.addingTimeInterval(-30 * 86_400),
                                      refreshedAt: .now.addingTimeInterval(-s.checkedAgo), problem: s.problem,
                                      skipped: s.skipped.count)
            return (record, builds, s.skipped.map { SkippedApp(name: $0, reason: .noDownload) })
        }
    }

    /// What Add Source found at a pasted link: a source not yet added, with one app it can't read.
    static func sourcesLensCandidate(_ c: CatalogueStore) -> SourceCandidate {
        let url = URL(string: "https://apps.harbourlight.example/source.json")!
        let builds: [CatalogueBuild] = lensGroups(c, skip: 60, count: 9).map { g in
            var b = g.newest
            b.sourceName = "Harbourlight"
            b.sourceID = url.absoluteString
            b.sourceURL = url
            b.rawName = g.name
            b.feedID = nil
            b.facts = nil
            b.pickNote = nil
            b.downloadURL = URL(string: "https://apps.harbourlight.example/ipa/\(g.id).ipa")!
            return b
        }
        let parsed = ParsedSource(name: "Harbourlight", identifier: "example.harbourlight", iconURL: builds.first?.iconURL,
                                  builds: builds, skipped: [SkippedApp(name: "Legacy Tool", reason: .notHTTPS)])
        return SourceCandidate(url: url, parsed: parsed, data: Data(), etag: nil)
    }
}
#endif
