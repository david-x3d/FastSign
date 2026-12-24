import Foundation

/// Builds into apps.
enum Grouping {
    /// One file once: by build id, and by download link, since the feed carries other repos' builds under its own
    /// ids (a source's copy of a file the catalogue has adds nothing). Earlier builds win, so callers put the
    /// catalogue's first.
    static func groups(_ builds: [CatalogueBuild]) -> [String: AppGroup] { pass(builds).groups }

    /// The groups, with the builds each was made from: the next pass keeps every group whose builds are the same, so a
    /// change in one source doesn't work out every other app again.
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

    /// Listed bundle IDs that lead to another app's group, for the builds the feed files under that app. An ID that has
    /// a group of its own keeps it.
    static func aliases(_ builds: [CatalogueBuild], groups: [String: AppGroup]) -> [String: String] {
        var out: [String: String] = [:]
        for build in builds where build.canonicalAppID != nil {
            let listed = build.listedID.lowercased()
            let target = build.groupKey
            if listed != target, groups[listed] == nil, out[listed] == nil { out[listed] = target }
        }
        return out
    }

    // FastSign signs with the person's own certificate, so builds cut down for Apple ID signers only crowd the
    // list: "no plugins" or "no extensions" editions (a free account's app ID limit), and copies with SideStore
    // bundled in. A cut is dropped only when the full build is there too, so no tweak or app disappears.
    private static let cutDown = try! NSRegularExpression(pattern: #"(?i)(?<![a-z])no[ ._-]?(?:plugins?|extensions?)(?![a-z])"#)
    private static let sideStore = try! NSRegularExpression(pattern: #"(?i)side ?store"#)

    static func withoutAppleIDCuts(_ builds: [CatalogueBuild], key: String, name: String) -> [CatalogueBuild] {
        func has(_ pattern: NSRegularExpression, _ text: String) -> Bool {
            pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        /// Neither word is in it, so there's no need to look closer. A letter in a link can also be written as its code.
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

    /// `build` as a Get should install it (AppGroup.freshest(like:)): the same rule as the update check.
    static func current(_ build: CatalogueBuild, in groups: [String: AppGroup]) -> CatalogueBuild {
        groups[build.groupKey]?.freshest(like: build) ?? build
    }
}
