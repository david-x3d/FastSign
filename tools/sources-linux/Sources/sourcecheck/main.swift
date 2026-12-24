// sourcecheck FIXTURE_DIR [SAMPLE_DIR [FEATHER_DIR]]
//   Every check against tools/sources-linux/fixtures. With SAMPLE_DIR, also parses each .json in it (real public
//   sources fetched by `run real`) and prints only counts, never content. With FEATHER_DIR (featherref's output),
//   compares each with what Feather lists: every app Feather offers a download for must be a FastSign build.

import Foundation

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    checks += 1
    if !ok { failures += 1; print("FAIL: \(what())") }
}

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: sourcecheck FIXTURE_DIR [SAMPLE_DIR]"); exit(2) }
let dir = URL(fileURLWithPath: args[1])
func fixture(_ name: String) -> Data {
    guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else {
        print("missing fixture \(name)")
        exit(2)
    }
    return data
}
let srcURL = URL(string: "https://nightfall.example/repo.json")!

func parse(_ data: Data, _ url: URL = srcURL, id: String = "src") -> Result<ParsedSource, SourceProblem> {
    do { return .success(try SourceParse.parse(data, sourceURL: url, sourceID: id)) } catch { return .failure(error) }
}
/// As they are once FastSign has looked inside the files: nothing injected.
func seen(_ builds: [CatalogueBuild]) -> [CatalogueBuild] {
    builds.map { var build = $0; build.peeked = PeekedFiles(names: []); return build }
}
func problem(_ result: Result<ParsedSource, SourceProblem>) -> SourceProblem? {
    if case .failure(let found) = result { return found }
    return nil
}

// MARK: Valid source, versions out of order, build numbers, loose types

if case .success(let s) = parse(fixture("valid.json")) {
    check(s.name == "Nightfall Repo", "valid: name \(s.name)")
    check(s.identifier == "dev.nightfall.repo", "valid: identifier")
    check(s.iconURL?.absoluteString == "https://nightfall.example/icon.png", "valid: icon")
    check(s.appCount == 2 && s.skipped.isEmpty, "valid: 2 apps, none skipped (got \(s.appCount), \(s.skipped.count))")
    let reader = s.builds.first { $0.bundleID == "dev.nightfall.reader" }
    check(reader?.version == "1.10.0" && reader?.facts?.build == "41", "valid: newest version and build win: \(reader?.version ?? "-") (\(reader?.facts?.build ?? "-"))")
    check(reader?.downloadURL.absoluteString == "https://nightfall.example/reader-1.10.0.ipa", "valid: download of the newest")
    check(reader?.size == 52_428_800, "valid: size as text read: \(reader?.size ?? -1)")
    check(reader?.minOS == "17.0", "valid: min iOS of the newest")
    check(reader?.date == "2026-12-01", "valid: date trimmed: \(reader?.date ?? "-")")
    check(reader?.developer == "Nightfall", "valid: developer")
    check(reader?.sourceName == "Nightfall Repo", "valid: the source's name is shown, not the developer's")
    check(reader?.sourceID == "src" && reader?.sourceURL == srcURL, "valid: marked as the source's")
    check(reader?.iconURL?.absoluteString == "https://nightfall.example/reader.png", "valid: app icon")
    check(reader?.feedID == nil && reader?.facts?.sha256 == nil && reader?.inspection == nil, "valid: no feed hash or inspection")
    let notes = s.builds.filter { $0.bundleID == "dev.nightfall.notes" }
    check(notes.map(\.version) == ["3.0", "3.1"], "valid: an app listed twice is two builds, as in Feather: \(notes.map(\.version))")
    let noteRows = s.rows.filter { $0.bundleID == "dev.nightfall.notes" }
    check(noteRows.map(\.version) == ["3.1"], "valid: one row for both, the newest: \(noteRows.map(\.version))")
    check(noteRows.first?.size == nil, "valid: no size when the newest has none")
} else { check(false, "valid: \(String(describing: problem(parse(fixture("valid.json")))))") }

// MARK: Legacy single-version

if case .success(let s) = parse(fixture("legacy.json")) {
    check(s.appCount == 2, "legacy: 2 apps (\(s.appCount))")
    let b = s.builds.first { $0.bundleID == "com.example.legacy" }
    check(b?.version == "1.4.2" && b?.date == "2021-03-04" && b?.size == 31_457_280, "legacy: top-level fields")
    check(b?.downloadURL.absoluteString == "https://example.com/legacy-1.4.2.ipa", "legacy: download")
    check(b?.iconURL == nil, "legacy: http icon dropped")
    check(s.builds.first { $0.bundleID == "com.example.emptyversions" }?.version == "2.0", "legacy: empty versions falls back to top level")
    check(s.name == "Old School" && s.iconURL == nil, "legacy: no icon")
} else { check(false, "legacy failed") }

// MARK: The standard (Feather) shape: one bundle ID many times, top-level fields, Feather-fatal quirks

if case .success(let s) = parse(fixture("standard.json")) {
    let lumen = s.builds.filter { $0.bundleID == "com.example.lumen" }
    check(lumen.map(\.version) == ["12.0", "12.1", "11.9", "11.2"], "standard: every listing of one app is a build, in order: \(lumen.map(\.version))")
    let compat = lumen.first { $0.version == "11.2" }
    check(compat?.minOS == "15.0" && compat?.date == "2025-12-16", "standard: min iOS from the name, date from Unix seconds")
    check(!s.rows.contains { $0.version == "11.2" }, "standard: an older build for older iOS is on the plain line (catalogue rule), not a row")
    check(s.repeatedLinks == 1, "standard: the same download listed twice is kept once (\(s.repeatedLinks))")
    check(lumen.first { $0.version == "12.1" }?.size == 105_906_176, "standard: size as text")
    let streamer = s.builds.filter { $0.groupKey == "com.example.streamer" }
    check(streamer.count == 4, "standard: plain and tweaked builds of one bundle ID, any case, all kept (\(streamer.count))")
    let quirks = s.builds.first { $0.bundleID == "com.example.quirks" }
    check(quirks != nil && quirks?.iconURL == nil && quirks?.date == "", "standard: no icon and an unreadable date still list the app (Feather drops the source)")
    check(s.skipped.map(\.reason) == [.noDownload, .marketplace], "standard: an empty link and AltStore PAL are skipped: \(s.skipped.map(\.reason))")
    check(s.builds.count == 9, "standard: 9 builds (\(s.builds.count))")

    // Rows: one per app and build line, the newest on each.
    let rowNames = s.rows.map { "\($0.rawName) \($0.version)" }
    check(s.appCount == 5, "standard: 5 rows: Lumen, Streamer, Velvet, Lumos, Quirks (\(rowNames))")
    check(s.rows.filter { $0.bundleID == "com.example.lumen" }.map(\.version) == ["12.1"], "standard: Lumen's row is its newest version")
    check(s.rows.contains { $0.rawName == "Streamer (Velvet 2.1.0)" } && !s.rows.contains { $0.rawName == "Streamer (Velvet 2.0.0)" },
          "standard: the tweak's row is its newest build (\(rowNames))")
    check(s.rows.contains { $0.rawName == "Streamer" } && s.rows.contains { $0.rawName == "Streamer (Lumos 5.2)" },
          "standard: the plain app and each tweak are rows of their own")

    // The catalogue rule: newest on the same line, tweaks are separate lines, updates never switch line.
    let g = Grouping.groups(seen(s.builds))["com.example.streamer"]
    check(g?.lineNames.count == 3, "standard: three build lines (\(g?.lineNames.map(\.name) ?? []))")
    check(g?.update(from: "21.30.0", variant: "Velvet 2.0.0")?.rawName == "Streamer (Velvet 2.1.0)",
          "standard: Velvet 2.0.0 updates to Velvet 2.1.0, not the higher plain build")
    check(g?.update(from: "21.40.1", variant: "Velvet 2.1.0") == nil, "standard: the newest Velvet has no update, though the plain app is higher")
    check(g?.update(from: "21.40.0", variant: nil)?.rawName == "Streamer", "standard: the plain app updates on its own line")
    let lumos = s.builds.first { $0.rawName == "Streamer (Lumos 5.2)" }!
    check(g.map { Grouping.current(lumos, in: ["com.example.streamer": $0]).rawName } == "Streamer (Lumos 5.2)", "standard: Get on Lumos stays on Lumos")
} else { check(false, "standard failed: \(String(describing: problem(parse(fixture("standard.json")))))") }

// MARK: Min iOS in a name

for (name, want) in [("YouTube Plus (iOS15+)", "15.0"), ("RyukGram (No Plugins, iOS 16)", "16.0"), ("ASJTube (2.1 - iOS 16+ Support)", "16.0"),
                     ("App (iOS 16.4+)", "16.4"), ("iOS ONLY!! TwitchUnblock (v1.2)", nil), ("tvOS 16+ build", nil), ("Plain App", nil),
                     ("Radios 12+", nil), ("Retro iOS 6+", nil)] as [(String, String?)] {
    check(SourceParse.minOS(inName: name) == want, "min iOS in \(name) -> \(SourceParse.minOS(inName: name) ?? "nil"), want \(want ?? "nil")")
}

// MARK: Names with a version glued on (CyPwn and friends)

for (raw, want) in [("Stremio-2.0.7", "Stremio"), ("Stremio_1.0.1-17", "Stremio"), ("Fall_Guys_1.2.3", "Fall Guys"), ("App-v2.0", "App"),
                    ("Astral Slim 0.15.1", "Astral Slim"), ("YouTube (YTKACE 1.2.2)", "YouTube"), ("2048", "2048"), ("1.2.3", "1.2.3"),
                    ("Gopeed-v1.2-ios", "Gopeed-v1.2-ios")] {
    check(NameCleaner.base(raw) == want, "base \(raw) -> \(NameCleaner.base(raw)), want \(want)")
}
for raw in ["Stremio-2.0.7", "Stremio_1.0.1-17", "Stremio 1.3.6"] {
    let b = CatalogueBuild(rawName: raw, bundleID: "com.stremio.one", developer: "", version: "1.0.1", date: "", iconURL: nil,
                           downloadURL: URL(string: "https://x.example/\(raw.count).ipa")!, sourceName: "CyPwn", sourceURL: nil, appURL: nil, pickNote: nil)
    let v = NameCleaner.variant(b, groupName: "Stremio")
    check(v == nil, "variant of \(raw) in Stremio is the plain app (\(v ?? "nil"))")
}
do {
    // The feed lists other repos' files under its own ids: a source's copy of the same file is the same build.
    let link = URL(string: "https://ipa.example/Stremio-1.3.6.ipa")!
    var feed = CatalogueBuild(rawName: "Stremio-1.3.6", bundleID: "com.stremio.ios", developer: "", version: "1.3.6", date: "2026-12-01",
                              iconURL: nil, downloadURL: link, sourceName: "FastSign", sourceURL: nil, appURL: nil, pickNote: nil)
    feed.feedID = "f123"
    var mine = feed
    mine.feedID = nil
    mine.sourceID = "S"
    mine.sourceName = "CyPwn"
    let g = Grouping.groups([feed, mine])["com.stremio.ios"]
    check(g?.builds.count == 1 && g?.builds.first?.feedID == "f123", "grouping: one file once, the catalogue's copy kept")
    check(g?.name == "Stremio", "grouping: clean group name from a glued version (\(g?.name ?? "-"))")
}

// MARK: Dates

for (raw, want) in [("2026-12-01T10:00:00-07:00", "2026-12-01"), ("2026-1-5", "2026-01-05"), ("2026-02-3T09:00:00Z", "2026-02-03"),
                    ("1765843200", "2025-12-16"), ("1765843200.0", "2025-12-16"), ("unknown", ""), ("", ""), ("2026", ""),
                    ("2026-13-01", "")] {
    check(SourceParse.day(raw) == want, "date \(raw) -> \(SourceParse.day(raw)), want \(want)")
}

// MARK: One broken app never fails the source

if case .success(let s) = parse(fixture("broken-app.json")) {
    check(s.appCount == 2, "broken: 2 usable apps (\(s.builds.map(\.bundleID)))")
    let reasons = s.skipped.map(\.reason)
    check(s.skipped.count == 6, "broken: 6 flagged (\(s.skipped.map { "\($0.name): \($0.reason)" }))")
    check(reasons.filter { $0 == .unreadable }.count == 2, "broken: string and null are unreadable")
    check(reasons.filter { $0 == .noBundleID }.count == 2, "broken: missing and spaced bundle IDs")
    check(reasons.contains(.noDownload) && reasons.contains(.notHTTPS), "broken: no download, http only")
    check(s.skipped.contains { $0.name == "No Download" }, "broken: flagged by name")
    let numeric = s.builds.first { $0.bundleID == "com.example.numbername" }
    check(numeric?.rawName == "12345" && numeric?.version == "2" && numeric?.size == nil, "broken: numbers read as text, bad size ignored")
    check(s.builds.first { $0.bundleID == "com.example.good" }?.version == "1.0.1", "broken: junk versions skipped")
} else { check(false, "broken source failed: \(String(describing: problem(parse(fixture("broken-app.json")))))") }

// MARK: Not a source

check(problem(parse(fixture("garbage.html"))) == .notASource, "garbage: HTML is not a source")
check(problem(parse(fixture("truncated.json"))) == .notASource, "truncated JSON is not a source")
check(problem(parse(fixture("array.json"))) == .notASource, "array at the top is not a source")
check(problem(parse(fixture("noapps.json"))) == .notASource, "no apps key is not a source")
check(problem(parse(fixture("appsobject.json"))) == .notASource, "apps not a list is not a source")
check(problem(parse(Data())) == .notASource, "empty file is not a source")
if case .success(let s) = parse(fixture("empty.json")) {
    check(s.appCount == 0 && s.name == "Empty", "empty apps list parses (refresh keeps it; adding refuses it)")
} else { check(false, "empty source failed") }

// MARK: Huge file

do {
    // 20 MB of a valid-looking source, then padded to one byte over the limit: refused on size before any decoding.
    var big = Data("{\"name\":\"Huge\",\"apps\":[".utf8)
    let app = Data("{\"name\":\"A\",\"bundleIdentifier\":\"a.b\",\"versions\":[{\"version\":\"1\",\"downloadURL\":\"https://x.example/a.ipa\"}]},".utf8)
    while big.count + app.count < 20 * 1024 * 1024 { big.append(app) }
    big.removeLast()
    big.append(Data("]}".utf8))
    let under = big
    check(under.count <= SourceRules.maxBytes, "huge: fixture under the limit")
    let t0 = Date()
    if case .success(let s) = parse(under) {
        check(s.appCount == 1 && s.builds.count == 1 && s.repeatedLinks > 0, "huge under limit: the same download listed again is one build (\(s.builds.count))")
        print("  parsed \(under.count / 1_048_576) MB in \(String(format: "%.2f", Date().timeIntervalSince(t0))) s")
    } else { check(false, "huge under the limit should parse") }
    var over = under
    over.append(Data(repeating: 0x20, count: SourceRules.maxBytes - under.count + 1))
    check(over.count == SourceRules.maxBytes + 1, "huge: fixture one byte over")
    check(problem(parse(over)) == .tooBig, "huge: one byte over the limit is refused")
}

// MARK: Duplicate bundle IDs across sources, and with the catalogue

do {
    guard case .success(let a) = parse(fixture("dupe-a.json"), URL(string: "https://a.example/repo.json")!, id: "A"),
          case .success(let b) = parse(fixture("dupe-b.json"), URL(string: "https://b.example/repo.json")!, id: "B") else {
        check(false, "dupe fixtures failed"); exit(1)
    }
    check(b.appCount == 2, "dupe-b: plain and tweaked are two apps of one bundle ID")
    // A FastSign catalogue build of the same app with the same download as A's: deduplicated, the catalogue's kept.
    var fastSign = a.builds[0]
    fastSign.sourceID = nil
    fastSign.sourceName = "FastSign uploader"
    let groups = Grouping.groups([fastSign] + seen(a.builds + b.builds))
    let g = groups["com.example.shared"]
    check(g != nil, "dupe: grouped by lower-cased bundle ID")
    check(g?.builds.count == 3, "dupe: one build per source and line, same download once (\(g?.builds.map(\.sourceName) ?? []))")
    check(g?.builds.contains { $0.sourceName == "FastSign uploader" && $0.version == "1.2.0" } == true, "dupe: the catalogue's copy wins a shared download")
    check(g?.builds.contains { $0.sourceID == "B" && $0.version == "1.3.0" } == true, "dupe: B's build kept with its source")
    check(g?.newest.version == "1.3.0" && g?.newest.sourceName == "Source B", "dupe: newest across sources is B's 1.3.0")
    check(g?.update(from: "1.2.0", variant: nil)?.version == "1.3.0", "dupe: an install of 1.2.0 from A sees B's 1.3.0 as its update")
    check(g?.update(from: "1.3.0", variant: nil) == nil, "dupe: up to date")
    check(g?.builds.contains { $0.rawName == "Shared App (Tweaked)" && $0.sourceID == "B" } == true, "dupe: a tweaked build of the same bundle ID stays a build")
    check(groups["com.example.onlya"]?.builds.first?.sourceName == "Source A", "dupe: an app only in a source is its own group")
    let current = Grouping.current(a.builds[0], in: groups)
    check(current.version == "1.3.0", "dupe: Get on A's row installs the newest on the line (\(current.version))")
    let index = SearchIndex.build(groups)
    check(index.search("shared", limit: 5).first?.id == "com.example.shared", "dupe: source apps are searchable")
    check(index.search("only in a", limit: 5).first?.id == "com.example.onlya", "dupe: source-only apps are searchable")
}

// MARK: Links

let linkCases: [(String, String?)] = [
    ("https://alt.getutm.app", "https://alt.getutm.app/"),
    ("  https://example.com/repo.json  \n", "https://example.com/repo.json"),
    ("example.com/repo.json", "https://example.com/repo.json"),
    ("HTTPS://Example.COM/Repo.json#frag", "https://example.com/Repo.json"),
    ("feather://source/https://example.com/repo.json", "https://example.com/repo.json"),
    ("ksign://source/https://example.com/repo.json", "https://example.com/repo.json"),
    ("altstore://source?url=https://example.com/repo.json", "https://example.com/repo.json"),
    ("altstore://source?url=https%3A%2F%2Fexample.com%2Frepo.json&from=web", "https://example.com/repo.json"),
    ("altstore-classic://source?url=https://example.com/a.json", "https://example.com/a.json"),
    ("altstore-pal://source?url=https://example.com/a.json", "https://example.com/a.json"),
    ("sidestore://source?url=https://example.com/repo.json?token=abc&v=2", "https://example.com/repo.json?token=abc&v=2"),
    ("fastsign://source?url=https://example.com/repo.json", "https://example.com/repo.json"),
    ("fastsign://source/https://example.com/repo.json", "https://example.com/repo.json"),
    ("Add my repo: https://example.com/repo.json.", "https://example.com/repo.json"),
    ("<https://example.com/repo.json>", "https://example.com/repo.json"),
]
for (input, want) in linkCases {
    switch SourceLink.parse(input) {
    case .success(let url): check(url.absoluteString == want, "link \(input) -> \(url.absoluteString), want \(want ?? "nil")")
    case .failure(let p): check(false, "link \(input) -> \(p), want \(want ?? "nil")")
    }
}
let badLinks: [(String, SourceProblem)] = [
    ("", .notALink),
    ("hello", .notALink),
    ("http://example.com/repo.json", .notHTTPS),
    ("feather://source/http://example.com/repo.json", .notHTTPS),
    ("ftp://example.com/repo.json", .notALink),
    ("https://fastsign.dev/repo.json", .builtIn),
    ("fastsign://import-certificate?p12=AAAA&mobileprovision=BBBB", .notASource),
    ("javascript:alert(1)", .notALink),
    ("file:///etc/passwd", .notALink),
]
for (input, want) in badLinks {
    switch SourceLink.parse(input) {
    case .success(let url): check(false, "bad link \(input) accepted as \(url.absoluteString)")
    case .failure(let p): check(p == want, "bad link \(input) -> \(p), want \(want)")
    }
}
check(SourceLink.key(URL(string: "https://example.com/repo/")!) == SourceLink.key(URL(string: "https://EXAMPLE.com/repo")!),
      "link key ignores case of host and a trailing slash")
check(SourceLink.key(URL(string: "https://example.com/a?x=1")!) != SourceLink.key(URL(string: "https://example.com/a?x=2")!),
      "link key keeps the query")

// MARK: Several links at once

func links(_ text: String) -> [String] {
    SourceLink.all(in: text).map { pasted in
        switch pasted.result {
        case .success(let url): url.absoluteString
        case .failure(let problem): "\(problem)"
        }
    }
}
let two = ["https://a.example/repo.json", "https://b.example/apps.json"]
for text in ["https://a.example/repo.json\nhttps://b.example/apps.json",
             "https://a.example/repo.json https://b.example/apps.json",
             "https://a.example/repo.json,https://b.example/apps.json",
             "[\"https://a.example/repo.json\",\"https://b.example/apps.json\"]",
             "[\n  \"https://a.example/repo.json\",\n  \"https://b.example/apps.json\"\n]",
             "My sources:\n1. https://a.example/repo.json (emulators)\n2. <https://b.example/apps.json>.",
             "a.example/repo.json\nb.example/apps.json",
             "altstore://source?url=https://a.example/repo.json\nfeather://source/https://b.example/apps.json",
             "https://a.example/repo.json\nhttps://A.example/repo.json/\nhttps://b.example/apps.json"] {
    check(links(text) == two, "several links in \(text): \(links(text))")
}
check(links("https://a.example/repo.json?tags=x,y") == ["https://a.example/repo.json?tags=x,y"], "a comma inside one link stays")
check(links("http://a.example/x\nhttps://b.example/apps.json") == ["notHTTPS", "https://b.example/apps.json"], "a bad link keeps its place")
check(links("hello there\nnothing here").isEmpty && links("").isEmpty, "words are not links")
check(links((1...80).map { "https://a.example/\($0).json" }.joined(separator: "\n")).count == SourceLink.mostAtOnce, "at most \(SourceLink.mostAtOnce)")

// MARK: Search inside your sources

func searchRow(_ name: String, _ others: [String] = []) -> SourceSearch.Row {
    let build = CatalogueBuild(rawName: name, bundleID: "x." + name, developer: "", version: "1", date: "", size: nil, minOS: nil,
                               downloadURL: URL(string: "https://e.example/\(name.count)-\(name.hashValue).ipa")!, sourceName: "", sourceURL: nil,
                               appURL: nil, pickNote: nil, feedID: nil, displayName: nil, facts: nil)
    return SourceSearch.Row(build: build, name: name, others: others)
}
let searchRows = [searchRow("YouTube Music", ["YTMusicUltimate"]), searchRow("Pokémon GO", ["Niantic"]), searchRow("YouTube", ["YTLite"]),
                  searchRow("My Tube", []), searchRow("Delta", ["com.rileytestut.Delta"])]
func searched(_ query: String) -> [String] { SourceSearch.find(query, in: searchRows).map(\.build.rawName) }
check(searched("youtube") == ["YouTube Music", "YouTube"], "a name's start: \(searched("youtube"))")
check(searched("tube") == ["My Tube", "YouTube Music", "YouTube"], "a word's start before the middle: \(searched("tube"))")
check(searched("music youtube") == ["YouTube Music"], "words in any order")
check(searched("pokemon") == ["Pokémon GO"], "accents don't matter")
check(searched("ytlite") == ["YouTube"] && searched("riley") == ["Delta"], "tweaks and bundle IDs count")
check(searched("  ").isEmpty && searched("zzz").isEmpty, "nothing for nothing")

// MARK: Copy

for p in [SourceProblem.notALink, .notHTTPS, .builtIn, .duplicate, .offline, .unreachable, .timedOut, .status(404), .status(500),
          .tooBig, .notASource, .noApps] {
    check(!p.message.contains("\u{2014}") && !p.message.contains("\u{2013}"), "no dashes in \(p)")
    check(p.message.hasSuffix("."), "copy ends with a full stop: \(p.message)")
}
check(SourceProblem.notASource.message == "This link isn't a source." && SourceProblem.unreachable.message == "Couldn't reach it.",
      "plain words for the two common problems")

// MARK: Real public sources against Feather (counts only)

/// Apps FastSign leaves out on purpose though Feather lists them (docs/SOURCES-FORMAT.md, "Not copied").
let deliberate: Set<SkippedApp.Reason> = [.noBundleID, .notHTTPS, .marketplace]

if args.count >= 3 {
    let samples = URL(fileURLWithPath: args[2])
    let featherDir = args.count >= 4 ? URL(fileURLWithPath: args[3]) : nil
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: samples.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
    check(!files.isEmpty, "real: samples fetched")
    func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
    print("  " + pad("source", 34) + pad("feather", 9) + pad("fastsign", 9) + pad("rows", 6) + pad("hidden", 7) + pad("old-iOS", 8)
          + pad("missing", 8) + "skipped (reason) / notes")
    var totals = (feather: 0, fastsign: 0, rows: 0, missing: 0)
    for f in files {
        guard let data = try? Data(contentsOf: samples.appendingPathComponent(f)) else { continue }
        let name = String(f.dropLast(5))
        let url = URL(string: "https://sample.invalid/\(f)")!
        let t0 = Date()
        let result = parse(data, url, id: f)
        let took = Date().timeIntervalSince(t0)

        // Feather's view: "ok N" then each app's download link, or "fail <where>".
        var featherCount: Int?
        var featherNote = ""
        var featherLinks: [String] = []
        if let dir = featherDir, let text = try? String(contentsOf: dir.appendingPathComponent(f + ".feather"), encoding: .utf8) {
            let lines = text.components(separatedBy: "\n")
            if lines[0].hasPrefix("ok ") {
                featherCount = Int(lines[0].dropFirst(3))
                featherLinks = Array(lines.dropFirst())
            } else {
                featherNote = "Feather fails (" + lines[0].dropFirst(5) + ")"
            }
        }

        switch result {
        case .success(let s):
            let have = Set(s.builds.map { $0.downloadURL.absoluteString })
            // An app Feather offers is covered when FastSign kept a build from the same listing (FastSign may pick
            // a newer version from its versions than Feather's first one).
            var missing: [SkippedApp.Reason?] = []
            if featherCount != nil, let apps = try? JSONDecoder().decode(EveryApp.self, from: data).apps.map(\.app) {
                for (i, link) in featherLinks.enumerated() where link != "-" {
                    guard i < apps.count, let app = apps[i] else { missing.append(.unreadable); continue }
                    let links = ([app.downloadURL] + (app.versions ?? []).map { $0?.downloadURL }).compactMap { SourceParse.httpsURL($0)?.absoluteString }
                    if links.contains(where: have.contains) { continue }
                    if case .failure(let why) = SourceParse.build(from: app, icon: nil, words: nil, sourceName: s.name, sourceURL: url, sourceID: f) {
                        missing.append(why)
                    } else {
                        missing.append(nil)
                    }
                }
            }
            let reasons = Dictionary(grouping: s.skipped, by: \.reason).map { "\($0.value.count) \($0.key.rawValue)" }.sorted().joined(separator: ", ")
            let unexplained = missing.filter { $0 == nil || !deliberate.contains($0!) }.count
            // Builds behind another on their line (older versions, iOS-version variants): the app page's Get and
            // updates use the line's newest. "old-iOS": hidden ones named for an older iOS than their row.
            let rowIDs = Set(s.rows.map(\.id))
            let hidden = s.builds.filter { !rowIDs.contains($0.id) }
            let oldIOS = hidden.filter { SourceParse.minOS(inName: $0.rawName) != nil }.count
            print("  " + pad(name, 34) + pad(featherCount.map(String.init) ?? "fail", 9) + pad("\(s.builds.count)", 9) + pad("\(s.appCount)", 6)
                  + pad("\(hidden.count)", 7) + pad("\(oldIOS)", 8) + pad("\(missing.count)", 8) + [reasons, s.repeatedLinks > 0 ? "\(s.repeatedLinks) repeated link" : "", featherNote,
                     took > 0.5 ? String(format: "parsed in %.1f s", took) : ""]
                    .filter { !$0.isEmpty }.joined(separator: "; "))
            totals.feather += featherCount ?? 0
            totals.fastsign += s.builds.count
            totals.rows += s.appCount
            totals.missing += missing.count
            check(unexplained == 0, "real \(f): \(unexplained) apps Feather lists are missing for no deliberate reason")
            check(s.builds.allSatisfy { $0.downloadURL.scheme == "https" && !$0.bundleID.isEmpty },
                  "real \(f): every build has https and a bundle ID")
            check(s.rows.count <= s.builds.count && Set(s.rows.map(\.id)).count == s.rows.count, "real \(f): rows are unique builds")
        case .failure(let p):
            print("  " + pad(name, 34) + pad(featherCount.map(String.init) ?? "fail", 9) + pad("-", 9) + pad("-", 6) + pad("-", 7) + pad("-", 8) + pad("-", 8)
                  + "FastSign: \(p)" + (featherNote.isEmpty ? "" : "; " + featherNote))
            check(featherCount == nil, "real \(f): Feather reads it, FastSign says \(p)")
        }
    }
    print("  " + pad("total", 34) + pad("\(totals.feather)", 9) + pad("\(totals.fastsign)", 9) + pad("\(totals.rows)", 6)
          + pad("\(totals.fastsign - totals.rows)", 7) + pad("", 8) + pad("\(totals.missing)", 8))
}

bundledChecks()
descriptionChecks()
matchChecks()
refreshChecks()
bigSourceChecks()

print("\(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)
