import Foundation

// Which build is an update for which installed copy (TweakLine, AppGroup), and looking inside a source's file without
// downloading it (SourcePeek). Rows are shaped like real ones: RyukGram, Taurus and Vitrine, YouTube's many tweaks.

private struct Row {
    var id: String, title: String, version: String
    var inside: [String]? = nil, ids: [String: String]? = nil
    var date = "2026-12-20", from: String? = nil, source: String? = nil
}

private func group(_ bundle: String, _ name: String, _ rows: [Row]) -> AppGroup {
    let builds = rows.map { row -> CatalogueBuild in
        var json: [String: Any] = ["id": row.id, "displayName": name, "bundleID": bundle, "version": row.version, "date": row.date,
                                   "dev": "someone", "tweak": row.title, "ipa": "https://repo.example/\(row.id).ipa"]
        json["repo"] = row.from
        var build = FeedParse.build(from: try! JSONDecoder().decode(FeedRow.self, from: JSONSerialization.data(withJSONObject: json)), hostedBase: nil)!
        if let from = row.from { build.sourceURL = URL(string: from)! }
        if let source = row.source {
            build.sourceID = source; build.feedID = nil; build.facts = nil
            build.peeked = row.inside.map { PeekedFiles(names: $0) }
        } else {
            var facts = BuildFacts()
            facts.inspected = row.inside != nil
            facts.injected = row.inside
            facts.tweakIds = row.ids
            build.facts = facts
        }
        return build
    }
    return Grouping.groups(builds)[bundle.lowercased()]!
}

private func line(_ files: [String], ids: [String: String]? = nil, title: String? = nil) -> String {
    TweakLine.of(injected: files, tweakIds: ids, title: title)
}

func matchChecks() {
    let saved = AppGroup.quietSince
    AppGroup.quietSince = "2026-11-01"
    defer { AppGroup.quietSince = saved }

    // MARK: What a file is

    check(line([]) == "", "line: nothing inside is the plain app")
    check(line(["YTLite.dylib", "YTVideoOverlay.dylib", "YouPiP.dylib"]) == "ytlite", "line: helpers don't count beside a main tweak")
    check(line(["YTVideoOverlay.dylib"]) == "ytvideooverlay", "line: a helper alone is what it is")
    check(line(["RyukGram.dylib"]) == line(["Frameworks/RyukGram.dylib"]), "line: a path reads as its file")
    check(line(["SomethingNew.dylib"]) == "", "line: an unknown library says nothing")
    check(line(["SpotifyGlass.dylib"], ids: ["spotifyglass": "taurus"], title: "Vitrine 1.0") == "taurus", "line: the server's word beats the title")
    check(line(["SpotifyGlass.dylib"], title: "Taurus 0.60.6") == "taurus", "line: a shared file goes by the fork its title names")
    check(line(["SpotifyGlass.dylib"], title: "Spotify 9.1") == "file:spotifyglass", "line: a title that names no fork leaves the file")
    check(line(["SpotifyGlass.dylib"], title: "Taurus and Vitrine") == "file:spotifyglass", "line: nor does one that names two")
    check(line(["RyukGram.dylib"], title: "Taurus 1") == "ryukgram", "line: any other title counts for nothing")

    let missed = TweakLibrary.entries.flatMap { tweak in
        tweak.keys.filter { TweakLibrary.forkIDsByFilename[$0] == nil && line([$0 + ".dylib"]) != tweak.id }
    }
    check(missed.isEmpty, "line: every library TweakLibrary knows is known here too: \(missed)")

    let paths = ["Payload/A.app/A", "Payload/A.app/Frameworks/YTLite.dylib", "Payload/A.app/Frameworks/libswiftCore.dylib",
                 "Payload/A.app/Frameworks/UnityFramework.framework/UnityFramework", "Payload/A.app/Frameworks/Own.framework/Own"]
    check(TweakLine.names(in: paths) == ["YTLite.dylib"], "names: \(TweakLine.names(in: paths))")
    let ryuk = URL(string: "https://source.ryuksign.com/repo.json"), other = URL(string: "https://repo.example/repo.json")
    check(TweakLine.isHome(ryuk, of: "ryukgram") && !TweakLine.isHome(other, of: "ryukgram") && !TweakLine.isHome(ryuk, of: "taurus")
          && !TweakLine.isHome(nil, of: "ryukgram"), "home: RyukGram's own source is its home, for RyukGram only")

    // MARK: Another tweak is never an update

    let glass = ["SpotifyGlass.dylib"]
    let spotify = group("com.spotify.client", "Spotify", [
        Row(id: "t1", title: "Taurus 0.60.5", version: "9.1.80", inside: glass, ids: ["spotifyglass": "taurus"]),
        Row(id: "t2", title: "Taurus 0.60.6", version: "9.1.90", inside: glass, ids: ["spotifyglass": "taurus"]),
        Row(id: "v1", title: "Vitrine 2.0", version: "9.2.0", inside: glass, ids: ["spotifyglass": "vitrine"]),
        Row(id: "p1", title: "", version: "9.2.2", inside: []),
    ])
    func build(_ g: AppGroup, _ id: String) -> CatalogueBuild { g.builds.first { $0.downloadURL.absoluteString.hasSuffix("/\(id).ipa") }! }
    func short(_ b: CatalogueBuild?) -> String { b.map { $0.downloadURL.deletingPathExtension().lastPathComponent } ?? "none" }
    check(short(spotify.update(from: "9.1.80", variant: "Taurus 0.60.5", tweak: "taurus")) == "t2", "Taurus updates to Taurus")
    check(short(spotify.update(from: "9.1.90", variant: "Taurus 0.60.6", tweak: "taurus")) == "none", "the newest Taurus isn't offered Vitrine or plain Spotify")
    check(short(spotify.update(from: "9.1.90", variant: "Taurus 0.60.6")) == "none", "nor is one from before contents were saved")
    check(short(spotify.freshest(like: build(spotify, "t1"))) == "t2", "Get on an old Taurus takes the newest Taurus")
    check(spotify.isSomethingElse(build(spotify, "v1"), than: "9.1.90", variant: "Taurus 0.60.6", tweak: "taurus"), "Vitrine is something else")
    check(spotify.isSomethingElse(build(spotify, "p1"), than: "9.1.90", variant: "Taurus 0.60.6", tweak: "taurus"), "so is plain Spotify")
    check(!spotify.isSomethingElse(build(spotify, "t2"), than: "9.1.80", variant: "Taurus 0.60.5", tweak: "taurus"), "a newer Taurus isn't")

    // A title that lies: called Taurus, Vitrine inside.
    let lying = group("com.spotify.client", "Spotify", [
        Row(id: "a", title: "Taurus 0.60.6", version: "9.1.90", inside: glass, ids: ["spotifyglass": "taurus"]),
        Row(id: "b", title: "Taurus 0.61.0", version: "9.2.0", inside: glass, ids: ["spotifyglass": "vitrine"]),
    ])
    check(short(lying.update(from: "9.1.90", variant: "Taurus 0.60.6", tweak: "taurus")) == "none", "a Vitrine titled Taurus is not offered")
    check(short(lying.freshest(like: build(lying, "a"))) == "a", "nor swapped in by Get")

    // The same tweak under another uploader's name.
    let names = group("com.google.ios.youtube", "YouTube", [
        Row(id: "y1", title: "YTLite 5.2", version: "21.40.1", inside: ["YTLite.dylib"]),
        Row(id: "y2", title: "YouTube Plus", version: "21.50.1", inside: ["YTLite.dylib", "YouPiP.dylib"]),
        Row(id: "y3", title: "YTKACE 1.3", version: "21.51.1", inside: ["YTKACE.dylib", "YouPiP.dylib"]),
    ])
    check(short(names.update(from: "21.40.1", variant: "YTLite 5.2", tweak: "ytlite")) == "y2", "another name for the same tweak is an update")
    check(short(names.update(from: "21.50.1", variant: "YouTube Plus", tweak: "ytlite")) == "none", "and doesn't lead back again")

    // MARK: Never ahead of the tweak's own source

    let home = "https://source.ryuksign.com/repo.json"
    func instagram(_ date: String) -> AppGroup {
        group("com.burbn.instagram", "Instagram", [
            Row(id: "own", title: "RyukGram 2.1.0", version: "459.1.0", inside: ["RyukGram.dylib"], date: date, from: home),
            Row(id: "moved", title: "RyukGram 2.1.0", version: "460.0.0", inside: ["RyukGram.dylib"], date: "2026-12-22"),
        ])
    }
    let current = instagram("2026-12-20")
    check(short(current.update(from: "459.1.0", variant: "RyukGram 2.1.0", tweak: "ryukgram")) == "none", "RyukGram 459.1 isn't offered an unsupported 460")
    check(short(current.update(from: "458.0.0", variant: "RyukGram 2.0.9", tweak: "ryukgram")) == "own", "an older one is offered 459.1")
    check(current.isSomethingElse(build(current, "moved"), than: "459.1.0", variant: "RyukGram 2.1.0", tweak: "ryukgram"), "460's page doesn't say Update")
    check(short(instagram("2026-09-01").update(from: "459.1.0", variant: "RyukGram 2.1.0", tweak: "ryukgram")) == "moved", "a home gone quiet holds nobody back")

    // MARK: The user's sources

    func mixed(_ inside: [String]?, title: String = "Taurus 0.61.0") -> AppGroup {
        group("com.spotify.client", "Spotify", [
            Row(id: "t2", title: "Taurus 0.60.6", version: "9.1.90", inside: glass, ids: ["spotifyglass": "taurus"]),
            Row(id: "mine", title: title, version: "9.2.0", inside: inside, source: "mine"),
        ])
    }
    func offered(_ g: AppGroup) -> String { short(g.update(from: "9.1.90", variant: "Taurus 0.60.6", tweak: "taurus")) }
    check(offered(mixed(glass)) == "mine", "a source's Taurus updates one from the catalogue")
    check(offered(mixed(glass, title: "Vitrine 3.0")) == "none", "its Vitrine doesn't")
    check(offered(mixed(["EeveeSpotify.dylib"])) == "none", "nor a file with another tweak inside, whatever the title")
    check(offered(mixed(nil)) == "none", "nothing is offered before the file was looked at")
    check(mixed(nil).worthLookingInside(from: "9.1.90").map { short($0) } == ["mine"], "but it is worth a look")
    check(mixed(nil).worthLookingInside(from: "9.3").isEmpty && mixed(glass).worthLookingInside(from: "9.1.90").isEmpty,
          "an older one isn't, nor one already looked at")
    func crowd(lookedAt: Int) -> AppGroup {
        var builds = group("com.spotify.client", "Spotify", (1...40).map { Row(id: "b\($0)", title: "Spotify", version: "9.\($0).0", source: "mine") }).builds
        for (n, i) in builds.indices.sorted(by: { VersionOrder.compare(builds[$0].version, builds[$1].version) > 0 }).enumerated() where n < lookedAt {
            builds[i].peeked = PeekedFiles()
        }
        return Grouping.groups(builds)["com.spotify.client"]!
    }
    let most = AppGroup.mostLookedInside
    check(crowd(lookedAt: 0).worthLookingInside(from: "9.0").count == most, "of many, only the newest are looked at")
    check(crowd(lookedAt: most).worthLookingInside(from: "9.0").isEmpty, "and once they have been, that's the end of it")
    func closed(_ files: PeekedFiles) -> AppGroup {
        var builds = mixed(nil).builds
        for i in builds.indices where builds[i].sourceID != nil { builds[i].peeked = files }
        return Grouping.groups(builds)["com.spotify.client"]!
    }
    let refused = closed(PeekedFiles())
    check(offered(refused) == "mine" && build(refused, "mine").isUnchecked, "a host that won't show its files: offered by name, and marked unchecked")
    check(offered(closed(PeekedFiles(isGone: true))) == "none", "a file that is gone isn't offered")

    peekChecks()
}

// MARK: Looking inside

/// A zip's end: its list of files and the records after it, behind `body` bytes of anything.
private func zip(_ names: [String], body: Int, zip64: Bool = false, comment: Int = 0) -> Data {
    func le(_ value: Int, _ width: Int) -> [UInt8] { (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
    var list: [UInt8] = []
    for name in names {
        list += [0x50, 0x4b, 1, 2] + [UInt8](repeating: 0, count: 24) + le(name.utf8.count, 2) + le(3, 2) + le(0, 2)
        list += [UInt8](repeating: 0, count: 12) + Array(name.utf8) + [9, 9, 9]
    }
    var out = [UInt8](repeating: 7, count: body) + list
    if zip64 {
        let twin = out.count
        out += [0x50, 0x4b, 6, 6] + le(44, 8) + [UInt8](repeating: 0, count: 12) + le(names.count, 8) + le(names.count, 8) + le(list.count, 8) + le(body, 8)
        out += [0x50, 0x4b, 6, 7] + le(0, 4) + le(twin, 8) + le(1, 4)
        out += [0x50, 0x4b, 5, 6] + le(0, 4) + le(0xFFFF, 2) + le(0xFFFF, 2) + le(0xFFFF_FFFF, 4) + le(0xFFFF_FFFF, 4)
    } else {
        out += [0x50, 0x4b, 5, 6] + le(0, 4) + le(names.count, 2) + le(names.count, 2) + le(list.count, 4) + le(body, 4)
    }
    return Data(out + le(comment, 2) + [UInt8](repeating: 0, count: comment))
}

private final class Host: @unchecked Sendable {
    let file: Data, problem: SourcePeek.Problem?
    var reads: [Int64] = []
    init(_ file: Data, problem: SourcePeek.Problem? = nil) { self.file = file; self.problem = problem }

    func look() -> PeekedFiles? {
        let done = DispatchSemaphore(value: 0)
        let box = Box()
        Task.detached { [self] in
            box.files = await SourcePeek.look(at: URL(string: "https://repo.example/a.ipa")!) { url, from, through in
                if let problem = self.problem { throw problem }
                let end = min(Int(through) + 1, self.file.count)
                self.reads.append(Int64(end) - from)
                return .init(data: Data(self.file[Int(from)..<end]), total: Int64(self.file.count), url: url)
            }
            done.signal()
        }
        done.wait()
        return box.files
    }
    private final class Box: @unchecked Sendable { var files: PeekedFiles? }
}

private func peekChecks() {
    let inside = ["Payload/A.app/A", "Payload/A.app/Frameworks/RyukGram.dylib"]
    let small = Host(zip(inside, body: 300))
    check(small.look()?.names == ["RyukGram.dylib"], "peek: a small file")
    let big = Host(zip(inside, body: 5_000_000))
    check(big.look()?.names == ["RyukGram.dylib"] && big.reads.reduce(0, +) < 70_000, "peek: a big file costs 64 KB: \(big.reads)")
    let many = Host(zip((0..<4000).map { "Payload/A.app/Resources/picture-\($0).png" } + inside, body: 900_000))
    check(many.look()?.names == ["RyukGram.dylib"] && many.reads.count == 3, "peek: a list longer than the first read: \(many.reads)")
    check(Host(zip(inside, body: 200_000, zip64: true)).look()?.names == ["RyukGram.dylib"], "peek: zip64")
    check(Host(zip(inside, body: 900, comment: 40)).look()?.names == ["RyukGram.dylib"], "peek: a comment at the end")
    check(Host(zip(["Payload/A.app/A"], body: 900)).look()?.names == [], "peek: nothing injected is known, not unknown")

    let page = Host(Data(repeating: 0x3c, count: 90_000)).look()
    check(page != nil && page?.names == nil && page?.isGone == false, "peek: a web page instead of a zip can't be checked")
    for (what, file) in [("empty", Data()), ("cut short", zip(inside, body: 900).dropLast(30)), ("list damaged", {
        var bad = zip(inside, body: 900); bad[900] = 0; return bad
    }())] {
        let found = Host(Data(file)).look()
        check(found != nil && found?.names == nil, "peek: \(what) can't be checked, and doesn't crash")
    }
    check(Host(Data(), problem: .refused).look() == PeekedFiles(), "peek: refused is remembered")
    check(Host(Data(), problem: .gone).look() == PeekedFiles(isGone: true), "peek: gone is remembered")
    check(Host(Data(), problem: .unreachable).look() == nil, "peek: unreachable is asked again")
}
