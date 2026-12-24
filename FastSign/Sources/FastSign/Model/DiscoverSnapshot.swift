import Foundation

/// What Discover's first screen needs from the whole catalogue: the category shelves and FastSign's own builds of the
/// apps it shows (covers, picks, latest, trending). Saved after each complete grouping; at launch it paints the
/// real shelves straight away while the cached catalogue decodes and groups (about a second on a recent iPhone).
/// A cache only: it never outlives the next complete grouping, and a bad or old file is ignored.
struct DiscoverSnapshot: Codable, Sendable {
    static let schema = 2
    private static let file = "discover-snapshot.json"

    var schema = Self.schema
    var shelves: [CategoryShelf]
    var builds: [CatalogueBuild]

    nonisolated static func make(shelves: [CategoryShelf], groups: [String: AppGroup], picks: [CatalogueBuild],
                                 latest: [CatalogueBuild], trending: [TrendingItem]) -> DiscoverSnapshot {
        var keys: [String] = []
        for shelf in shelves { keys += shelf.ranked.prefix(3) }
        keys += picks.map(\.groupKey)
        keys += latest.map(\.groupKey)
        keys += trending.compactMap { $0.build?.groupKey }
        var seen = Set<String>()
        let builds = keys.filter { seen.insert($0).inserted }.flatMap { groups[$0].map(shown) ?? [] }
        return DiscoverSnapshot(shelves: shelves, builds: builds)
    }

    /// The user's sources are read from disk a moment later, and can have a hundred thousand builds of these apps, each
    /// with a description to read from the source's file. An app only they have is shown by a few.
    private nonisolated static func shown(_ group: AppGroup) -> [CatalogueBuild] {
        let own = group.builds.filter { $0.sourceID == nil }
        return own.isEmpty ? Array(group.builds.prefix(5)) : own
    }

    nonisolated func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        Disk.saveData(data, Self.file, in: .caches)
    }

    nonisolated static func restore() async -> DiscoverSnapshot? {
        await Task.detached(priority: .userInitiated) {
            guard let data = Disk.loadData(file, in: .caches),
                  let saved = try? JSONDecoder().decode(DiscoverSnapshot.self, from: data),
                  saved.schema == schema else { return nil }
            return saved
        }.value
    }
}
