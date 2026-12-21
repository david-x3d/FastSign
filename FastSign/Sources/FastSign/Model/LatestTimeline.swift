import Foundation

/// An immutable snapshot of the FastSign catalogue for the full Latest page: newest day first, stable order
/// inside each day, with its day headers already interleaved for a lazy list.
///
/// Built once off the main actor. Paging and prefetching are pure functions of the snapshot so a refresh can
/// never insert rows above someone who is already reading.
struct LatestTimeline: Sendable {
    static let initialCount = 40
    static let pageSize = 40
    static let prefetchLookahead = 12
    static let maxPrefetchURLs = 12
    static let maxPrefetchScan = 32
    static let maxPrefetchConcurrency = 3

    enum ID: Hashable, Sendable {
        case day(String)
        case build(String)
    }

    struct Day: Hashable, Sendable, Identifiable {
        /// The normalised UTC day, or "unknown" when the row had no usable date.
        let id: String
        let key: String
        let title: String
    }

    struct Item: Hashable, Sendable, Identifiable {
        enum Kind: Hashable, Sendable {
            case day(Day)
            case build(entryIndex: Int, lastInDay: Bool)
        }

        let id: ID
        let kind: Kind
        /// Position in the full interleaved item array; stable as batches append.
        let position: Int
    }

    /// Deduplicated builds in display order. Item indices point into this array.
    let entries: [CatalogueBuild]
    /// Day headers in display order.
    let days: [Day]
    /// Headers and build rows in display order, ready for ForEach.
    let items: [Item]
    let total: Int
    /// True while the source is the index's newest rows or a feed still streaming in.
    let isPartial: Bool
    /// The item position just after each build ordinal, so a build batch ends after its row.
    private let buildItemEnds: [Int]

    var isEmpty: Bool { total == 0 }

    init(builds: [CatalogueBuild], partial: Bool = false, now: Date = .now, timeZone: TimeZone = .current) {
        isPartial = partial
        var seen = Set<String>()
        seen.reserveCapacity(builds.count)
        var unique: [CatalogueBuild] = []
        unique.reserveCapacity(builds.count)
        for build in builds where seen.insert(build.id).inserted {
            unique.append(build)
        }

        let keys = unique.map { Self.dayKey($0.date) }
        var order = Array(unique.indices)
        // Newest day first. The feed already orders each day newest first, so the original index breaks ties.
        order.sort { a, b in
            let left = keys[a], right = keys[b]
            if left.isEmpty != right.isEmpty { return !left.isEmpty }
            if left != right { return left > right }
            return a < b
        }

        let sorted = order.map { unique[$0] }
        entries = sorted
        total = sorted.count

        var days: [Day] = []
        var items: [Item] = []
        var ends: [Int] = []
        days.reserveCapacity(min(sorted.count, 366))
        items.reserveCapacity(sorted.count + min(sorted.count, 366))
        ends.reserveCapacity(sorted.count)

        var start = 0
        while start < sorted.count {
            let key = keys[order[start]]
            var end = start + 1
            while end < sorted.count, keys[order[end]] == key { end += 1 }
            let day = Day(id: key.isEmpty ? "unknown" : key, key: key,
                          title: Self.dayTitle(key, now: now, timeZone: timeZone))
            days.append(day)
            items.append(Item(id: .day(day.id), kind: .day(day), position: items.count))
            for index in start..<end {
                let item = Item(id: .build(sorted[index].id),
                                kind: .build(entryIndex: index, lastInDay: index == end - 1),
                                position: items.count)
                items.append(item)
                ends.append(items.count)
            }
            start = end
        }
        self.days = days
        self.items = items
        buildItemEnds = ends
    }

    /// How many interleaved items cover the first `builds` visible rows (headers included).
    func itemCount(forBuilds builds: Int) -> Int {
        guard builds > 0, total > 0 else { return 0 }
        if builds >= total { return items.count }
        return buildItemEnds[builds - 1]
    }

    // MARK: Paging

    static func initialVisibleCount(total: Int) -> Int { min(max(0, total), initialCount) }

    static func nextVisibleCount(after current: Int, total: Int, by step: Int = pageSize) -> Int {
        let safeTotal = max(0, total)
        let shown = min(max(0, current), safeTotal)
        guard shown < safeTotal else { return safeTotal }
        return min(safeTotal, shown + max(1, step))
    }

    /// True once the row enters the lookahead just before the end of the visible batch.
    func shouldPrefetch(buildIndex: Int, visibleBuilds: Int, lookahead: Int = Self.prefetchLookahead) -> Bool {
        guard visibleBuilds < total, buildIndex >= 0, buildIndex < total else { return false }
        return buildIndex >= max(0, visibleBuilds - max(0, lookahead))
    }

    // MARK: Bounded image prefetch

    /// Icons for the rows just ahead of `buildIndex`: at most maxPrefetchURLs unique URLs, scanning no more
    /// than maxPrefetchScan rows, so a long run without icons cannot walk the whole catalogue.
    func prefetchIconURLs(after buildIndex: Int, limit: Int = Self.maxPrefetchURLs,
                          icon: (CatalogueBuild) -> URL? = { $0.iconURL }) -> [URL] {
        let cap = max(0, min(limit, Self.maxPrefetchURLs))
        guard cap > 0, total > 0 else { return [] }
        let first = max(0, buildIndex + 1)
        let last = min(total, first + Self.maxPrefetchScan)
        guard first < last else { return [] }
        var seen = Set<URL>()
        var urls: [URL] = []
        urls.reserveCapacity(cap)
        for index in first..<last {
            guard let url = icon(entries[index]), seen.insert(url).inserted else { continue }
            urls.append(url)
            if urls.count == cap { break }
        }
        return urls
    }

    /// Unique, capped URLs split into concurrent batches of at most maxPrefetchConcurrency.
    static func prefetchChunks(_ urls: [URL], concurrency: Int = Self.maxPrefetchConcurrency) -> [[URL]] {
        let size = max(1, min(concurrency, Self.maxPrefetchConcurrency))
        var seen = Set<URL>()
        var unique: [URL] = []
        for url in urls where seen.insert(url).inserted {
            unique.append(url)
            if unique.count == maxPrefetchURLs { break }
        }
        guard !unique.isEmpty else { return [] }
        return stride(from: 0, to: unique.count, by: size).map {
            Array(unique[$0..<min($0 + size, unique.count)])
        }
    }

    // MARK: Days

    /// A plain "YYYY-MM-DD" day when the value is a real calendar date, else empty.
    static func dayKey(_ raw: String) -> String {
        let prefix = String(raw.prefix(10))
        let bytes = Array(prefix.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return "" }
        for (offset, byte) in bytes.enumerated() where offset != 4 && offset != 7 {
            guard byte >= 48, byte <= 57 else { return "" }
        }
        let parts = prefix.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return "" }
        let year = parts[0], month = parts[1], day = parts[2]
        guard year > 0, (1...12).contains(month), (1...31).contains(day) else { return "" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return "" }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return "" }
        return prefix
    }

    /// Today and Yesterday, then weekday names for the rest of the week, then a short calendar date.
    static func dayTitle(_ key: String, now: Date, timeZone: TimeZone) -> String {
        guard !key.isEmpty else { return "Earlier" }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return key }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
            return key
        }
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let delta = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        switch delta {
        case 0:
            return "Today"
        case 1:
            return "Yesterday"
        case 2..<7:
            let weekday = calendar.component(.weekday, from: day)
            let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
            return names[(weekday - 1 + 7) % 7]
        default:
            let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: today)
            let month = months[max(0, min(11, parts[1] - 1))]
            return sameYear ? "\(parts[2]) \(month)" : "\(parts[2]) \(month) \(parts[0])"
        }
    }
}
