import Foundation

func forkChecks(_ check: (Bool, @autoclosure () -> String) -> Void) {
    let decoder = JSONDecoder()
    let encoder = JSONEncoder()

    // Fixture rows in the staging feed shape.
    let withIdsJSON = #"{"id":"fi0000000001","displayName":"Spotify","bundleID":"com.spotify.client","version":"9.2.0","date":"2026-12-20","ts":1797744000,"dev":"@ipavault","ipa":"https://example.com/spotify.ipa","tweaks":["EeveeSpotify"],"injected":["EeveeSpotify.dylib"],"tweakIds":{"eeveespotify":"eeveespotifyreincarnated"}}"#
    let oldJSON = #"{"id":"fi0000000002","displayName":"Spotify","bundleID":"com.spotify.client","version":"9.1.0","date":"2026-12-01","ts":1796169600,"dev":"@ipavault","ipa":"https://example.com/old.ipa","tweaks":["YTLite"],"injected":["YTLite.dylib"]}"#
    let withIds = try? decoder.decode(FeedRow.self, from: Data(withIdsJSON.utf8))
    let old = try? decoder.decode(FeedRow.self, from: Data(oldJSON.utf8))
    check(withIds?.tweakIds == ["eeveespotify": "eeveespotifyreincarnated"], "tweakIds decodes from the feed fixture")
    check(old?.tweakIds == nil, "an old feed row without tweakIds still decodes")
    if let row = withIds, let data = try? encoder.encode(row), let back = try? decoder.decode(FeedRow.self, from: data) {
        check(back == row && back.tweakIds == row.tweakIds, "a row with tweakIds round-trips")
        check(String(decoding: data, as: UTF8.self).contains("\"tweakIds\""), "encoded row keeps tweakIds")
    } else {
        check(false, "a row with tweakIds encodes and decodes")
    }
    let oldBuild = old.flatMap { FeedParse.build(from: $0, hostedBase: nil) }
    check(oldBuild?.facts?.tweakIds == nil, "old rows map with no fork IDs")
    let newBuild = withIds.flatMap { FeedParse.build(from: $0, hostedBase: nil) }
    check(newBuild?.facts?.tweakIds == ["eeveespotify": "eeveespotifyreincarnated"],
          "FeedParse propagates tweakIds into BuildFacts")

    // Optional certificate ID suggestion: true, false, absent and minimal rows.
    for (flag, label) in [(true, "true"), (false, "false")] {
        let json = #"{"id":"sc0000000001","bundleID":"com.spotify.client","ipa":"https://example.com/a.ipa","suggestCertificateID":\#(flag)}"#
        let row = try? decoder.decode(FeedRow.self, from: Data(json.utf8))
        check(row?.suggestCertificateID == flag, "suggestCertificateID \(label) decodes")
        let build = row.flatMap { FeedParse.build(from: $0, hostedBase: nil) }
        check(build?.facts?.suggestCertificateID == flag,
              "suggestCertificateID \(label) maps into facts on a minimal row")
        if let row, let data = try? encoder.encode(row), let back = try? decoder.decode(FeedRow.self, from: data) {
            check(back == row && back.suggestCertificateID == flag, "suggestCertificateID \(label) round-trips")
        } else {
            check(false, "suggestCertificateID \(label) encodes and decodes")
        }
    }
    let absentRow = try? decoder.decode(FeedRow.self, from: Data(#"{"id":"sc0000000002","bundleID":"com.spotify.client","ipa":"https://example.com/b.ipa"}"#.utf8))
    check(absentRow?.suggestCertificateID == nil, "a row without suggestCertificateID decodes as absent")
    check(absentRow.flatMap { FeedParse.build(from: $0, hostedBase: nil) }?.facts?.suggestCertificateID == nil,
          "an absent suggestCertificateID stays nil in facts")
    check(old?.suggestCertificateID == nil && oldBuild?.facts?.suggestCertificateID == nil,
          "old feed rows leave suggestCertificateID absent")

    func resolved(_ tweaks: [String]?, _ injected: [String]?, _ ids: [String: String]? = nil) -> TweakLibrary.Resolution {
        TweakLibrary.resolve(tweaks: tweaks, injected: injected, tweakIds: ids)
    }
    func fallback(_ r: TweakLibrary.Resolution, _ file: String) -> Bool {
        guard r.shown.count == 1, let t = r.shown.first else { return false }
        return t.name == file && t.summary.isEmpty && t.features.isEmpty && t.author.isEmpty && t.link.isEmpty
    }

    let known: [(String, String, String, String)] = [
        ("spotifyglass", "spotifyglass.dylib", "chroma", "Chroma"),
        ("spotifyglass", "spotifyglass.dylib", "vitrine", "Vitrine"),
        ("spotifyglass", "spotifyglass.dylib", "retrine", "Retrine"),
        ("spotifyglass", "spotifyglass.dylib", "taurus", "Taurus"),
        ("eeveespotify", "EeveeSpotify.dylib", "eeveespotify", "EeveeSpotify"),
        ("eeveespotify", "EeveeSpotify.dylib", "eeveespotifyreincarnated", "EeveeSpotifyReincarnated"),
        ("bhtwitter", "BHTwitter.dylib", "bhtwitter", "BHTwitter"),
        ("bhtwitter", "BHTwitter.dylib", "neofreebird", "NeoFreeBird"),
    ]
    for (fileKey, file, id, name) in known {
        let stem = (file as NSString).deletingPathExtension
        let r = resolved([stem], [file], [fileKey: id])
        check(TweakLibrary.byID[id] != nil, "library carries \(id)")
        check(r.shown.count == 1 && r.shown.first?.id == id && r.shown.first?.name == name,
              "\(fileKey) -> \(id) shows \(name), got \(r.shown.map(\.name))")
    }

    // Missing, stale, invalid, mismatched and unknown IDs all fall back to the real injected filename.
    let badIds: [String?] = [nil, "unknown", "", "Taurus", "spotifyglass"]
    for bad in badIds {
        let ids = bad.map { ["eeveespotify": $0] }
        check(fallback(resolved(["EeveeSpotify"], ["EeveeSpotify.dylib"], ids), "EeveeSpotify.dylib"),
              "eeveespotify with bad id \(bad ?? "absent") shows EeveeSpotify.dylib")
    }
    for (fileKey, file, wrong) in [
        ("spotifyglass", "spotifyglass.dylib", "eeveespotifyreincarnated"),
        ("eeveespotify", "EeveeSpotify.dylib", "taurus"),
        ("bhtwitter", "BHTwitter.dylib", "chroma"),
    ] {
        check(fallback(resolved([], [file], [fileKey: wrong]), file),
              "\(fileKey) with mismatched \(wrong) shows \(file)")
    }
    check(fallback(resolved(["EeveeSpotify"], ["Frameworks/EeveeSpotify.dylib"], nil), "EeveeSpotify.dylib"),
          "basename and extension come from the injected path")
    check(fallback(resolved(["SpotifyGlass"], ["spotifyglass.dylib"], ["spotifyglass": "unread"]), "spotifyglass.dylib"),
          "an unread shared file shows spotifyglass.dylib")
    check(fallback(resolved(["EeveeSpotify"], nil, nil), "EeveeSpotify.dylib"),
          "a shared tweak without an injected filename still shows its filename and extension")
    check(fallback(resolved(["SpotifyGlass"], nil, nil), "spotifyglass.dylib"),
          "a shared Spotify tweak without an injected filename uses the real lowercase filename")

    check(fallback(resolved(["BHTwitter"], nil, ["bhtwitter": "neofreebird"]), "BHTwitter.dylib"),
          "a stale ID without an injected file cannot name a fork")
    check(fallback(resolved(["spotifyglass.dylib"], ["spotifyglass.dylib"]), "spotifyglass.dylib"),
          "a raw file name and its injected path produce a single fallback")

    // Injected files are used even when the tweaks list omits them.
    let omitted = resolved(["YTLite"], ["YTLite.dylib", "EeveeSpotify.dylib"], ["eeveespotify": "eeveespotifyreincarnated"])
    check(omitted.shown.map(\.id) == ["ytlite", "eeveespotifyreincarnated"],
          "injected shared file still appears when tweaks omits it: \(omitted.shown.map(\.name))")
    check(omitted.shown.first { $0.id == "ytlite" }?.summary.isEmpty == false, "unrelated tweak keeps its library details")
    check(fallback(resolved([], ["spotifyglass.dylib"], nil), "spotifyglass.dylib"),
          "omitted unread shared file shows its injected filename")

    // No duplicate or parent tile when a fork shares its parent's filename.
    let forkOnly = resolved(["EeveeSpotify", "EeveeSpotifyReincarnated"], ["EeveeSpotify.dylib", "EeveeSpotify.dylib"],
                            ["eeveespotify": "eeveespotifyreincarnated"])
    check(forkOnly.shown.count == 1 && forkOnly.shown.first?.id == "eeveespotifyreincarnated",
          "a fork build has one fork tile and no parent tile: \(forkOnly.shown.map(\.id))")
    let allShared = resolved(["SpotifyGlass", "EeveeSpotify", "BHTwitter"],
                             ["spotifyglass.dylib", "EeveeSpotify.dylib", "BHTwitter.dylib"],
                             ["spotifyglass": "taurus", "eeveespotify": "eeveespotifyreincarnated", "bhtwitter": "neofreebird"])
    check(Set(allShared.shown.map(\.id)) == ["taurus", "eeveespotifyreincarnated", "neofreebird"] && allShared.shown.count == 3,
          "three shared files map to three tiles: \(allShared.shown.map(\.id))")

    // Old feeds keep unrelated tweaks and extras, while shared files stay unnamed.
    let legacy = resolved(["YTLite", "sideloadfix", "adblock"],
                          ["YTLite.dylib", "sideloadfix.dylib", "adblock.dylib", "alightmotion.dylib",
                           "windyappiapps.dylib", "spotifyblack.dylib", "EeveeSpotify.dylib"], nil)
    check(legacy.shown.map(\.id) == ["ytlite", "file:eeveespotify"], "legacy feed keeps YTLite and unnamed shared file: \(legacy.shown.map(\.id))")
    check(legacy.shown.first { $0.id == "file:eeveespotify" }?.name == "EeveeSpotify.dylib", "legacy shared file shows its filename")
    check(legacy.fixes == 1 && legacy.premium && legacy.blocksAds && legacy.uploaderPopup,
          "legacy fixes and extras are preserved")
    check(!legacy.shown.contains { ["sideloadfix", "adblock", "alightmotion", "windyappiapps", "spotifyblack"].contains($0.id) },
          "fixes, extras and hidden files stay out of the tiles")
}
