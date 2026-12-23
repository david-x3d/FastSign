import Foundation

/// Search inside the user's own sources. Search has the whole catalogue; this answers "is it in what I added?".
enum SourceSearch {
    struct Row: Identifiable, Sendable {
        let build: CatalogueBuild
        /// Folded once, so a keystroke only compares.
        let name: String
        let nameWords: [String]
        let rest: String
        var id: String { build.id }

        init(build: CatalogueBuild, name: String, others: [String]) {
            self.build = build
            self.name = SearchIndex.fold(name)
            nameWords = SearchIndex.words(self.name)
            rest = SearchIndex.fold(others.joined(separator: "\n"))
        }
    }

    /// Rows with every word of the query in them: the name first (from its start, then from a word's start, then
    /// anywhere), then those matched by developer, tweak, bundle ID or source. Rows that match alike keep their order.
    static func find(_ query: String, in rows: [Row], limit: Int = 200) -> [Row] {
        let folded = SearchIndex.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let words = SearchIndex.words(folded)
        guard !words.isEmpty else { return [] }
        var tiers: [[Row]] = [[], [], [], []]
        for (i, row) in rows.enumerated() {
            if i & 511 == 0, Task.isCancelled { return [] }
            if row.name.hasPrefix(folded) {
                tiers[0].append(row)
            } else if words.allSatisfy({ word in row.nameWords.contains { $0.hasPrefix(word) } }) {
                tiers[1].append(row)
            } else if words.allSatisfy(row.name.contains) {
                tiers[2].append(row)
            } else if words.allSatisfy({ row.name.contains($0) || row.rest.contains($0) }) {
                tiers[3].append(row)
            }
        }
        return Array(tiers.joined().prefix(limit))
    }
}
