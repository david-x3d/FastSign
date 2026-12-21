import Foundation

nonisolated(unsafe) var checks = 0
nonisolated(unsafe) var failures = 0

func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    checks += 1
    if !ok {
        failures += 1
        print("FAIL: \(what())")
    }
}

let utc = TimeZone(identifier: "UTC")!
var utcCalendar = Calendar(identifier: .gregorian)
utcCalendar.timeZone = utc

func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

func build(_ id: String, day: String, icon: String? = nil, index: Int = 0) -> CatalogueBuild {
    CatalogueBuild(
        rawName: "Build \(id)",
        bundleID: "com.example.app\(index % 50)",
        developer: "tester",
        version: "1.\(index)",
        date: day,
        size: 1_000_000,
        minOS: nil,
        iconURL: icon.flatMap(URL.init(string:)),
        downloadURL: URL(string: "https://fastsign.dev/app/\(id)")!,
        sourceName: "FastSign",
        sourceURL: nil,
        appURL: URL(string: "https://fastsign.dev/app/\(id)"),
        pickNote: nil,
        feedID: id
    )
}

// MARK: Empty and single

do {
    let empty = LatestTimeline(builds: [], partial: true, now: date(2026, 12, 21), timeZone: utc)
    check(empty.isEmpty && empty.total == 0 && empty.items.isEmpty && empty.days.isEmpty, "empty timeline")
    check(empty.isPartial, "empty keeps partial flag")
    check(empty.itemCount(forBuilds: 0) == 0 && empty.itemCount(forBuilds: 10) == 0, "empty item count")
    check(LatestTimeline.initialVisibleCount(total: 0) == 0, "empty initial count")
    check(LatestTimeline.nextVisibleCount(after: 0, total: 0) == 0, "empty next count")
    check(empty.prefetchIconURLs(after: 0).isEmpty, "empty prefetch")

    let one = LatestTimeline(builds: [build("a", day: "2026-12-21")], now: date(2026, 12, 21), timeZone: utc)
    check(one.total == 1 && one.items.count == 2 && one.days.count == 1, "single build has one day header")
    check(one.days.first?.title == "Today", "single build Today")
    check(one.itemCount(forBuilds: 1) == 2, "single build item end")
    check(LatestTimeline.initialVisibleCount(total: 1) == 1, "single build initial count")
    check(!LatestTimeline(builds: [build("a", day: "2026-12-21")], partial: false).isPartial, "complete flag")
}

// MARK: Ordering, day labels, unknown dates

do {
    let now = date(2026, 12, 21) // Monday
    let builds = [
        build("u1", day: ""),
        build("old2", day: "2025-12-14"),
        build("today1", day: "2026-12-21"),
        build("week1", day: "2026-12-14"),
        build("y1", day: "2026-12-20"),
        build("today2", day: "2026-12-21"),
        build("two", day: "2026-12-19"),
        build("u2", day: "not-a-date"),
        build("today3", day: "2026-12-21"),
        build("three", day: "2026-12-18"),
        build("future", day: "2026-12-25"),
    ]
    let timeline = LatestTimeline(builds: builds, now: now, timeZone: utc)
    check(timeline.total == builds.count, "all distinct ids kept")
    check(timeline.entries.map(\.id) == [
        "future", "today1", "today2", "today3", "y1", "two", "three", "week1", "old2", "u1", "u2",
    ], "newest day first, stable input order within day, unknown last")
    check(timeline.days.map(\.title) == [
        "25 Dec", "Today", "Yesterday", "Saturday", "Friday", "14 Dec", "14 Dec 2025", "Earlier",
    ], "day titles: date, To-day, weekday, date, year, unknown")
    check(timeline.days.map(\.id) == [
        "2026-12-25", "2026-12-21", "2026-12-20", "2026-12-19", "2026-12-18", "2026-12-14", "2025-12-14", "unknown",
    ], "day ids")
    check(timeline.items.count == timeline.total + timeline.days.count, "item count includes headers")
    check(Set(timeline.items.map(\.id)).count == timeline.items.count, "all item ids unique")
    check(timeline.items.first?.id == .day("2026-12-25"), "first item is newest day header")
    var seenBuilds: [Int] = []
    for (position, item) in timeline.items.enumerated() {
        check(item.position == position, "item position matches index")
        if case .build(let index, _) = item.kind { seenBuilds.append(index) }
    }
    check(seenBuilds == Array(0..<timeline.total), "build indices contiguous in order")

    // Timezone boundary: the same instant is still the previous day in Los Angeles.
    let late = date(2026, 12, 21, hour: 1)
    let pacific = TimeZone(identifier: "America/Los_Angeles")!
    let timed = LatestTimeline(builds: [
        build("local", day: "2026-12-20"),
        build("utc", day: "2026-12-21"),
    ], now: late, timeZone: pacific)
    check(timed.days.map(\.title) == ["21 Dec", "Today"], "Today follows the device timezone")
}

// MARK: Day validation and dedupe

do {
    check(LatestTimeline.dayKey("2024-02-29") == "2024-02-29", "leap day valid")
    check(LatestTimeline.dayKey("2025-02-29").isEmpty, "non-leap day rejected")
    check(LatestTimeline.dayKey("2026-13-01").isEmpty, "month 13 rejected")
    check(LatestTimeline.dayKey("2026-00-10").isEmpty, "month 0 rejected")
    check(LatestTimeline.dayKey("2026-04-31").isEmpty, "April 31 rejected")
    check(LatestTimeline.dayKey("2026-12-15T12:00:00Z") == "2026-12-15", "timestamp prefix accepted")
    check(LatestTimeline.dayKey("2026-1-5").isEmpty, "unpadded date rejected")
    check(LatestTimeline.dayKey("").isEmpty, "empty date rejected")

    let a = build("dup", day: "2026-12-21", index: 1)
    let b = build("dup", day: "2026-12-20", index: 2)
    let c = build("other", day: "2026-12-21", index: 3)
    let timeline = LatestTimeline(builds: [a, b, c], now: date(2026, 12, 21), timeZone: utc)
    check(timeline.total == 2, "duplicate id dropped")
    check(timeline.entries.map(\.id) == ["dup", "other"], "first duplicate wins and order stays stable")
    check(timeline.entries.first?.version == "1.1", "kept duplicate is the first one")
}

// MARK: Paging boundaries

do {
    let builds = (0..<100).map { build(String(format: "b%03d", $0), day: "2026-12-21", index: $0) }
    let timeline = LatestTimeline(builds: builds, partial: false, now: date(2026, 12, 21), timeZone: utc)
    check(LatestTimeline.initialVisibleCount(total: 100) == 40, "initial visible is 40")
    check(LatestTimeline.initialVisibleCount(total: 17) == 17, "initial visible capped at total")
    check(LatestTimeline.nextVisibleCount(after: 40, total: 100) == 80, "next batch adds 40")
    check(LatestTimeline.nextVisibleCount(after: 80, total: 100) == 100, "last batch capped at total")
    check(LatestTimeline.nextVisibleCount(after: 100, total: 100) == 100, "end stays at total")
    check(LatestTimeline.nextVisibleCount(after: -5, total: 100) == 40, "negative current sanitised")
    check(LatestTimeline.nextVisibleCount(after: 50, total: 100, by: 0) == 51, "zero step clamped to 1")
    check(timeline.itemCount(forBuilds: 1) == 2, "one build includes its header")
    check(timeline.itemCount(forBuilds: 40) == 41, "40 builds include their header")
    check(timeline.itemCount(forBuilds: 100) == 101, "all builds include header")
    check(timeline.itemCount(forBuilds: 200) == 101, "over total capped")
    check(timeline.itemCount(forBuilds: 0) == 0, "zero builds no header")
    check(timeline.items.count == 101 && timeline.total == 100, "100 rows one day")
    check(timeline.items.last.map { if case .build(99, true) = $0.kind { return true }; return false } == true,
          "last row is last in its day")

    // Multiple day sections and item totals as visible count grows.
    let mixed = (0..<95).map { build(String(format: "m%03d", $0), day: String(format: "2026-12-%02d", 21 - ($0 / 5)), index: $0) }
    let grouped = LatestTimeline(builds: mixed, now: date(2026, 12, 21), timeZone: utc)
    check(grouped.total == 95 && grouped.days.count == 19, "95 rows over 19 days")
    check(grouped.items.count == 114, "items are rows plus headers")
    var previous = 0
    for n in stride(from: 0, through: 95, by: 5) {
        let end = grouped.itemCount(forBuilds: n)
        check(end >= previous, "item limit monotonic at \(n)")
        previous = end
        if n > 0 {
            let item = grouped.items[end - 1]
            if case .build(let index, _) = item.kind {
                check(index == n - 1, "item limit ends on build \(n - 1)")
            } else {
                check(false, "item limit ended on a header at \(n)")
            }
        }
    }
}

// MARK: Prefetch boundaries and bounds

do {
    let builds = (0..<100).map { index in
        build(String(format: "p%03d", index), day: "2026-12-21",
              icon: String(format: "https://fastsign.dev/icon/%03d.png", index), index: index)
    }
    let timeline = LatestTimeline(builds: builds, partial: false, now: date(2026, 12, 21), timeZone: utc)
    check(!timeline.shouldPrefetch(buildIndex: 27, visibleBuilds: 40), "row before lookahead does not prefetch")
    check(timeline.shouldPrefetch(buildIndex: 28, visibleBuilds: 40), "lookahead start triggers prefetch")
    check(timeline.shouldPrefetch(buildIndex: 39, visibleBuilds: 40), "last visible row triggers prefetch")
    check(!timeline.shouldPrefetch(buildIndex: 40, visibleBuilds: 100), "end never prefetches")
    check(!timeline.shouldPrefetch(buildIndex: -1, visibleBuilds: 40), "negative row ignored")
    check(!timeline.shouldPrefetch(buildIndex: 100, visibleBuilds: 40), "out of range row ignored")
    check(timeline.shouldPrefetch(buildIndex: 40, visibleBuilds: 40, lookahead: 0), "zero lookahead triggers at next row")
    check(!timeline.shouldPrefetch(buildIndex: 39, visibleBuilds: 40, lookahead: 0), "zero lookahead not inside visible batch")

    let urls = timeline.prefetchIconURLs(after: 0)
    check(urls.count == LatestTimeline.maxPrefetchURLs, "prefetch URL count capped at max")
    check(urls == (1...12).map { URL(string: String(format: "https://fastsign.dev/icon/%03d.png", $0))! },
          "prefetch starts just after anchor")
    check(timeline.prefetchIconURLs(after: 0, limit: 5).count == 5, "prefetch limit honoured")
    check(timeline.prefetchIconURLs(after: 0, limit: 0).isEmpty, "zero prefetch limit")
    check(timeline.prefetchIconURLs(after: 0, limit: 999).count == 12, "prefetch limit capped")
    check(timeline.prefetchIconURLs(after: 99).isEmpty, "prefetch at last row is empty")
    check(timeline.prefetchIconURLs(after: 95).count == 4, "prefetch near end returns remainder")

    // Duplicate icons produce unique URLs.
    let duplicateIcons = (0..<20).map { index in
        build("d\(index)", day: "2026-12-21", icon: "https://fastsign.dev/icon/same.png", index: index)
    }
    let deduped = LatestTimeline(builds: duplicateIcons, now: date(2026, 12, 21), timeZone: utc)
    check(deduped.prefetchIconURLs(after: 0).count == 1, "duplicate icon URLs emitted once")

    // A long icon-less stretch is scanned only up to the bound.
    let sparse = (0..<120).map { index in
        let icon: String? = index >= 40 ? "https://fastsign.dev/icon/\(index).png" : nil
        return build(String(format: "s%03d", index), day: "2026-12-21", icon: icon, index: index)
    }
    let sparseTimeline = LatestTimeline(builds: sparse, now: date(2026, 12, 21), timeZone: utc)
    check(sparseTimeline.prefetchIconURLs(after: 0).isEmpty, "scan bound stops before distant icons")
    let near = sparseTimeline.prefetchIconURLs(after: 30)
    check(near.count == 12, "scan finds icons inside bound up to cap")
    check(near.first?.absoluteString.hasSuffix("/40.png") == true, "scan starts at row 31 and finds row 40")
    check(near.last?.absoluteString.hasSuffix("/51.png") == true, "scan cap stops at 12 URLs")
    let early = sparseTimeline.prefetchIconURLs(after: 5, limit: 3)
    check(early.isEmpty, "scan bound finds nothing beyond row 37")

    let chunks = LatestTimeline.prefetchChunks(urls)
    check(chunks.count == 4, "12 URLs split into 4 chunks of 3")
    check(chunks.allSatisfy { $0.count <= LatestTimeline.maxPrefetchConcurrency }, "chunks bounded by concurrency")
    check(chunks.flatMap { $0 } == urls, "chunks preserve all URLs")
    check(LatestTimeline.prefetchChunks(urls, concurrency: 99).allSatisfy { $0.count <= 3 }, "concurrency capped")
    check(LatestTimeline.prefetchChunks(urls, concurrency: 0).allSatisfy { $0.count == 1 }, "concurrency minimum one")
    let lots = (0..<100).map { URL(string: "https://fastsign.dev/x/\($0).png")! }
    check(LatestTimeline.prefetchChunks(lots).flatMap { $0 }.count == 12, "chunks cap URL count")
    check(LatestTimeline.prefetchChunks([]).isEmpty, "no chunks for no URLs")
}

// MARK: 16k synthetic catalogue: order, dedupe, paging and performance

do {
    let rows = 16_000
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = utc
    formatter.dateFormat = "yyyy-MM-dd"
    let base = utcCalendar.startOfDay(for: date(2026, 12, 21))
    var synthetic: [CatalogueBuild] = []
    synthetic.reserveCapacity(rows)
    for index in 0..<rows {
        let dayOffset = index / 100
        let day = formatter.string(from: utcCalendar.date(byAdding: .day, value: -dayOffset, to: base)!)
        let id = index % 97 == 0 && index > 0 ? String(format: "k%05d", index - 1) : String(format: "k%05d", index)
        let icon: String? = index % 7 == 0 ? nil : "https://fastsign.dev/icon/\(index % 300).png"
        synthetic.append(build(id, day: day, icon: icon, index: index))
    }
    let now = date(2026, 12, 21)
    let started = ContinuousClock.now
    let timeline = LatestTimeline(builds: synthetic, partial: false, now: now, timeZone: utc)
    let elapsed = ContinuousClock.now - started
    let expectedDuplicates = (1..<rows).filter { $0 % 97 == 0 }.count
    check(timeline.total == rows - expectedDuplicates, "16k duplicate ids removed (\(timeline.total))")
    check(Set(timeline.entries.map(\.id)).count == timeline.total, "16k ids unique")
    check(timeline.items.count == timeline.total + timeline.days.count, "16k item count matches")
    check(Set(timeline.items.map(\.id)).count == timeline.items.count, "16k item ids unique")
    check(timeline.days.count == 160, "16k covers 160 days (\(timeline.days.count))")
    check(timeline.days.allSatisfy { !$0.title.isEmpty }, "16k every day has a title")
    let keys = timeline.entries.map { LatestTimeline.dayKey($0.date) }
    check(zip(keys, keys.dropFirst()).allSatisfy { $0 >= $1 }, "16k entries ordered by day descending")
    // Within a day the feed order survives as the original index order.
    var inputIndex: [String: Int] = [:]
    for (index, item) in synthetic.enumerated() where inputIndex[item.id] == nil { inputIndex[item.id] = index }
    var lastInput = -1
    var stable = true
    for group in timeline.days {
        lastInput = -1
        let start = timeline.items.firstIndex { if case .day(let d) = $0.kind { return d.id == group.id }; return false }!
        var cursor = start + 1
        while cursor < timeline.items.count, case .build(let entryIndex, _) = timeline.items[cursor].kind {
            let original = inputIndex[timeline.entries[entryIndex].id] ?? -1
            if original < lastInput { stable = false }
            lastInput = original
            cursor += 1
            if cursor - start > 200 { break }
        }
        if group.id == timeline.days.last?.id { break }
    }
    check(stable, "16k within-day order is stable")
    let end40 = timeline.itemCount(forBuilds: 40)
    if case .build(let index, _) = timeline.items[end40 - 1].kind {
        check(index == 39, "16k initial item limit ends on build 39")
    } else {
        check(false, "16k initial item limit ended on a header")
    }
    let elapsedMs = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
    print(String(format: "16k build: %.1f ms, total %d, days %d", elapsedMs, timeline.total, timeline.days.count))
    check(elapsedMs < 2000, "16k snapshot under 2 s (was \(elapsedMs) ms)")
    check(timeline.prefetchIconURLs(after: 0).count <= LatestTimeline.maxPrefetchURLs, "16k prefetch bounded")
    check(timeline.shouldPrefetch(buildIndex: 39, visibleBuilds: 40, lookahead: 12), "16k prefetch boundary row 39")
    check(!timeline.shouldPrefetch(buildIndex: 27, visibleBuilds: 40, lookahead: 12), "16k boundary row 27")
    var visible = LatestTimeline.initialVisibleCount(total: timeline.total)
    var steps = 0
    while visible < timeline.total {
        let next = LatestTimeline.nextVisibleCount(after: visible, total: timeline.total)
        check(next > visible, "16k paging advances")
        visible = next
        steps += 1
        if steps > 1000 { break }
    }
    check(visible == timeline.total && steps < 500, "16k paging reaches the end")
}

// MARK: Snapshot stability (value semantics)

do {
    let first = [build("a", day: "2026-12-21"), build("b", day: "2026-12-20")]
    let snapshot = LatestTimeline(builds: first, partial: true, now: date(2026, 12, 21), timeZone: utc)
    var input = first
    input.insert(build("new", day: "2026-12-22"), at: 0)
    let refreshed = LatestTimeline(builds: input, partial: false, now: date(2026, 12, 21), timeZone: utc)
    check(snapshot.total == 2 && snapshot.entries.map(\.id) == ["a", "b"], "snapshot unchanged by refresh input")
    check(snapshot.isPartial && !refreshed.isPartial, "partial and complete snapshots differ")
    check(refreshed.entries.first?.id == "new", "new snapshot has arrival at top")
}

print("latestcheck: \(checks) checks, \(failures) failed")
if failures > 0 { exit(1) }
