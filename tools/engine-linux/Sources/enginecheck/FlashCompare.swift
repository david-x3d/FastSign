import Foundation

// enginecheck flash-compare P12 PASSWORD PROFILE WORKDIR SAME_IPA_PY OPTIONS IPA...
// Signs every IPA with both signers, on the same input, and compares what comes out: the refusal, or every byte of
// the app, plus what the app is told about it. Run it with the clock frozen (tools/corpus-check/fixtime), or the
// signing times differ. OPTIONS is a comma-separated list: a seed (a number) for random Customise options, "plain",
// "encrypted" (the shipped policy for encrypted extensions), "ellekit=PATH", "ahead" (sign ahead, then again).

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

private func randomOptions(_ seed: UInt64, ipa: URL, icons: URL) -> (SignOptions, URL?) {
    var rng = Seeded(state: seed &* 7919 &+ UInt64(ipa.lastPathComponent.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFFFF }))
    var options = SignOptions()
    func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &rng) < percent }
    if chance(40) { options.bundleID = ["com.example.other", "a.b", "com.Example.UPPER-case.x9"].randomElement(using: &rng) }
    if chance(40) { options.displayName = ["Renamed", "Ünïcødé & <b> \"q\" 'a' 🚀", "  spaced  ", "日本語アプリ"].randomElement(using: &rng) }
    options.secondCopy = chance(20)
    if chance(30) { options.version = ["9.9.9", "1.0-beta", "2"].randomElement(using: &rng) }
    options.fileSharing = chance(25)
    options.proMotion = chance(25)
    options.gameMode = chance(25)
    options.liquidGlassOff = chance(25)
    options.keepURLSchemes = !chance(25)
    options.notifications = !chance(25)
    if chance(50) {
        // Real extensions of the app, by the names the app may use for them, and one that isn't there.
        var names = Set<String>()
        for entry in (try? ZipReader(url: ipa).entries) ?? [] {
            let parts = entry.name.split(separator: "/").map(String.init)
            if let index = parts.firstIndex(where: { $0.hasSuffix(".appex") }), index > 1 {
                names.insert(parts[2...index].joined(separator: "/"))
                names.insert(parts[index])
                names.insert((parts[index] as NSString).deletingPathExtension)
            }
        }
        options.removeExtensions = names.sorted().filter { _ in chance(25) }
        if chance(20) { options.removeExtensions.append("NotThere") }
    }
    return (options, chance(30) ? icons : nil)
}

func runFlashCompare(_ args: [String]) throws -> Int32 {
    let p12 = URL(fileURLWithPath: args[0]), password = args[1], profileURL = URL(fileURLWithPath: args[2])
    let work = URL(fileURLWithPath: args[3]), script = args[4]
    let words = args[5].split(separator: ",").map(String.init)
    let fm = FileManager.default
    let profile = try ProvisioningProfile(data: Data(contentsOf: profileURL))
    let id = try ZS.openP12(p12, password: password)
    let cert = Certificate(id: id.sha256, name: id.commonName, teamID: profile.teamID, teamName: profile.teamName,
                           kind: profile.kind(leafCommonName: id.commonName), applicationIdentifier: profile.applicationIdentifier,
                           expires: min(profile.expiration, id.notAfter), deviceCount: profile.devices.count, includesThisDevice: nil,
                           grantedEntitlements: profile.entitlements.keys.sorted(), appGroups: profile.appGroups, revoked: nil, checkedAt: nil)
    FlashSigner.keepSlack = true
    try? fm.removeItem(at: work)
    let icons = work.appendingPathComponent("icon")
    try fm.createDirectory(at: icons, withIntermediateDirectories: true)
    for file in CustomIcon.files { try Data("png \(file.name)".utf8).write(to: icons.appendingPathComponent(file.name)) }

    var same = 0, refused = 0, left = 0, bad = 0
    for path in args.dropFirst(6) {
        let ipa = URL(fileURLWithPath: path), name = ipa.deletingPathExtension().lastPathComponent
        var input = SignPipeline.Input(ipa: ipa, deleteIPAAfterUnzip: false, work: work, certificate: cert, p12: p12, password: password,
                                       profileURL: profileURL, profile: profile, options: SignOptions(), checkScheme: "fsck07")
        for word in words {
            if let seed = UInt64(word) { (input.options, input.icon) = randomOptions(seed, ipa: ipa, icons: icons) }
            if word == "encrypted" { input.encryptedPolicy = .removeEncryptedExtensions }
            if word.hasPrefix("ellekit=") { input.elleKit = URL(fileURLWithPath: String(word.dropFirst(8))) }
        }
        func attempt(_ flash: Bool) -> (Result<SignPipeline.Output, InstallFailure>, [String], URL) {
            var input = input
            input.work = work.appendingPathComponent(flash ? "flash" : "classic")
            input.flash = flash
            try? fm.createDirectory(at: input.work, withIntermediateDirectories: true)
            let lines = LineBox()
            if flash, words.contains("ahead") { FlashDesk.shared.signAhead(input) }
            do { return (.success(try SignPipeline.run(input, report: { _ in }, log: { lines.add($0) })), lines.all, input.work) }
            catch let failure as InstallFailure { return (.failure(failure), lines.all, input.work) }
            catch { return (.failure(InstallFailure(title: "?", reason: "\(error)", action: nil, log: "")), lines.all, input.work) }
        }
        let (flash, flashLog, flashWork) = attempt(true)
        let (classic, classicLog, classicWork) = attempt(false)
        defer { try? fm.removeItem(at: flashWork); try? fm.removeItem(at: classicWork) }
        func complain(_ what: String) { bad += 1; print("DIFFERENT \(name): \(what)\n    options: \(input.options)\n    " + flashLog.joined(separator: "\n    ")) }
        let ourLines = flashLog.filter { !$0.hasPrefix("Flash:") }
        switch (flash, classic) {
        case let (.failure(a), .failure(b)):
            if a.title == b.title, a.reason == b.reason { refused += 1; print("refused   \(name): \(b.reason)") } else { complain("refusals \(a.reason) / \(b.reason)") }
        case let (.failure(a), .success): complain("only flash refused: \(a.reason) \(a.log)")
        case let (.success(a), .failure(b)):
            if case .flash = a.signed { complain("only classic refused: \(b.reason) \(b.log)") } else { complain("classic refused the second time only: \(b.reason)") }
        case let (.success(a), .success(b)):
            guard case .flash(let app) = a.signed else {
                left += 1
                print("left      \(name): \(flashLog.first { $0.contains("left to the classic") } ?? "?")")
                continue
            }
            do { try app.waitForCheck() } catch { complain("check failed: \(error)"); continue }
            guard case .zip(let zip) = b.signed else { complain("classic made no zip"); continue }
            let classicLines = classicLog.filter { line in !["Space plan", "Unzipped in", "Signed in", "Verified ", "zsign"].contains { line.hasPrefix($0) } }
            if ourLines != classicLines { complain("log lines: \(ourLines) / \(classicLines)"); continue }
            if a.bundleID != b.bundleID || a.version != b.version || a.build != b.build || a.name != b.name || a.notes != b.notes
                || a.groupLedger != b.groupLedger || a.riskyEntitlements != b.riskyEntitlements { complain("output fields"); continue }
            // Through read(), as the server sends it, not write().
            let ours = flashWork.appendingPathComponent("flash.ipa")
            _ = fm.createFile(atPath: ours.path, contents: nil)
            let out = try FileHandle(forWritingTo: ours)
            var at: Int64 = 0
            while at < app.size {
                let chunk = try app.read(at: at, count: 256 << 10)
                try out.write(contentsOf: chunk)
                at += Int64(chunk.count)
            }
            try out.close()
            let compare = Process()
            compare.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            compare.arguments = ["python3", "-I", script, zip.path, ours.path]
            let pipe = Pipe()
            compare.standardOutput = pipe
            try compare.run()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            compare.waitUntilExit()
            if compare.terminationStatus == 0 {
                same += 1
                print("same      \(name): \(text.trimmingCharacters(in: .whitespacesAndNewlines)), \(flashLog.last ?? "")")
            } else { complain(text) }
        }
    }
    print("\(same) the same, \(refused) refused by both, \(left) left to classic, \(bad) DIFFERENT")
    return bad == 0 ? 0 : 1
}

// enginecheck flash-bench P12 PASSWORD PROFILE WORKDIR IPA...
// The time from the tap to an app that can be served, in ms: cold (IPA never opened), open (hashed, but the options
// have just changed), ahead (signed while on screen), then the whole classic path. TSV.
func runFlashBench(_ args: [String]) throws -> Int32 {
    let p12 = URL(fileURLWithPath: args[0]), password = args[1], profileURL = URL(fileURLWithPath: args[2])
    let work = URL(fileURLWithPath: args[3])
    let fm = FileManager.default
    let profile = try ProvisioningProfile(data: Data(contentsOf: profileURL))
    let id = try ZS.openP12(p12, password: password)
    let cert = Certificate(id: id.sha256, name: id.commonName, teamID: profile.teamID, teamName: profile.teamName,
                           kind: profile.kind(leafCommonName: id.commonName), applicationIdentifier: profile.applicationIdentifier,
                           expires: min(profile.expiration, id.notAfter), deviceCount: profile.devices.count, includesThisDevice: nil,
                           grantedEntitlements: profile.entitlements.keys.sorted(), appGroups: profile.appGroups, revoked: nil, checkedAt: nil)
    let classicToo = !args.contains("--no-classic")
    print("app\tcold\tcold+signed\tcold+checked\topen\topen+signed\tahead\tclassic\tdetails")
    for path in args.dropFirst(4) where !path.hasPrefix("--") {
        let ipa = URL(fileURLWithPath: path), name = ipa.deletingPathExtension().lastPathComponent
        var input = SignPipeline.Input(ipa: ipa, deleteIPAAfterUnzip: false, work: work, certificate: cert, p12: p12, password: password,
                                       profileURL: profileURL, profile: profile, options: SignOptions(), checkScheme: "fsck07")
        input.encryptedPolicy = .removeEncryptedExtensions
        input.elleKit = args.first { $0.hasPrefix("--ellekit=") }.map { URL(fileURLWithPath: String($0.dropFirst(10))) }
        input.flash = true
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let lines = LineBox()
        func timed(_ body: () throws -> Void) rethrows -> Double { let t = Date(); try body(); return Date().timeIntervalSince(t) * 1000 }
        func run(_ input: SignPipeline.Input) throws -> FlashApp? {
            let out = try SignPipeline.run(input, report: { _ in }, log: { lines.add($0) })
            if case .flash(let app) = out.signed { return app }
            return nil
        }
        FlashDesk.shared.clear()
        var app: FlashApp?
        var cells: [Double] = []
        cells.append(try timed { app = try run(input) })
        guard app != nil else { print("\(name)\tleft to classic: \(lines.all.first { $0.contains("left to") } ?? "")"); continue }
        // The last byte leaves only after the check, so finishing is timed on its own.
        cells.append(try cells[0] + timed { try app!.waitUntilSigned() })
        cells.append(try cells[1] + timed { try app!.waitForCheck() })
        var opens: [(Double, Double)] = []
        for round in 0..<5 {
            input.options.displayName = "Round \(round)"
            var ready = 0.0
            ready = try timed { app = try run(input) }
            let signed = try ready + timed { try app!.waitUntilSigned() }
            opens.append((ready, signed))
            try app!.waitForCheck()
        }
        let best = opens.sorted { $0.1 < $1.1 }[2]
        cells.append(best.0); cells.append(best.1)
        let detail = lines.all.last { $0.hasPrefix("Flash: stand-in") } ?? ""
        FlashDesk.shared.signAhead(input)
        cells.append(try timed { app = try run(input) })
        app = nil
        if classicToo {
            input.flash = false
            cells.append(try timed { _ = try SignPipeline.run(input, report: { _ in }, log: { _ in }) })
        }
        print(name + "\t" + cells.map { String(format: "%.1f", $0) }.joined(separator: "\t") + "\t" + detail)
    }
    let status = (try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)) ?? ""
    print(status.split(separator: "\n").filter { $0.hasPrefix("VmHWM") || $0.hasPrefix("RssAnon") }.joined(separator: "  "))
    return 0
}

// enginecheck flash-steps PROFILE WORKDIR IPA: how long each planning step takes on the stand-in, in ms, three rounds.
func runFlashSteps(_ args: [String]) throws -> Int32 {
    let profile = try ProvisioningProfile(data: Data(contentsOf: URL(fileURLWithPath: args[0])))
    let work = URL(fileURLWithPath: args[1])
    let source = try FlashSource(ipa: URL(fileURLWithPath: args[2]), identity: nil)
    try source.waitUntilHashed()
    for round in 0..<3 {
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var cells: [String] = []
        func timed<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
            let t = Date(); let value = try body()
            cells.append("\(name) \(String(format: "%.1f", Date().timeIntervalSince(t) * 1000))")
            return value
        }
        let tree = try timed("tree") { try FlashTree(source: source, folder: work.appendingPathComponent("t")) }
        let app = try timed("find") { AppInspector.findApp(in: tree.folder)! }
        _ = try timed("hygiene") { try BundleHygiene.clean(app: app) }
        _ = try timed("facts") { try AppInspector.signingFacts(app: app) }
        var options = SignOptions()
        options.displayName = "Round \(round)"
        let plan = timed("plan") { EntitlementPlanner.plan(app: app, profile: profile, options: options) }
        _ = try timed("plists") { try InfoPlistEditor.apply(app: app, options: options, plan: plan, checkScheme: "fsck07", icon: nil, selfUpdate: nil) }
        _ = try timed("versions") { try BundleHygiene.fillVersions(app: app, remove: plan.remove) }
        _ = try timed("tweaks") { try TweakFixer.run(app: app, remove: plan.remove, elleKit: args.count > 3 ? URL(fileURLWithPath: args[3]) : nil) }
        print(cells.joined(separator: "  "))
    }
    return 0
}
