import Foundation

/// Builds into apps.
enum Grouping {
    /// Every file once. Our store has lots of builds from other sources too, so go by the link as well. The first one
    /// wins, so put our own first.
    static func groups(_ builds: [CatalogueBuild]) -> [String: AppGroup] { pass(builds).groups }

    /// The groups and what they were made from. If an app's builds are the same as last time, keep its group and save
    /// the work.
    struct Pass: Sendable {
        var groups: [String: AppGroup] = [:]
        fileprivate var builds: [String: [CatalogueBuild]] = [:]
    }

    static func pass(_ builds: [CatalogueBuild], after last: Pass = Pass()) -> Pass {
        var byKey: [String: [CatalogueBuild]] = [:]
        var seen = Set<String>()
        var links = Set<String>()
        for build in builds where seen.insert(build.id).inserted && links.insert(build.downloadURL.absoluteString).inserted {
            byKey[build.groupKey, default: []].append(build)
        }
        // The most crowded first, so no core is left with a huge one at the end.
        let lists = byKey.filter { last.builds[$0.key] != $0.value }.sorted { $0.value.count > $1.value.count }
        let made = lists.parallelMap { key, list in
            let sorted = list.sorted { a, b in
                if a.date != b.date { return a.date > b.date }
                return VersionOrder.compare(a, b) > 0
            }
            let name = NameCleaner.groupName(sorted)
            return AppGroup(id: key, name: name, builds: withoutAppleIDCuts(sorted, key: key, name: name))
        }
        var groups = last.groups.filter { byKey[$0.key] != nil }
        for group in made { groups[group.id] = group }
        return Pass(groups: groups, builds: byKey)
    }

    /// Bundle IDs that belong to another app. Unless there's really an app with that ID.
    static func aliases(_ builds: [CatalogueBuild], groups: [String: AppGroup]) -> [String: String] {
        var out: [String: String] = [:]
        for build in builds where build.canonicalAppID != nil {
            let listed = build.listedID.lowercased()
            let target = build.groupKey
            if listed != target, groups[listed] == nil, out[listed] == nil { out[listed] = target }
        }
        return out
    }

    // "No plugins", "no extensions" and SideStore builds are for people without a certificate. You have one, so they
    // only get in the way. They stay if there's no full build.
    private static let cutDown = try! NSRegularExpression(pattern: #"(?i)(?<![a-z])no[ ._-]?(?:plugins?|extensions?)(?![a-z])"#)
    private static let sideStore = try! NSRegularExpression(pattern: #"(?i)side ?store"#)

    static func withoutAppleIDCuts(_ builds: [CatalogueBuild], key: String, name: String) -> [CatalogueBuild] {
        func has(_ pattern: NSRegularExpression, _ text: String) -> Bool {
            pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        /// Neither word is in there, so don't bother looking closer. In links, letters can be written as codes.
        func cannotBeCut(_ text: String, link: Bool = false) -> Bool {
            guard let plain = PlainText(text) else { return false }
            return !plain.contains("plugin") && !plain.contains("extension") && !(link && plain.hasLetterCode)
        }
        let cut = Set(builds.filter {
            (!cannotBeCut($0.rawName) && has(cutDown, $0.rawName))
                || (!cannotBeCut($0.downloadURL.absoluteString, link: true) && has(cutDown, $0.downloadURL.lastPathComponent))
        }.map(\.id))
        let bundled = key.hasPrefix("com.sidestore.") ? []
            : Set(builds.filter { PlainText($0.rawName)?.contains("side") ?? true && has(sideStore, $0.rawName) }.map(\.id))
        guard !cut.isEmpty || !bundled.isEmpty else { return builds }
        func line(_ build: CatalogueBuild) -> String {
            NameCleaner.label(rawName: build.rawName, groupName: name, source: build.sourceName)?.name.lowercased() ?? ""
        }
        let full = builds.filter { !cut.contains($0.id) && !bundled.contains($0.id) }
        let fullLines = Set(full.map(line))
        let kept = builds.filter { build in
            if bundled.contains(build.id) { return full.isEmpty }
            if cut.contains(build.id) { return !fullLines.contains(line(build)) }
            return true
        }
        return kept.isEmpty ? builds : kept
    }

    /// What Get would install for this build. Same rule as for updates.
    static func current(_ build: CatalogueBuild, in groups: [String: AppGroup]) -> CatalogueBuild {
        groups[build.groupKey]?.freshest(like: build) ?? build
    }
}
