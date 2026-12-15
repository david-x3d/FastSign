import Foundation

// enginecheck tests WORKDIR: unit tests for the Swift engine pieces that need no certificate.
// InfoPlistEditor, EncryptedPolicy, the seal check. Prints one line per check.

final class TestRun {
    var failures = 0
    var count = 0
    func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
        count += 1
        if ok { print("ok   \(name)") } else { failures += 1; print("FAIL \(name) \(detail())") }
    }
}

func writePlist(_ obj: [String: Any], _ url: URL, _ format: PropertyListSerialization.PropertyListFormat) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: obj, format: format, options: 0).write(to: url)
}

func readPlist(_ url: URL) throws -> (dict: [String: Any], binary: Bool) {
    let data = try Data(contentsOf: url)
    let obj = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
    return (obj, data.starts(with: Array("bplist00".utf8)))
}

func eq(_ a: Any?, _ b: Any?) -> Bool {
    guard let a, let b else { return a == nil && b == nil }
    return NSDictionary(dictionary: ["v": a]).isEqual(to: ["v": b])
}

func runTests(work: URL) throws -> Int32 {
    let t = TestRun()
    let fm = FileManager.default
    try? fm.removeItem(at: work)
    try fm.createDirectory(at: work, withIntermediateDirectories: true)

    // MARK: InfoPlistEditor fidelity: the synthetic plist_fidelity data, binary and XML.
    let date = Date(timeIntervalSince1970: 1_577_934_245) // 2020-01-02 03:04:05 UTC
    func fidelityInfo(_ id: String) -> [String: Any] {
        ["CFBundleIdentifier": id, "CFBundleExecutable": "Syn", "CFBundleName": "Syn", "Date": date,
         "Data": Data([0, 1, 0xff]), "Real": 1.5, "RealWhole": 2.0, "Big": 1 << 40, "Neg": -7,
         "Uni": "café \u{1F600}", "Esc": "a & b < c > d \" '", "Empty": [String: Any](), "EmptyArr": [Any](),
         "Bool": false, "Nested": ["a": [1, ["b": "c"]]], "CFBundleURLTypes": [["CFBundleURLSchemes": ["syn"]]]]
    }
    for format in [PropertyListSerialization.PropertyListFormat.binary, .xml] {
        let tag = format == .binary ? "binary" : "xml"
        let app = work.appendingPathComponent("fid-\(tag)/Syn.app")
        let info = fidelityInfo("com.fastsign.syn")
        try writePlist(info, app.appendingPathComponent("Info.plist"), format)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.share", "CFBundleExecutable": "Share",
                        "Ref": "com.fastsign.syn.share and com.fastsign.synthetic",
                        "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"]],
                       app.appendingPathComponent("PlugIns/Share.appex/Info.plist"), format)
        let before = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
        let shareBefore = try Data(contentsOf: app.appendingPathComponent("PlugIns/Share.appex/Info.plist"))

        // No change asked: both files stay byte for byte.
        var same = SigningPlan(finalBundleID: "com.fastsign.syn")
        same.bundles = [.init(relativePath: "/", originalID: "com.fastsign.syn", finalID: "com.fastsign.syn", entitlements: [:]),
                        .init(relativePath: "PlugIns/Share.appex", originalID: "com.fastsign.syn.share", finalID: "com.fastsign.syn.share", entitlements: [:])]
        let noLog = try InfoPlistEditor.apply(app: app, options: SignOptions(), plan: same, checkScheme: nil)
        let after = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
        let shareAfter = try Data(contentsOf: app.appendingPathComponent("PlugIns/Share.appex/Info.plist"))
        t.check(noLog.isEmpty && after == before && shareAfter == shareBefore,
                "\(tag): nothing asked, nothing written (byte-identical)", "\(noLog)")

        // New ID and display name.
        var plan = SigningPlan(finalBundleID: "com.fastsign.renamed")
        plan.bundles = [.init(relativePath: "/", originalID: "com.fastsign.syn", finalID: "com.fastsign.renamed", entitlements: [:]),
                        .init(relativePath: "PlugIns/Share.appex", originalID: "com.fastsign.syn.share", finalID: "com.fastsign.renamed.share", entitlements: [:])]
        var opts = SignOptions()
        opts.bundleID = "com.fastsign.renamed"
        opts.displayName = "  Renamed \u{1F680}  "
        let log = try InfoPlistEditor.apply(app: app, options: opts, plan: plan, checkScheme: "fsck07")
        let (got, binary) = try readPlist(app.appendingPathComponent("Info.plist"))
        t.check(binary == (format == .binary), "\(tag): format kept")
        t.check(got["CFBundleIdentifier"] as? String == "com.fastsign.renamed", "\(tag): CFBundleIdentifier set")
        t.check(got["CFBundleDisplayName"] as? String == "Renamed \u{1F680}", "\(tag): display name set and trimmed, emoji intact",
                "\(got["CFBundleDisplayName"] ?? "nil")")
        t.check(got["CFBundleName"] as? String == "Syn", "\(tag): CFBundleName untouched")
        let schemes = (got["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        t.check(schemes == ["syn", "fsck07"], "\(tag): check scheme appended, app's own kept", "\(schemes)")
        var changedKeys: [String] = []
        for (k, v) in info where !["CFBundleIdentifier", "CFBundleURLTypes"].contains(k) && !eq(v, got[k]) { changedKeys.append(k) }
        t.check(changedKeys.isEmpty, "\(tag): every other value identical (dates, data, reals, big ints, unicode)", "\(changedKeys)")
        t.check((got["Date"] as? Date) == date, "\(tag): date not shifted", "\(got["Date"] ?? "nil")")
        let (share, _) = try readPlist(app.appendingPathComponent("PlugIns/Share.appex/Info.plist"))
        t.check(share["CFBundleIdentifier"] as? String == "com.fastsign.renamed.share", "\(tag): nested CFBundleIdentifier")
        t.check(share["Ref"] as? String == "com.fastsign.syn.share and com.fastsign.synthetic", "\(tag): free text not rewritten")
        t.check(log.count >= 3, "\(tag): changes logged", "\(log)")
    }

    // MARK: B15 references, App Groups, .appexpt, prefix rule.
    do {
        let app = work.appendingPathComponent("b15/App.app")
        try writePlist(["CFBundleIdentifier": "com.orig", "CFBundleExecutable": "App",
                        "BGTaskSchedulerPermittedIdentifiers": ["com.orig.refresh", "com.other.task"],
                        "AppGroup": "group.com.orig"], app.appendingPathComponent("Info.plist"), .binary)
        try writePlist(["CFBundleIdentifier": "com.orig.watchext", "CFBundleExecutable": "W",
                        "NSExtension": ["NSExtensionAttributes": ["WKAppBundleIdentifier": "com.orig.watchkitapp"],
                                        "NSExtensionFileProviderDocumentGroup": "group.com.orig"]],
                       app.appendingPathComponent("PlugIns/W.appex/Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.original.other", "CFBundleExecutable": "O",
                        "EXAppExtensionAttributes": ["EXExtensionPointIdentifier": "com.orig.point"],
                        "WKCompanionAppBundleIdentifier": "com.origx"],
                       app.appendingPathComponent("Extensions/O.appex/Info.plist"), .xml)
        try writePlist(["EXExtensionPointIdentifier": "com.orig.point", "EXExtensionPointSDK": [String: Any]()],
                       app.appendingPathComponent("Extensions/P.appexpt/Info.plist"), .xml)
        var plan = SigningPlan(finalBundleID: "com.new")
        plan.bundles = [.init(relativePath: "/", originalID: "com.orig", finalID: "com.new", entitlements: [:]),
                        .init(relativePath: "PlugIns/W.appex", originalID: "com.orig.watchext", finalID: "com.new.watchext", entitlements: [:]),
                        .init(relativePath: "Extensions/O.appex", originalID: "com.original.other", finalID: "com.original.other", entitlements: [:])]
        plan.groupMap = ["group.com.orig": "group.com.new"]
        var opts = SignOptions()
        opts.bundleID = "com.new"
        _ = try InfoPlistEditor.apply(app: app, options: opts, plan: plan, checkScheme: nil)
        let main = try readPlist(app.appendingPathComponent("Info.plist")).dict
        t.check(main["BGTaskSchedulerPermittedIdentifiers"] as? [String] == ["com.new.refresh", "com.other.task"],
                "B15: BGTaskSchedulerPermittedIdentifiers re-prefixed, others kept", "\(main["BGTaskSchedulerPermittedIdentifiers"] ?? "nil")")
        t.check(main["AppGroup"] as? String == "group.com.new", "B4: App Group string mapped")
        let w = try readPlist(app.appendingPathComponent("PlugIns/W.appex/Info.plist"))
        let ext = w.dict["NSExtension"] as? [String: Any]
        t.check((ext?["NSExtensionAttributes"] as? [String: Any])?["WKAppBundleIdentifier"] as? String == "com.new.watchkitapp",
                "B15: WKAppBundleIdentifier (nested deep) re-prefixed")
        t.check(ext?["NSExtensionFileProviderDocumentGroup"] as? String == "group.com.new", "B15: FileProvider document group mapped")
        t.check(w.dict["CFBundleIdentifier"] as? String == "com.new.watchext" && !w.binary, "B15: nested ID set, XML kept")
        let o = try readPlist(app.appendingPathComponent("Extensions/O.appex/Info.plist")).dict
        t.check((o["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String == "com.new.point",
                "B15: EXExtensionPointIdentifier re-prefixed")
        t.check(o["WKCompanionAppBundleIdentifier"] as? String == "com.origx", "B15: com.origx is not under com.orig (prefix + dot)")
        t.check(o["CFBundleIdentifier"] as? String == "com.original.other", "unprefixed nested ID kept")
        let pt = try readPlist(app.appendingPathComponent("Extensions/P.appexpt/Info.plist")).dict
        t.check(pt["EXExtensionPointIdentifier"] as? String == "com.new.point", "B15: .appexpt point re-prefixed")
    }

    // MARK: Failures name the file.
    do {
        let app = work.appendingPathComponent("bad/App.app")
        try fm.createDirectory(at: app.appendingPathComponent("PlugIns/X.appex"), withIntermediateDirectories: true)
        try writePlist(["CFBundleIdentifier": "com.a", "CFBundleExecutable": "A"], app.appendingPathComponent("Info.plist"), .xml)
        try Data("not a plist".utf8).write(to: app.appendingPathComponent("PlugIns/X.appex/Info.plist"))
        var plan = SigningPlan(finalBundleID: "com.b")
        plan.bundles = [.init(relativePath: "/", originalID: "com.a", finalID: "com.b", entitlements: [:]),
                        .init(relativePath: "PlugIns/X.appex", originalID: "com.a.x", finalID: "com.b.x", entitlements: [:])]
        do {
            _ = try InfoPlistEditor.apply(app: app, options: SignOptions(), plan: plan, checkScheme: nil)
            t.check(false, "broken nested Info.plist refused")
        } catch let f as InfoPlistEditor.Failure {
            t.check(f.file == "PlugIns/X.appex/Info.plist", "broken nested Info.plist refused, file named", f.description)
        }
    }

    // MARK: EncryptedPolicy: both policies, one switch point, plain names.
    do {
        typealias P = EncryptedPolicy
        t.check(P.decide(encryptedParts: []) == .fine, "B26: nothing encrypted is fine")
        for policy in [P.refuseApp, .removeEncryptedExtensions] {
            for parts in [["App"], ["Frameworks/F.framework/F", "PlugIns/S.appex/S"], ["libtweak.dylib"]] {
                if case let .refuse(title, _, _, _) = P.decide(encryptedParts: parts, policy: policy) {
                    t.check(title == "App is encrypted", "B26 \(policy): encrypted app code \(parts) refuses")
                } else { t.check(false, "B26 \(policy): encrypted app code \(parts) refuses") }
            }
        }
        if case let .refuse(title, reason, _, _) = P.decide(encryptedParts: ["PlugIns/Share.appex/Share"], policy: .refuseApp) {
            t.check(title == "Extension is encrypted" && reason == "Its share extension is still encrypted from the App Store, so FastSign can't sign this IPA.",
                    "B26 refuseApp: names the extension", reason)
        } else { t.check(false, "B26 refuseApp: names the extension") }
        let d = P.decide(encryptedParts: ["PlugIns/B.appex/B", "PlugIns/A.appex/Frameworks/X.framework/X", "Watch/W.app/W"],
                         policy: .removeEncryptedExtensions)
        if case let .remove(bundles, names, note, _) = d {
            t.check(bundles == ["PlugIns/A.appex", "PlugIns/B.appex", "Watch"], "B26 remove: bundles to drop", "\(bundles)")
            t.check(names == ["the A extension", "the B extension", "the Apple Watch app"], "B26 remove: names", "\(names)")
            t.check(note == "Removed the A and B extensions and the Apple Watch app: they're still encrypted from the App Store. The app works without them.",
                    "B26 remove: user note", note)
        } else { t.check(false, "B26 remove policy returns .remove", "\(d)") }
        // The corpus apps, named from their extension points (pipeline) and from folder names alone (preflight).
        let corpus: [(String, [String: String], String)] = [
            ("discord", ["PlugIns/BroadcastUpload.appex": "com.apple.broadcast-services-upload",
                         "PlugIns/NotificationService.appex": "com.apple.usernotifications.service",
                         "PlugIns/Share.appex": "com.apple.share-services"],
             "Removed the screen sharing, notification and share extensions: they're still encrypted from the App Store. The app works without them."),
            ("instagram", ["PlugIns/InstagramNotificationExtension.appex": "com.apple.usernotifications.service",
                           "PlugIns/InstagramShareExtension.appex": "com.apple.share-services"],
             "Removed the notification and share extensions: they're still encrypted from the App Store. The app works without them."),
            ("spotify", ["PlugIns/IntentsExtension.appex": "com.apple.intents-service",
                         "PlugIns/MessagesExtension.appex": "com.apple.message-payload-provider",
                         "PlugIns/NotificationContentExtension.appex": "com.apple.usernotifications.content-extension",
                         "PlugIns/NotificationServiceExtension.appex": "com.apple.usernotifications.service"],
             "Removed the Siri and notification extensions and the iMessage app: they're still encrypted from the App Store. The app works without them."),
            ("widget", ["PlugIns/DiscordWidget.appex": "com.apple.widgetkit-extension"],
             "Removed the widget: it's still encrypted from the App Store. The app works without it."),
        ]
        for (name, points, want) in corpus {
            let parts = points.keys.map { $0 + "/" + (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            for (how, pts) in [("points", points), ("folder names", [:])] {
                if case let .remove(_, _, note, _) = P.decide(encryptedParts: parts, points: pts, policy: .removeEncryptedExtensions) {
                    t.check(note == want, "B26 note \(name) from \(how)", note)
                } else { t.check(false, "B26 note \(name) from \(how) returns .remove") }
            }
        }
        if case let .remove(_, _, _, preflight) = P.decide(encryptedParts: ["PlugIns/Share.appex/Share", "PlugIns/W.appex/W"],
                                                            points: ["PlugIns/W.appex": "com.apple.widgetkit-extension"]) {
            t.check(preflight == "Its share extension and its widget are still encrypted from the App Store, so FastSign removes them. The app works without them.",
                    "B26 remove: preflight copy", preflight)
        } else { t.check(false, "B26 remove: preflight copy") }
        t.check(P.label(of: "AppClips/C.app") == .init(what: nil, noun: "App Clip"), "B26: App Clip label")
        t.check(P.label(of: "PlugIns/FooBarExtension.appex") == .init(what: "FooBar", noun: "extension"), "B26: unknown extension keeps its name")
        t.check(P.phrase([.init(what: nil, noun: "widget"), .init(what: nil, noun: "widget")], det: "the") == "the widgets", "B26: two widgets")
        let all = ([P.refuseApp, .removeEncryptedExtensions].flatMap { pol in
            [["PlugIns/S.appex/S"], ["App"], ["PlugIns/A.appex/A", "Watch/W.app/W"]].map { P.decide(encryptedParts: $0, policy: pol) }
        }).map { "\($0)" }.joined()
        t.check(!all.contains("\u{2014}") && !all.contains("\u{2013}"), "B26: no dashes in the copy")
        t.check(P.current == .removeEncryptedExtensions, "B26: shipped policy removes encrypted extensions")
        var insp = AppInspection(name: "a", bundleID: "b", version: "", build: "", minimumOS: "", sizeBytes: 0, encrypted: true,
                                 injectedLibraries: [], extensions: [], iconPNG: nil)
        t.check(insp.blockedByEncryption, "B26: feed data (main binary encrypted, no part detail) blocks")
        insp.encryptedParts = ["PlugIns/S.appex/S"]
        t.check(!insp.blockedByEncryption, "B26: extension-only doesn't block")
        insp.encryptedParts = ["App", "PlugIns/S.appex/S"]
        t.check(insp.blockedByEncryption, "B26: main executable plus extension blocks")
    }

    // MARK: B26 with the planner: which encrypted extensions are worth a note.
    do {
        let app = work.appendingPathComponent("b26/Syn.app")
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn"], app.appendingPathComponent("Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.share", "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"]],
                       app.appendingPathComponent("PlugIns/Share.appex/Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.widget", "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]],
                       app.appendingPathComponent("PlugIns/Widget.appex/Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.watchkitapp"], app.appendingPathComponent("Watch/W.app/Info.plist"), .xml)
        func profile(_ appID: String) throws -> ProvisioningProfile {
            let plist: [String: Any] = ["Name": "t", "UUID": "u", "TeamIdentifier": ["TEAM123456"],
                                        "Entitlements": ["application-identifier": "TEAM123456." + appID]]
            return try ProvisioningProfile(data: PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
        }
        let parts = ["PlugIns/Share.appex/Share", "Watch/W.app/W"]
        let points = EncryptedPolicy.extensionPoints(app: app, encryptedParts: parts)
        t.check(points == ["PlugIns/Share.appex": "com.apple.share-services"], "B26: extension points read from Info.plist", "\(points)")
        var bundles: [String] = []
        if case let .remove(b, _, _, _) = EncryptedPolicy.decide(encryptedParts: parts, points: points) { bundles = b }
        t.check(bundles == ["PlugIns/Share.appex", "Watch"], "B26 planner: decide removes the share extension and Watch", "\(bundles)")
        let wild = try profile("*")
        var options = SignOptions()
        let first = EntitlementPlanner.plan(app: app, profile: wild, options: options)
        let extra = EncryptedPolicy.keptBy(planRemoving: first.remove, bundles)
        t.check(extra == ["PlugIns/Share.appex"], "B26 wildcard: only the share extension needs removing (Watch goes anyway)", "\(extra)")
        options.removeExtensions += extra
        let second = EntitlementPlanner.plan(app: app, profile: wild, options: options)
        t.check(EncryptedPolicy.keptBy(planRemoving: second.remove, bundles).isEmpty, "B26 wildcard: replan removes every encrypted bundle", "\(second.remove)")
        t.check(second.remove.contains("PlugIns/Share.appex") && !second.remove.contains("PlugIns/Widget.appex"),
                "B26 wildcard: the decrypted widget stays", "\(second.remove)")
        t.check(EncryptedPolicy.removalNote(bundles: extra, points: points)
                == "Removed the share extension: it's still encrypted from the App Store. The app works without it.", "B26 wildcard: note")
        let explicit = try profile("com.fastsign.syn")
        let ex = EntitlementPlanner.plan(app: app, profile: explicit, options: SignOptions())
        t.check(EncryptedPolicy.keptBy(planRemoving: ex.remove, bundles).isEmpty, "B26 explicit: every extension goes anyway, no note", "\(ex.remove)")
    }

    // MARK: SpacePlan: stage arithmetic.
    do {
        let mb: Int64 = 1 << 20
        var p = SpacePlan(ipa: 1000 * mb, unpacked: 2500 * mb, zipped: 2501 * mb, largestMachO: 100 * mb, keepsIPA: false, virtualZip: false)
        // Download: unzip I+U 3500, sign U 2500, package U+Z 5001, install Z+D 5001; headroom 100+25+50.
        t.check(p.peak == (5001 + 175) * mb, "B18 download peak = U+Z + L + 1% + 50 MB", "\(p.peak / mb) MB")
        t.check(p.needFree(onDisk: p.ipa) == (4001 + 175) * mb, "B18 the downloaded IPA already on disk counts", "\(p.needFree(onDisk: p.ipa) / mb)")
        t.check(p.peak > 2 * p.ipa, "B18 the audit's case: 1 GB IPA, 2.5 GB unpacked, beats the old 2x check")
        p.keepsIPA = true
        t.check(p.peak == (6001 + 175) * mb, "B18 local import keeps the IPA through packaging", "\(p.peak / mb)")
        p.virtualZip = true
        t.check(p.peak == (6000 + 175) * mb, "B18 virtual zip: I + U + installd", "\(p.peak / mb)")
        p.keepsIPA = false
        t.check(p.peak == (5000 + 175) * mb && p.needBeforePackaging == (2500 + 175) * mb, "B18 virtual zip download", "\(p.peak / mb)")
        let e = SpacePlan.estimate(ipaBytes: 100 * mb, unpackedBytes: nil, keepsIPA: false)
        t.check(e?.unpacked == 320 * mb, "B18 estimate from the IPA size assumes 3.2x unpacked")
        t.check(SpacePlan.roundUp(0) == 0 && SpacePlan.roundUp(1) == 4096 && SpacePlan.roundUp(4097) == 8192,
                "B18 unpacked files count whole 4 KB blocks")
        t.check(VirtualZip.enabled == false, "B20 virtual zip is off by default")
        var c = ByteCoverage()
        c.add(900, 1000)               // a suffix range first
        t.check(!c.covers(1000), "B39 a suffix range alone isn't the whole file")
        c.add(0, 400); c.add(600, 900)
        t.check(!c.covers(1000) && c.ranges.count == 2, "B39 a gap keeps it unfinished", "\(c.ranges)")
        c.add(350, 650)
        t.check(c.covers(1000) && c.ranges == [0...999], "B39 covered once every byte went out", "\(c.ranges)")
        t.check(VirtualZipBody.crc32(Data("123456789".utf8)) == 0xCBF4_3926, "B20 CRC-32 check value")
    }

    try customiseTests(t, work: work)
    try runInstallTests(t, work: work)
    try runHardenTests(t, work: work)   // harden branch: B7 and friends (HardenTests.swift)
    try runStorageTests(t, work: work)  // B25, D7, E10 (StorageTests.swift)
    runDownloadCheckTests(t)            // D6 (StorageTests.swift)
    try runDeviceFitTests(t, work: work) // C5 (DeviceFitTests.swift)
    try runSelfUpdateTests(t, work: work)

    print("\(t.count - t.failures)/\(t.count) passed")
    return t.failures == 0 ? 0 : 1
}
