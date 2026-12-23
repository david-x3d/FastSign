import Foundation
import Observation

/// Searches you ran, newest first, kept on this phone only (UserDefaults), never sent anywhere. Clearable.
@MainActor
@Observable
final class RecentSearches {
    private(set) var items: [String] = []
    /// DEBUG lenses fill this in memory; nothing is written while it's on.
    @ObservationIgnored var inMemoryOnly = false

    static let key = "search.recents"
    static let limit = 8

    init() {
        items = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
    }

    /// Remembers a search (trimmed, at most `limit`, the same words once whatever their case).
    func add(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        items.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        items.insert(trimmed, at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        save()
    }

    func remove(_ query: String) {
        items.removeAll { $0 == query }
        save()
    }

    func clear() {
        items = []
        save()
    }

    func replace(with list: [String]) {
        inMemoryOnly = true
        items = list
    }

    private func save() {
        guard !inMemoryOnly else { return }
        UserDefaults.standard.set(items, forKey: Self.key)
    }
}

extension AppModel {
    /// The build a search row (or any list row naming an app) points its Get, Update or Open at.
    /// Installed: the installed copy's own line, so Open and Update never cross onto another tweak (an update when
    /// there is one, else the newest on that line). Not installed: the line the query named ("taurus"), else the
    /// group's usual row build (its Best Pick's line, or the newest).
    func rowBuild(for group: AppGroup, line: String? = nil) -> CatalogueBuild {
        if let installed = record(for: group.id), isInstalled(group.id) {
            if let update = group.update(from: installed.version, variant: installed.variant, tweak: installed.tweak) { return update }
            if let same = group.counterpart(of: installed.version, variant: installed.variant, tweak: installed.tweak) { return same }
        }
        if let line, let named = group.newest(onLine: line) { return named }
        return group.rowBuild
    }

    /// The quiet second line of a search row: the build lines the app comes in, the one the row installs first.
    /// "Taurus 2.1, also Plain and Chroma", "21.38.2, also Taurus, Chroma and 3 more". With one line, the build's
    /// own name or its version, as rows show it everywhere else.
    func linesText(for group: AppGroup, showing build: CatalogueBuild) -> String {
        // A build from one of the user's sources says which.
        let lead = build.sourceID == nil ? group.variant(of: build) ?? build.version
            : SourceText.subtitle(build, in: catalogue, showSource: true)
        let names = group.lineNames
        guard names.count > 1 else { return lead }
        let current = group.line(of: build)
        let others = names.filter { $0.line != current }.map { $0.line.isEmpty ? "Plain" : $0.name }
        return lead.isEmpty ? Self.listed(others, max: 3) : lead + ", also " + Self.listed(others, max: 2)
    }

    /// "A", "A and B", "A, B and 3 more".
    static func listed(_ items: [String], max: Int) -> String {
        if items.count <= max {
            if items.count <= 1 { return items.first ?? "" }
            return items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
        return items.prefix(max).joined(separator: ", ") + " and \(items.count - max) more"
    }
}
