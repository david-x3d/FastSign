import Foundation

/// One search result: an app (its group, every source and build line in one), and the build line the query
/// named when it matched a tweak rather than the app ("taurus" finds YouTube on its Taurus line).
struct SearchHit: Identifiable, Hashable, Sendable {
    var group: AppGroup
    /// The matched build line ("taurus"), or nil when the app itself matched.
    var line: String?
    var score: Int
    var id: String { group.id }
}

/// Search over the catalogue, built off the main actor with the groups. Every text is lower-cased and
/// diacritic-folded once ("Pokémon" matches "pokemon"), and split into words, so a keystroke does plain prefix
/// and substring checks, with a small typo allowance ("spotfy", "youtueb") only when nothing matched exactly.
/// Matches the app's name, its developers, its tweak and build names and its bundle ID.
struct SearchIndex: Sendable {
    struct Entry: Sendable {
        var name: String             // folded group name
        var nameWords: [String]
        var developers: [String]     // folded, unique
        /// Folded raw build names and tweak names, unique, each with the build line it belongs to.
        var raws: [(text: String, line: String)]
        /// Words of the developers, tweaks and build names (not the app name), unique, for word and typo matches.
        var otherWords: [(word: String, line: String?)]
        /// UTF-8 of nameWords and otherWords, made once for the typo check.
        var nameBytes: [[UInt8]]
        var otherBytes: [[UInt8]]
        var bundleID: String         // lowercased
        var group: AppGroup
    }
    var entries: [Entry] = []

    /// Words kept per app beyond its name: a bundle ID with hundreds of different build names shouldn't make
    /// every keystroke slow or match everything.
    static let maxWordsPerApp = 96

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Letters and digits only, split at everything else: "YTKACE (1.2.2) - Bonus" -> ["ytkace", "1", "2", "2", "bonus"].
    static func words(_ folded: String) -> [String] {
        folded.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// `last`: the index before this one. Apps that are still the same keep their entries.
    static func build(_ groups: [String: AppGroup], after last: SearchIndex = SearchIndex()) -> SearchIndex {
        let known = Dictionary(last.entries.map { ($0.group.id, $0) }, uniquingKeysWith: { a, _ in a })
        return SearchIndex(entries: Array(groups.values).parallelMap { group in
            if let entry = known[group.id], entry.group == group { return entry }
            return entry(group)
        })
    }

    private static func entry(_ group: AppGroup) -> Entry {
        var rawSeen = Set<String>()
        var raws: [(text: String, line: String)] = []
        var developerSeen = Set<String>()
        var developers: [String] = []
        var wordSeen = Set<String>()
        var others: [(word: String, line: String?)] = []
        let nameFolded = fold(group.name)
        let nameWords = words(nameFolded)
        func keep(_ word: String) -> Bool {
            word.count > 1 && others.count < maxWordsPerApp && wordSeen.insert(word).inserted
        }
        for build in group.builds {
            let line = group.line(of: build)
            for text in [build.rawName] + (build.facts?.tweaks ?? []) {
                let folded = fold(text)
                guard !folded.isEmpty, rawSeen.insert(folded).inserted else { continue }
                raws.append((folded, line))
                for word in words(folded) where !nameWords.contains(word) && keep(word) { others.append((word, line)) }
            }
            let developer = fold(NameCleaner.sourceLabel(build.developer))
            if !developer.isEmpty, developerSeen.insert(developer).inserted {
                developers.append(developer)
                for word in words(developer) where keep(word) { others.append((word, nil)) }
            }
        }
        return Entry(name: nameFolded, nameWords: nameWords, developers: developers, raws: raws, otherWords: others,
                     nameBytes: nameWords.map { Array($0.utf8) }, otherBytes: others.map { Array($0.word.utf8) },
                     bundleID: group.id, group: group)
    }

    /// Tiers, best first: the name exactly, the name's start, a word in the name starting with the query, the name
    /// anywhere, every query word starting a word of the app (name, tweak, developer), a tweak or build name, a
    /// developer, the bundle ID, then near misses (one typo in 4 to 7 letters, two from 8). Apps with more builds
    /// rank higher within a tier. Stops early when the task is cancelled (a newer keystroke).
    func search(_ query: String, limit: Int) -> [SearchHit] {
        let folded = Self.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !folded.isEmpty else { return [] }
        let queryWords = Self.words(folded)
        let queryBytes = queryWords.map { Array($0.utf8) }
        var hits: [SearchHit] = []
        for (position, entry) in entries.enumerated() {
            if position & 511 == 0, Task.isCancelled { return [] }
            guard let (score, line) = Self.score(entry, query: folded, queryWords: queryWords, queryBytes: queryBytes)
            else { continue }
            hits.append(SearchHit(group: entry.group, line: line, score: score + min(entry.group.builds.count, 99)))
        }
        if Task.isCancelled { return [] }
        return hits.sorted { $0.score != $1.score ? $0.score > $1.score : ($0.group.name, $0.group.id) < ($1.group.name, $1.group.id) }
            .prefix(limit).map { $0 }
    }

    private static func score(_ entry: Entry, query: String, queryWords: [String],
                              queryBytes: [[UInt8]]) -> (Int, String?)? {
        if entry.name == query { return (1000, nil) }
        if entry.name.hasPrefix(query) { return (900, nil) }
        if entry.nameWords.contains(where: { $0.hasPrefix(query) }) { return (800, nil) }
        if entry.name.contains(query) { return (700, nil) }
        guard !queryWords.isEmpty else { return nil }
        // Every query word starts a word somewhere in the app: "youtube taurus", "spotify eevee".
        var allInName = true
        var line: String?
        var allWords = true
        for word in queryWords {
            if entry.nameWords.contains(where: { $0.hasPrefix(word) }) { continue }
            allInName = false
            if let hit = entry.otherWords.first(where: { $0.word.hasPrefix(word) }) {
                if line == nil { line = hit.line }
            } else {
                allWords = false
                break
            }
        }
        if allWords { return (allInName ? 650 : 600, nonPlain(line)) }
        if let raw = entry.raws.first(where: { $0.text.contains(query) }) { return (500, nonPlain(raw.line)) }
        if entry.developers.contains(where: { $0.contains(query) }) { return (450, nil) }
        if query.count >= 4, entry.bundleID.contains(query) { return (query.contains(".") ? 550 : 400, nil) }
        // Near misses: each query word of 4+ letters within its allowance of the start of some word.
        var fuzzyLine: String?
        var inName = true
        for (word, bytes) in zip(queryWords, queryBytes) {
            let allowance = bytes.count >= 8 ? 2 : bytes.count >= 4 ? 1 : 0
            if allowance == 0 {
                // Short words must match exactly (a prefix), or every three letters would match half the catalogue.
                if entry.nameWords.contains(where: { $0.hasPrefix(word) }) { continue }
                inName = false
                guard let hit = entry.otherWords.first(where: { $0.word.hasPrefix(word) }) else { return nil }
                if fuzzyLine == nil { fuzzyLine = hit.line }
                continue
            }
            if entry.nameBytes.contains(where: { Fuzzy.near(bytes, $0, limit: allowance) }) { continue }
            inName = false
            guard let match = entry.otherBytes.firstIndex(where: { Fuzzy.near(bytes, $0, limit: allowance) })
            else { return nil }
            if fuzzyLine == nil { fuzzyLine = entry.otherWords[match].line }
        }
        return (inName ? 300 : 200, nonPlain(fuzzyLine))
    }

    private static func nonPlain(_ line: String?) -> String? {
        guard let line, !line.isEmpty else { return nil }
        return line
    }
}

/// Typo tolerance for search: optimal string alignment distance (insert, delete, substitute, swap two
/// neighbours) between a query word and the start of a word, so "spotfy" is 1 from "spotify" and "yuotube" 1
/// from "youtube". Bytes, not Characters: folded catalogue names are almost all ASCII and this runs per keystroke.
enum Fuzzy {
    /// Within `limit` of the word's start. A cheap first-letter check skips most words before any table is
    /// built: a typo in the very first letter is rare, a swap of the first two is allowed.
    static func near(_ query: [UInt8], _ word: [UInt8], limit: Int) -> Bool {
        guard let queryFirst = query.first, let wordFirst = word.first else { return false }
        let firstFits = queryFirst == wordFirst
            || (query.count > 1 && word.count > 1 && query[1] == wordFirst && queryFirst == word[1])
        return firstFits && prefixDistance(query, word, limit: limit) <= limit
    }

    /// The smallest distance from `query` to any prefix of `word` that is at least `query.count - limit` long.
    /// Returns `limit + 1` as soon as every alignment is over the limit.
    static func prefixDistance(_ query: [UInt8], _ word: [UInt8], limit: Int) -> Int {
        let n = query.count
        let m = min(word.count, n + limit)
        guard n > 0 else { return 0 }
        if m < n - limit { return limit + 1 }
        var prev2 = [Int](repeating: 0, count: m + 1)
        var prev = Array(0...m)
        var cur = [Int](repeating: 0, count: m + 1)
        for i in 1...n {
            cur[0] = i
            var rowMin = cur[0]
            if m > 0 {
                for j in 1...m {
                    let cost = query[i - 1] == word[j - 1] ? 0 : 1
                    var v = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
                    if i > 1, j > 1, query[i - 1] == word[j - 2], query[i - 2] == word[j - 1] { v = min(v, prev2[j - 2] + 1) }
                    cur[j] = v
                    rowMin = min(rowMin, v)
                }
            }
            if rowMin > limit { return limit + 1 }
            (prev2, prev, cur) = (prev, cur, prev2)
        }
        // `prev` holds the last row: the query against every prefix of the word.
        let from = max(0, n - limit)
        guard from <= m else { return limit + 1 }
        return prev[from...m].min() ?? limit + 1
    }
}
