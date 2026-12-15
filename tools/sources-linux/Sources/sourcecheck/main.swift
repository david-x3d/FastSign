// sourcecheck FIXTURE_DIR [SAMPLE_DIR]
//   Every check against tools/sources-linux/fixtures. With SAMPLE_DIR, also parses each .json in it (real public
//   sources fetched by `run real`) and prints only counts, never content.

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
    guard let d = try? Data(contentsOf: dir.appendingPathComponent(name)) else { print("missing fixture \(name)"); exit(2) }
    return d
}
let srcURL = URL(string: "https://nightfall.example/repo.json")!

func parse(_ data: Data, _ url: URL = srcURL, id: String = "src") -> Result<ParsedSource, SourceProblem> {
    do { return .success(try SourceParse.parse(data, sourceURL: url, sourceID: id)) } catch { return .failure(error) }
}
func problem(_ r: Result<ParsedSource, SourceProblem>) -> SourceProblem? {
    if case .failure(let p) = r { return p }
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
    check(notes.count == 1 && notes.first?.version == "3.1", "valid: an app listed twice keeps the newest: \(notes.map(\.version))")
    check(s.builds.first { $0.bundleID == "dev.nightfall.notes" }?.size == nil, "valid: no size when the newest has none")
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
    // 20 MB + 1 of a valid-looking source: refused on size before any decoding.
    var big = Data("{\"name\":\"Huge\",\"apps\":[".utf8)
    let app = Data("{\"name\":\"A\",\"bundleIdentifier\":\"a.b\",\"versions\":[{\"version\":\"1\",\"downloadURL\":\"https://x.example/a.ipa\"}]},".utf8)
    while big.count + app.count < SourceRules.maxBytes { big.append(app) }
    big.removeLast()
    big.append(Data("]}".utf8))
    let under = big
    check(under.count <= SourceRules.maxBytes, "huge: fixture under the limit")
    let t0 = Date()
    if case .success(let s) = parse(under) {
        check(s.appCount == 1, "huge under limit: duplicates collapse to 1 app (\(s.appCount))")
        print("  parsed \(under.count / 1_048_576) MB in \(String(format: "%.2f", Date().timeIntervalSince(t0))) s")
    } else { check(false, "huge under the limit should parse") }
    var over = under
    over.append(contentsOf: [UInt8](repeating: 0x20, count: SourceRules.maxBytes - under.count + 1))
    check(over.count == SourceRules.maxBytes + 1, "huge: fixture one byte over")
    check(problem(parse(over)) == .tooBig, "huge: one byte over 20 MB is refused")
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
    let groups = Grouping.groups([fastSign] + a.builds + b.builds)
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

// MARK: Copy

for p in [SourceProblem.notALink, .notHTTPS, .builtIn, .duplicate, .offline, .unreachable, .timedOut, .status(404), .status(500),
          .tooBig, .notASource, .noApps] {
    check(!p.message.contains("\u{2014}") && !p.message.contains("\u{2013}"), "no dashes in \(p)")
    check(p.message.hasSuffix("."), "copy ends with a full stop: \(p.message)")
}
check(SourceProblem.notASource.message == "This link isn't a source." && SourceProblem.unreachable.message == "Couldn't reach it.",
      "plain words for the two common problems")

// MARK: Real public sources (counts only)

if args.count >= 3 {
    let samples = URL(fileURLWithPath: args[2])
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: samples.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
    check(!files.isEmpty, "real: samples fetched")
    for f in files {
        guard let data = try? Data(contentsOf: samples.appendingPathComponent(f)) else { continue }
        let url = URL(string: "https://sample.invalid/\(f)")!
        switch parse(data, url, id: f) {
        case .success(let s):
            print("  real \(f): \(data.count) bytes, \(s.appCount) apps, \(s.skipped.count) skipped \(Set(s.skipped.map(\.reason.rawValue)).sorted())")
            check(s.appCount > 0, "real \(f): at least one app")
            check(s.builds.allSatisfy { $0.downloadURL.scheme == "https" && !$0.bundleID.isEmpty && !$0.version.isEmpty },
                  "real \(f): every build has https, a bundle ID and a version")
        case .failure(let p):
            print("  real \(f): \(data.count) bytes, \(p)")
            check(false, "real \(f): \(p)")
        }
    }
}

print("\(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)
