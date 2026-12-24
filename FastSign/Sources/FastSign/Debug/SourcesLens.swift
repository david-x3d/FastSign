#if DEBUG
import Foundation
import SwiftUI

/// DEBUG lenses for user sources: `-FSLens sources-<state>`, fake sources in memory only
/// (CatalogueStore.sourcesFixture): nothing is fetched, written to disk or installed while it's on.
///   sources-list             Discover's Sources side with three shelves (one unreachable, one with no icon)
///   sources-one              the Sources side with a single source (two rows of apps)
///   sources-empty            the Sources side with none added
///   sources-apps             one source's page (Nightfall)
///   sources-apps-failing     the unreachable source's page (Studio Builds)
///   sources-add              Add Source's preview of a found source, over the Sources side
///   sources-add-included     the same preview for a source FastSign's catalogue already gathers
///   sources-clipboard        Discover's FastSign side with the copied-link card
///   sources-clipboard-empty  the empty Sources side with the copied-link card
///   sources-browse           Discover's FastSign side with sources added (no sources section there any more)
///   sources-side             Discover on the Sources side with the phone's real sources, no fakes
/// Apps are real catalogue builds relabelled as the fake sources' (real names and icons); with no catalogue
/// (offline) they're made up and have no icons.
extension AppModel {
    func openSourcesLens(_ name: String) async {
        showOnboarding = false
        tab = .browse
        browsePath = NavigationPath()
        let sourcesSide = !["sources-browse", "sources-clipboard"].contains(name)
        UserDefaults.standard.set((sourcesSide ? DiscoverSide.sources : .fastSign).rawValue, forKey: DiscoverSide.storageKey)
        if name == "sources-side" { return }
        for _ in 0..<300 where !catalogue.fullyLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        let fixture = Self.sourcesLensFixture(catalogue)
        switch name {
        case "sources-empty", "sources-clipboard-empty": catalogue.applySourceFixture([])
        case "sources-one": catalogue.applySourceFixture(Array(fixture.prefix(1)))
        default: catalogue.applySourceFixture(fixture)
        }
        switch name {
        case "sources-apps":
            if let first = fixture.first { browsePath.append(SourceRoute(id: first.0.id)) }
        case "sources-apps-failing":
            if let failing = fixture.first(where: { $0.0.problem != nil }) { browsePath.append(SourceRoute(id: failing.0.id)) }
        case "sources-add":
            try? await Task.sleep(for: .milliseconds(500))
            sourceLink = SourceLinkRequest(text: "", candidate: Self.sourcesLensCandidate(catalogue))
        case "sources-add-included":
            try? await Task.sleep(for: .milliseconds(500))
            var candidate = Self.sourcesLensCandidate(catalogue)
            let gathered = catalogue.groups.values.lazy.flatMap(\.builds).first { $0.sourceID == nil && $0.sourceURL != nil }
            if let url = gathered?.sourceURL { candidate.url = url }
            sourceLink = SourceLinkRequest(text: "", candidate: candidate)
        case "sources-clipboard", "sources-clipboard-empty":
            SourceClipboard.shared.pin()
        default:
            break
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
        LensSource(name: "Nightfall", host: "nightfall.example", iconFromApp: true, apps: 8, checkedAgo: 300,
                   problem: nil, skipped: []),
        LensSource(name: "Pocket Emulators", host: "pocket-emu.example", iconFromApp: false, apps: 5, checkedAgo: 26 * 3600,
                   problem: nil, skipped: ["Old Builder", "App 7"]),
        LensSource(name: "Studio Builds", host: "builds.studio.example", iconFromApp: true, apps: 3, checkedAgo: 3 * 86_400,
                   problem: SourceProblem.unreachable.message, skipped: []),
    ]

    /// Catalogue apps with clean names and Apple's artwork, most builds first.
    /// Falls back to any short name with an icon when too few have Apple's artwork, so the shelves never go blank.
    private static func lensGroups(_ catalogue: CatalogueStore, skip: Int, count: Int) -> [AppGroup] {
        let sorted = catalogue.groups.values
            .sorted { $0.builds.count != $1.builds.count ? $0.builds.count > $1.builds.count : $0.id < $1.id }
        var clean = sorted.filter(\.isLensFriendly)
        if clean.count < skip + count {
            clean = sorted.filter { $0.iconURL != nil && $0.name.count <= 16 && !$0.name.contains { "()[]-".contains($0) } }
        }
        return Array(clean.dropFirst(skip).prefix(count))
    }

    static func sourcesLensFixture(_ catalogue: CatalogueStore) -> [(SourceRecord, [CatalogueBuild], [SkippedApp])] {
        var used = 0
        let day = { (ago: Int) in
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            return formatter.string(from: Date.now.addingTimeInterval(-Double(ago) * 86_400))
        }
        return lensSources.map { source in
            let url = URL(string: "https://\(source.host)/apps.json")!
            let groups = lensGroups(catalogue, skip: 20 + used, count: source.apps)
            used += source.apps
            var builds: [CatalogueBuild] = groups.enumerated().map { index, group in
                var build = relabelled(group, source: source.name, url: url, host: source.host)
                build.date = day(index + used)
                return build
            }
            if builds.isEmpty {
                builds = (0..<source.apps).map { index in
                    CatalogueBuild(rawName: ["Reader", "Notes", "Pixel Kit", "Arcade", "Weather Now", "Tasks"][index % 6],
                                   bundleID: "example.lens.\(source.host).\(index)", developer: source.name,
                                   version: "1.\(index).0", date: day(index), size: 24_000_000, minOS: "16.0", iconURL: nil,
                                   downloadURL: URL(string: "https://\(source.host)/ipa/\(index).ipa")!,
                                   sourceName: source.name, sourceURL: url, appURL: nil, pickNote: nil,
                                   sourceID: url.absoluteString)
                }
            }
            let record = SourceRecord(url: url, name: source.name, iconURL: source.iconFromApp ? builds.first?.iconURL : nil,
                                      appCount: builds.count, addedAt: .now.addingTimeInterval(-30 * 86_400),
                                      refreshedAt: .now.addingTimeInterval(-source.checkedAgo), problem: source.problem,
                                      skipped: source.skipped.count)
            return (record, builds, source.skipped.map { SkippedApp(name: $0, reason: .noDownload) })
        }
    }

    /// The group's newest build, as if a fake source at `host` listed it.
    private static func relabelled(_ group: AppGroup, source name: String, url: URL, host: String) -> CatalogueBuild {
        var build = group.newest
        build.sourceName = name
        build.sourceID = url.absoluteString
        build.sourceURL = url
        build.feedID = nil
        build.facts = nil
        build.pickNote = nil
        build.downloadURL = URL(string: "https://\(host)/ipa/\(group.id).ipa")!
        return build
    }

    /// What Add Source found at a pasted link: a source not yet added, with one app it can't read.
    static func sourcesLensCandidate(_ catalogue: CatalogueStore) -> SourceCandidate {
        let url = URL(string: "https://apps.harbourlight.example/source.json")!
        let builds: [CatalogueBuild] = lensGroups(catalogue, skip: 60, count: 9).map { group in
            var build = relabelled(group, source: "Harbourlight", url: url, host: "apps.harbourlight.example")
            build.rawName = group.name
            return build
        }
        let parsed = ParsedSource(name: "Harbourlight", identifier: "example.harbourlight", iconURL: builds.first?.iconURL,
                                  builds: builds, skipped: [SkippedApp(name: "Legacy Tool", reason: .notHTTPS)])
        return SourceCandidate(url: url, parsed: parsed, file: SourceFile(Data()))
    }
}
#endif
