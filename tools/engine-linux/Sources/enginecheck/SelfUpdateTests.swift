import Foundation

// E11: FastSign updating itself (Engine/SelfUpdate.swift). Pure decisions plus the Info.plist step on a fake app.

func runSelfUpdateTests(_ t: TestRun, work: URL) throws {
    typealias V = SelfUpdate.Version
    let running = "app.topaz2298.ocelot606"
    let target = SelfUpdate.Target(bundleID: running, running: V(short: "1.0", build: "1"), teamID: "TEAM123456",
                                   applicationIdentifier: "TEAM123456." + running,
                                   keychainGroups: ["TEAM123456." + running], appGroups: [])

    // MARK: Versions
    t.check(SelfUpdate.order(V(short: "1.0", build: "2"), against: V(short: "1.0", build: "1")) == .newer, "E11 order: a higher build is newer")
    t.check(SelfUpdate.order(V(short: "1.1", build: "1"), against: V(short: "1.0.9", build: "40")) == .newer, "E11 order: the marketing version wins over the build")
    t.check(SelfUpdate.order(V(short: "1.0", build: "1"), against: V(short: "1.0.0", build: "1")) == .same, "E11 order: 1.0 equals 1.0.0")
    t.check(SelfUpdate.order(V(short: "1.0", build: "9"), against: V(short: "1.0", build: "10")) == .older, "E11 order: build numbers compare as numbers")
    t.check(SelfUpdate.order(V(short: "1.0", build: "1.2"), against: V(short: "1.0", build: "1.10")) == .older, "E11 order: dotted builds too")
    t.check(V(info: ["CFBundleShortVersionString": "1.2", "CFBundleVersion": "7"]) == V(short: "1.2", build: "7"), "E11 version from Info.plist")
    t.check(V(info: ["CFBundleVersion": "7"]) == V(short: "7", build: "7"), "E11 version: build alone stands in")
    t.check(V(info: [:]) == nil, "E11 version: none without either key")
    t.check(V(short: "1.2", build: "7").description == "1.2 (7)" && V(short: "3", build: "3").description == "3", "E11 version shown as 1.2 (7)")

    // MARK: Is it FastSign, and newer?
    let fsInfo: [String: Any] = [
        "CFBundleExecutable": "FastSign", "CFBundleIdentifier": "dev.fastsign.app",
        "CFBundleShortVersionString": "1.0", "CFBundleVersion": "2",
        "CFBundleURLTypes": [["CFBundleURLName": "dev.fastsign", "CFBundleURLSchemes": ["fastsign"]]],
        "LSApplicationQueriesSchemes": SelfUpdate.checkSchemes,
        "BGTaskSchedulerPermittedIdentifiers": ["dev.fastsign.app.install.*"],
    ]
    t.check(SelfUpdate.isFastSign(fsInfo), "E11 FastSign's Info.plist is recognised")
    t.check(!SelfUpdate.isFastSign(["CFBundleExecutable": "YouTube", "CFBundleURLTypes": [["CFBundleURLSchemes": ["fastsign"]]]]),
            "E11 another executable isn't FastSign, whatever its schemes")
    t.check(!SelfUpdate.isFastSign(["CFBundleExecutable": "FastSign"]), "E11 an executable named FastSign with no FastSign keys isn't enough")
    t.check(SelfUpdate.refusal(info: fsInfo, target: target) == nil, "E11 a newer FastSign goes ahead")
    t.check(SelfUpdate.refusal(info: ["CFBundleExecutable": "YouTube"], target: target)?.title == "That isn't FastSign", "E11 another app is refused")
    var same = fsInfo; same["CFBundleVersion"] = "1"
    t.check(SelfUpdate.refusal(info: same, target: target)?.title == "Already up to date", "E11 the same version is refused")
    var allow = target; allow.allowSameVersion = true
    t.check(SelfUpdate.refusal(info: same, target: allow) == nil, "E11 the same version goes ahead with -FSSelfUpdateAllowSame")
    var older = fsInfo; older["CFBundleShortVersionString"] = "0.9"; older["CFBundleVersion"] = "50"
    let r = SelfUpdate.refusal(info: older, target: allow)
    t.check(r?.title == "That's an older FastSign" && r?.reason.contains("0.9 (50)") == true && r?.reason.contains("1.0 (1)") == true,
            "E11 an older FastSign is always refused, with both versions", "\(String(describing: r))")

    // MARK: Options
    var remembered = SignOptions()
    remembered.displayName = "Mine"; remembered.version = "9.9"; remembered.iconID = "x"; remembered.keepURLSchemes = false
    remembered.secondCopy = true; remembered.removeExtensions = ["Share"]; remembered.expectedSHA256 = String(repeating: "a", count: 64)
    let o = SelfUpdate.signOptions(remembered, target: target)
    t.check(o.bundleID == running && o.keepURLSchemes && o.displayName == nil && o.version == nil && o.iconID == nil
            && !o.secondCopy && o.removeExtensions.isEmpty && o.expectedSHA256 == remembered.expectedSHA256,
            "E11 self-update signs as the running bundle ID with nothing customised, hash kept", "\(o)")

    // MARK: retarget (BGTask identifiers)
    t.check(SelfUpdate.retarget("dev.fastsign.app.install.*", to: running, from: ["dev.fastsign.app"]) == running + ".install.*", "E11 BGTask: built prefix swapped")
    t.check(SelfUpdate.retarget("app.prev.id.install.*", to: running, from: ["app.prev.id", "dev.fastsign.app"]) == running + ".install.*", "E11 BGTask: the IPA's own prefix swapped")
    t.check(SelfUpdate.retarget("x.y.z.install.*", to: running, from: ["dev.fastsign.app"]) == running + ".install.*", "E11 BGTask: an unknown prefix keeps FastSign's .install. tail")
    t.check(SelfUpdate.retarget(running + ".install.*", to: running, from: ["dev.fastsign.app"]) == running + ".install.*", "E11 BGTask: already right stays")
    t.check(SelfUpdate.retarget("com.other.refresh", to: running, from: ["dev.fastsign.app"]) == "com.other.refresh", "E11 BGTask: unrelated IDs left alone")

    // MARK: rewriteInfo
    do {
        // A build re-signed by zsign -b elsewhere: bundle ID changed, BGTask not; a stale check scheme; no fastsign
        // scheme; half the check queries.
        var info: [String: Any] = [
            "CFBundleExecutable": "FastSign", "CFBundleIdentifier": "app.prev.id",
            "BGTaskSchedulerPermittedIdentifiers": ["dev.fastsign.app.install.*"],
            "CFBundleURLTypes": [["CFBundleURLName": "dev.fastsign.check", "CFBundleURLSchemes": ["fsck03"]],
                                 ["CFBundleURLName": "other", "CFBundleURLSchemes": ["fsck05"]]],
            "LSApplicationQueriesSchemes": Array(SelfUpdate.checkSchemes.prefix(10)) + ["cydia"],
        ]
        let log = SelfUpdate.rewriteInfo(&info, target: target, originalID: "app.prev.id")
        t.check(info["CFBundleIdentifier"] as? String == running, "E11 rewrite: running bundle ID")
        t.check(info["BGTaskSchedulerPermittedIdentifiers"] as? [String] == [running + ".install.*"], "E11 rewrite: BGTask under the running ID", "\(info)")
        let schemes = SelfUpdate.urlSchemes(info)
        t.check(schemes == ["fastsign"], "E11 rewrite: check scheme entries gone, fastsign:// added", "\(schemes)")
        let q = info["LSApplicationQueriesSchemes"] as? [String] ?? []
        t.check(Set(SelfUpdate.checkSchemes).isSubset(of: Set(q)) && q.contains("cydia") && q.count == 21, "E11 rewrite: all 20 check queries, others kept", "\(q)")
        t.check(log.count == 5, "E11 rewrite: one log line per change", "\(log)")
        var again = info
        t.check(SelfUpdate.rewriteInfo(&again, target: target, originalID: running).isEmpty && NSDictionary(dictionary: again).isEqual(to: info),
                "E11 rewrite: a second pass changes nothing")
    }

    // MARK: The planner, pinning and InfoPlistEditor together on a fake FastSign.app
    do {
        let app = work.appendingPathComponent("e11/FastSign.app")
        try writePlist(fsInfo, app.appendingPathComponent("Info.plist"), .binary)
        func profile(_ appID: String, _ extra: [String: Any] = [:]) throws -> ProvisioningProfile {
            var e = extra
            e["application-identifier"] = "TEAM123456." + appID
            let plist: [String: Any] = ["Name": "t", "UUID": "u", "TeamIdentifier": ["TEAM123456"], "Entitlements": e]
            return try ProvisioningProfile(data: PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
        }
        let wild = try profile("*", ["keychain-access-groups": ["TEAM123456.*"], "com.apple.security.application-groups": ["group.a"]])
        let opts = SelfUpdate.signOptions(SignOptions(), target: target)
        var plan = EntitlementPlanner.plan(app: app, profile: wild, options: opts)
        var pinned = target
        pinned.keychainGroups = ["TEAM123456.shared", "TEAM123456." + running, "OTHERTEAM1.x", "TEAM123456.*"]
        pinned.appGroups = ["group.a", "group.b"]
        SelfUpdate.pinEntitlements(&plan, target: pinned, profile: wild)
        let main = plan.bundles.first { $0.relativePath == "/" }
        let kc = main?.entitlements["keychain-access-groups"] as? [String] ?? []
        t.check(kc == ["TEAM123456.shared", "TEAM123456." + running, "TEAM123456.*"], "E11 pin: running keychain groups exactly, in order, wildcard kept, other teams out", "\(kc)")
        // The device case: zsign signed FastSign with [TEAM.*, com.apple.token]; the update must sign the same list.
        var dev = EntitlementPlanner.plan(app: app, profile: try profile(running, ["keychain-access-groups": ["TEAM123456.*", "com.apple.token"]]), options: opts)
        var devTarget = target; devTarget.keychainGroups = ["TEAM123456.*", "com.apple.token"]
        SelfUpdate.pinEntitlements(&dev, target: devTarget, profile: try profile(running, ["keychain-access-groups": ["TEAM123456.*", "com.apple.token"]]))
        let devKC = dev.bundles.first { $0.relativePath == "/" }?.entitlements["keychain-access-groups"] as? [String]
        t.check(devKC == ["TEAM123456.*", "com.apple.token"], "E11 pin: [TEAM.*, com.apple.token] signs as exactly that (certificate passwords stay readable)", "\(String(describing: devKC))")
        t.check(main?.entitlements["com.apple.security.application-groups"] as? [String] == ["group.a"], "E11 pin: granted App Groups kept",
                "\(String(describing: main?.entitlements))")
        t.check(plan.log.contains { $0.contains("can't keep keychain group OTHERTEAM1.x") } && plan.log.contains { $0.contains("can't keep App Group group.b") },
                "E11 pin: what can't be kept is logged", "\(plan.log)")
        t.check(main?.entitlements["application-identifier"] as? String == "TEAM123456." + running, "E11 plan: application-identifier under the running ID")
        let log = try InfoPlistEditor.apply(app: app, options: opts, plan: plan, checkScheme: nil, selfUpdate: target)
        let (got, binary) = try readPlist(app.appendingPathComponent("Info.plist"))
        t.check(got["CFBundleIdentifier"] as? String == running && binary, "E11 editor: running bundle ID, still binary", "\(got)")
        t.check(got["BGTaskSchedulerPermittedIdentifiers"] as? [String] == [running + ".install.*"], "E11 editor: BGTask re-prefixed", "\(got)")
        t.check(SelfUpdate.urlSchemes(got) == ["fastsign"], "E11 editor: fastsign:// kept and no check scheme added", "\(got)")
        t.check((got["LSApplicationQueriesSchemes"] as? [String])?.count == 20, "E11 editor: the 20 check queries kept")
        t.check(got["CFBundleShortVersionString"] as? String == "1.0" && got["CFBundleVersion"] as? String == "2", "E11 editor: the version is the update's own", "\(log)")

        // Pinning with nothing to pin leaves the plan alone.
        var bare = EntitlementPlanner.plan(app: app, profile: wild, options: opts)
        let before = bare.bundles.first?.entitlements["keychain-access-groups"] as? [String]
        var none = target; none.keychainGroups = []
        SelfUpdate.pinEntitlements(&bare, target: none, profile: wild)
        t.check(bare.bundles.first?.entitlements["keychain-access-groups"] as? [String] == before, "E11 pin: nothing signed, nothing changed")
    }

    // MARK: Will iOS take it?
    t.check(SelfUpdate.problems(target: target, profileTeam: "TEAM123456", profileAppID: "TEAM123456.*").isEmpty, "E11 same team, wildcard: fine")
    t.check(SelfUpdate.problems(target: target, profileTeam: "TEAM123456", profileAppID: "TEAM123456." + running).isEmpty, "E11 same team, explicit for this ID: fine")
    t.check(SelfUpdate.problems(target: target, profileTeam: "OTHER12345", profileAppID: "OTHER12345.*")
            == [.otherTeam(running: "TEAM123456", signing: "OTHER12345")], "E11 another team is a problem (and only that one)")
    t.check(SelfUpdate.problems(target: target, profileTeam: "TEAM123456", profileAppID: "TEAM123456.com.else")
            == [.appID(running: "TEAM123456." + running, new: "TEAM123456.com.else")], "E11 explicit profile for another ID: installd refuses")
    var unknown = target; unknown.teamID = nil; unknown.applicationIdentifier = nil
    t.check(SelfUpdate.problems(target: unknown, profileTeam: "OTHER12345", profileAppID: "OTHER12345.*").isEmpty, "E11 nothing known about the running copy: no claim")
    t.check(SelfUpdate.Problem.otherTeam(running: "A", signing: "B").reason.contains("deletes your certificates"), "E11 the team warning says what deleting costs")

    // MARK: Which certificate
    typealias C = SelfUpdate.Candidate
    let certs = [C(id: "aa", profileUUID: "p1", usable: true), C(id: "bb", profileUUID: "p2", usable: true), C(id: "cc", profileUUID: "p3", usable: true)]
    t.check(SelfUpdate.pickCertificate(certs, signerIDs: ["BB", "cc"], ownProfileUUID: "p3", activeID: "aa")! == ("cc", .installedWith),
            "E11 pick: the one FastSign is signed with, profile UUID breaking a tie")
    t.check(SelfUpdate.pickCertificate(certs, signerIDs: ["bb", "cc"], ownProfileUUID: nil, activeID: "aa")! == ("bb", .installedWith),
            "E11 pick: first signer when the profile is unknown")
    var dead = certs; dead[1].usable = false
    t.check(SelfUpdate.pickCertificate(dead, signerIDs: ["bb"], ownProfileUUID: "p2", activeID: "aa")! == ("aa", .active),
            "E11 pick: an expired or revoked signer falls back to the active one")
    t.check(SelfUpdate.pickCertificate(certs, signerIDs: ["zz"], ownProfileUUID: nil, activeID: "bb")! == ("bb", .active), "E11 pick: not one of yours: active")
    t.check(SelfUpdate.pickCertificate(certs, signerIDs: [], ownProfileUUID: nil, activeID: "gone")! == ("aa", .active), "E11 pick: no active: the first")
    t.check(SelfUpdate.pickCertificate([], signerIDs: ["aa"], ownProfileUUID: nil, activeID: nil) == nil, "E11 pick: no certificates: none")

    // MARK: Pending record and the next launch
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let p = SelfUpdate.Pending(bundleID: running, from: V(short: "1.0", build: "1"), to: V(short: "1.0", build: "2"),
                               startedAt: now.addingTimeInterval(-60), stage: .handedOff, log: ["a"])
    t.check(SelfUpdate.outcome(p, running: V(short: "1.0", build: "2"), bundleID: running, now: now) == .updated(V(short: "1.0", build: "2")), "E11 relaunch on the new build: updated")
    t.check(SelfUpdate.outcome(p, running: V(short: "1.0", build: "1"), bundleID: running, now: now) == .notApplied(V(short: "1.0", build: "1")), "E11 relaunch on the old build: not applied")
    t.check(SelfUpdate.outcome(p, running: V(short: "1.1", build: "1"), bundleID: running, now: now) == .stale, "E11 something newer since: say nothing")
    t.check(SelfUpdate.outcome(p, running: V(short: "1.0", build: "2"), bundleID: "other", now: now) == .stale, "E11 another bundle ID: say nothing")
    t.check(SelfUpdate.outcome(p, running: V(short: "1.0", build: "2"), bundleID: running, now: now.addingTimeInterval(SelfUpdate.pendingLifetime)) == .stale,
            "E11 a day old: say nothing")
    t.check(SelfUpdate.notice(.updated(V(short: "1.2", build: "7")))?.message == "Now on 1.2 (7). Your certificates and apps are still here.", "E11 notice: updated")
    t.check(SelfUpdate.notice(.notApplied(V(short: "1.0", build: "1")))?.title == "FastSign wasn't updated", "E11 notice: not applied")
    t.check(SelfUpdate.notice(.stale) == nil, "E11 notice: stale says nothing")
    do {
        let store = SelfUpdate.PendingStore(url: work.appendingPathComponent("e11/state/self-update.json"))
        t.check(store.load() == nil, "E11 store: nothing saved yet")
        var big = p
        big.log = (0..<400).map(String.init)
        try store.save(big)
        let back = store.load()
        t.check(back?.from == p.from && back?.to == p.to && back?.stage == .handedOff && back?.startedAt == p.startedAt,
                "E11 store: round trip", "\(String(describing: back))")
        t.check(back?.log.count == 300 && back?.log.first == "100", "E11 store: the log keeps its last 300 lines")
        store.clear()
        t.check(store.load() == nil, "E11 store: cleared")
    }

    // MARK: Hand-off
    let h = SelfUpdate.HandOff.standard(iOSMajor: 26)
    t.check(h.action == .suspendThenExit && h.settle == 1.5 && h.exitDelay == 1, "E11 hand-off default: suspend, then exit")
    let o2 = h.overridden(action: "EXIT", settle: 4, exitDelay: nil)
    t.check(o2.action == .exit && o2.settle == 4 && o2.exitDelay == 1, "E11 hand-off overrides apply")
    t.check(h.overridden(action: "nonsense", settle: -1, exitDelay: 500) == h, "E11 hand-off: bad overrides ignored")

    // MARK: Sources
    let feed = URL(string: "https://example.invalid/fastsign/latest.json")!
    let j = Data(#"{"version":"1.2","build":7,"url":"FastSign-1.2.ipa","size":1234,"sha256":"\#(String(repeating: "AB", count: 32))"}"#.utf8)
    let offer = SelfUpdate.parseFeed(j, feedURL: feed)
    t.check(offer?.version == V(short: "1.2", build: "7") && offer?.location == .remote(URL(string: "https://example.invalid/fastsign/FastSign-1.2.ipa")!)
            && offer?.sizeBytes == 1234 && offer?.sha256 == String(repeating: "ab", count: 32), "E11 feed: relative link, numeric build, hash lower-cased",
            "\(String(describing: offer))")
    let plain = Data(#"{"version":"1.2","url":"http://192.168.1.5/F.ipa","sha256":"nope"}"#.utf8)
    t.check(SelfUpdate.parseFeed(plain, feedURL: feed) == nil, "E11 feed: http refused")
    t.check(SelfUpdate.parseFeed(plain, feedURL: feed, allowHTTP: true)?.sha256 == nil, "E11 feed: http for a local test, a bad hash dropped")
    t.check(SelfUpdate.parseFeed(Data(#"{"url":"https://x/F.ipa"}"#.utf8), feedURL: feed) == nil, "E11 feed: no version, no offer")
    t.check(SelfUpdate.parseFeed(Data("not json".utf8), feedURL: feed) == nil, "E11 feed: junk, no offer")
    let noted = SelfUpdate.parseFeed(Data(#"{"version":"1.3","url":"F.ipa","notes":"  Faster signing.  "}"#.utf8), feedURL: feed)
    t.check(noted?.notes == "Faster signing." && offer?.notes == nil, "E11 feed: notes trimmed, absent is nil")

    do {
    // The launch alert: newer, not skipped, at most once a day.
    let pNow = Date(timeIntervalSince1970: 2_000_000_000)
    let run = V(short: "1.2", build: "7")
    let newer = SelfUpdate.Offer(version: V(short: "1.3", build: "9"), location: .remote(feed), sizeBytes: nil, sha256: nil)
    t.check(SelfUpdate.shouldPrompt(newer, running: run, skipped: nil, lastPrompt: nil, now: pNow), "E11 prompt: newer version asks")
    t.check(!SelfUpdate.shouldPrompt(newer, running: run, skipped: "1.3 (9)", lastPrompt: nil, now: pNow), "E11 prompt: skipped version stays quiet")
    t.check(SelfUpdate.shouldPrompt(newer, running: run, skipped: "1.2 (8)", lastPrompt: nil, now: pNow), "E11 prompt: a later version than the skipped one asks")
    t.check(!SelfUpdate.shouldPrompt(newer, running: run, skipped: nil, lastPrompt: pNow.addingTimeInterval(-3600), now: pNow), "E11 prompt: Later waits a day")
    t.check(SelfUpdate.shouldPrompt(newer, running: run, skipped: nil, lastPrompt: pNow.addingTimeInterval(-90_000), now: pNow), "E11 prompt: asks again after a day")
    var sameV = newer; sameV.version = run
    t.check(!SelfUpdate.shouldPrompt(sameV, running: run, skipped: nil, lastPrompt: nil, now: pNow), "E11 prompt: same version never asks")
    var bare = newer; bare.version = nil
    t.check(!SelfUpdate.shouldPrompt(bare, running: run, skipped: nil, lastPrompt: nil, now: pNow), "E11 prompt: a bare IPA link never asks")

    }

    let home = work.appendingPathComponent("e11/home").path
    try FileManager.default.createDirectory(atPath: home + "/Documents", withIntermediateDirectories: true)
    t.check(SelfUpdate.source(fromArgument: "https://h.invalid/F.ipa", home: home) == .ipa(URL(string: "https://h.invalid/F.ipa")!), "E11 argument: https IPA")
    t.check(SelfUpdate.source(fromArgument: "http://192.168.1.5:8765/FastSign.ipa", home: home) == .ipa(URL(string: "http://192.168.1.5:8765/FastSign.ipa")!),
            "E11 argument: http on the LAN (DEBUG)")
    t.check(SelfUpdate.source(fromArgument: "https://h.invalid/latest.json", home: home) == .feed(URL(string: "https://h.invalid/latest.json")!), "E11 argument: a feed")
    let inside = URL(fileURLWithPath: home + "/Documents/FastSign.ipa").standardizedFileURL.resolvingSymlinksInPath()
    t.check(SelfUpdate.source(fromArgument: "file://" + home + "/Documents/FastSign.ipa", home: home) == .file(inside), "E11 argument: file URL in the container")
    t.check(SelfUpdate.source(fromArgument: "Documents/FastSign.ipa", home: home) == .file(inside), "E11 argument: path relative to the container")
    t.check(SelfUpdate.source(fromArgument: "/etc/passwd", home: home) == nil, "E11 argument: outside the container refused")
    t.check(SelfUpdate.source(fromArgument: "Documents/../../x.ipa", home: home) == nil, "E11 argument: .. out of the container refused")
    t.check(SelfUpdate.source(fromArgument: "  ", home: home) == nil && SelfUpdate.source(fromArgument: "https:///x", home: home) == nil,
            "E11 argument: empty or hostless refused")
}
