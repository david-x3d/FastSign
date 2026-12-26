import Foundation

/// What Discover showed last time. Saved so there's something to look at right away, because loading everything takes
/// about a second. If it's old or broken we just don't use it.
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

    /// Sources come a moment later. They can have a hundred thousand builds of one app, so only take a few.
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
