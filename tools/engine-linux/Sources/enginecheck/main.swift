import Foundation

// enginecheck IPA P12 PASSWORD PROFILE WORKDIR [--expect-id ID] [--id ID] [--name NAME] [--copy] [--vzip] [--tamper] [--remove-encrypted] [--refuse-encrypted] [--ellekit DYLIB]
// enginecheck tests WORKDIR
let args = CommandLine.arguments
if args.count == 3, args[1] == "tests" { exit(try runTests(work: URL(fileURLWithPath: args[2]))) }
if args.count >= 3, args[1] == "tweakfix" {   // enginecheck tweakfix APPDIR...: tweak fixes on unpacked .app folders (edits them)
    var status: Int32 = 0
    for path in args.dropFirst(2) {
        print("== \(path)")
        do {
            let result = try TweakFixer.run(app: URL(fileURLWithPath: path), remove: [])
            result.log.forEach { print("log: \($0)") }
            result.notes.forEach { print("note: \($0)") }
            print("changed: \(result.changed.joined(separator: ", "))")
        } catch let refusal as TweakFixer.Refusal {
            print("REFUSED: \(refusal.title): \(refusal.reason) [\(refusal.detail)]"); status = 1
        }
    }
    exit(status)
}
if args.count >= 3, args[1] == "space" {   // enginecheck space IPA...: the space plan, TSV in bytes
    print("ipa\tI\tU\tZ\tL\tpeak_download\tpeak_local\tpeak_download_vzip")
    for path in args.dropFirst(2) {
        var plan = try SpacePlan.measure(ipa: URL(fileURLWithPath: path), keepsIPA: false)
        plan.virtualZip = false
        let downloadPeak = plan.peak
        plan.keepsIPA = true
        let localPeak = plan.peak
        plan.keepsIPA = false; plan.virtualZip = true
        print("\(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)\t\(plan.ipa)\t\(plan.unpacked)\t\(plan.zipped)\t\(plan.largestMachO)\t\(downloadPeak)\t\(localPeak)\t\(plan.peak)")
    }
    exit(0)
}
guard args.count >= 6 else {
    print("usage: enginecheck IPA P12 PASSWORD PROFILE WORKDIR [--expect-id ID] [--id ID] [--name NAME] [--copy] [--vzip] [--tamper] [--remove-encrypted] [--refuse-encrypted] [--ellekit DYLIB]")
    exit(2)
}
let ipa = URL(fileURLWithPath: args[1]), p12 = URL(fileURLWithPath: args[2]), password = args[3]
let profileURL = URL(fileURLWithPath: args[4]), work = URL(fileURLWithPath: args[5])
let expectID = args.firstIndex(of: "--expect-id").map { args[$0 + 1] }
let tamper = args.contains("--tamper")
var options = SignOptions()
options.bundleID = args.firstIndex(of: "--id").map { args[$0 + 1] }
options.displayName = args.firstIndex(of: "--name").map { args[$0 + 1] }
options.secondCopy = args.contains("--copy")
if args.contains("--vzip") { UserDefaults.standard.set(true, forKey: VirtualZip.defaultsKey) }

try? FileManager.default.removeItem(at: work)
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

let profile = try ProvisioningProfile(data: Data(contentsOf: profileURL))
let id = try ZS.openP12(p12, password: password)
print("profile: \(profile.name) \(profile.applicationIdentifier) wildcard=\(profile.isWildcard) kind=\(profile.kind(leafCommonName: id.commonName)) groups=\(profile.appGroups)")
print("leaf in profile: \(profile.contains(certificateDER: id.leafDER))")

let cert = Certificate(id: id.sha256, name: id.commonName, teamID: profile.teamID, teamName: profile.teamName,
                       kind: profile.kind(leafCommonName: id.commonName), applicationIdentifier: profile.applicationIdentifier,
                       expires: min(profile.expiration, id.notAfter), deviceCount: profile.devices.count, includesThisDevice: nil,
                       grantedEntitlements: profile.entitlements.keys.sorted(), appGroups: profile.appGroups, revoked: nil, checkedAt: nil)

let startedAt = Date()
do {
    var input = SignPipeline.Input(ipa: ipa, deleteIPAAfterUnzip: false, work: work, certificate: cert, p12: p12, password: password,
                                   profileURL: profileURL, profile: profile, options: options, checkScheme: "fsck07")
    if args.contains("--remove-encrypted") { input.encryptedPolicy = .removeEncryptedExtensions }   // the shipped default
    if args.contains("--refuse-encrypted") { input.encryptedPolicy = .refuseApp }   // the stricter policy
    if let i = args.firstIndex(of: "--ellekit") { input.elleKit = URL(fileURLWithPath: args[i + 1]) }   // FastSign's ElleKit copy
    let out = try SignPipeline.run(
        input,
        report: { print("stage: \($0)") },
        log: { print("log: \($0)") })
    print(String(format: "OK %@ %@ (%@) %lld bytes, sign %.2f s, total %.2f s", out.bundleID, out.version, out.build,
                 out.sizeBytes, out.signSeconds, Date().timeIntervalSince(startedAt)))
    if let expectID, out.bundleID != expectID { print("FAIL: bundle ID \(out.bundleID) != \(expectID)"); exit(1) }
    let signedIPA: URL
    switch out.signed {
    case .zip(let url):
        signedIPA = url
    case .folder(let folder):
        // Materialise the virtual zip in 1 MB reads, then check 200 random ranges against the file.
        let started = Date()
        let body = try VirtualZipBody(folder: folder)
        let built = Date().timeIntervalSince(started)
        signedIPA = work.appendingPathComponent("vzip.ipa")
        FileManager.default.createFile(atPath: signedIPA.path, contents: nil)
        let output = try FileHandle(forWritingTo: signedIPA)
        var offset: Int64 = 0
        while offset < body.size {
            let chunk = try body.read(at: offset, count: 1 << 20)
            try output.write(contentsOf: chunk)
            offset += Int64(chunk.count)
        }
        try output.close()
        let whole = try FileHandle(forReadingFrom: signedIPA)
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let start = Int64.random(in: 0..<body.size, using: &rng)
            let count = Int.random(in: 1...(1 << 20), using: &rng)
            try whole.seek(toOffset: UInt64(start))
            let want = try whole.read(upToCount: count) ?? Data()
            if try body.read(at: start, count: count) != want { print("FAIL: vzip range \(start)+\(count) differs"); exit(1) }
        }
        try whole.close()
        print(String(format: "vzip: %lld bytes, %d entries, index and CRCs %.2f s, 200 ranges match", body.size, body.entries.count, built))
        try ZS.zip(folder: folder, to: work.appendingPathComponent("zs.ipa"), level: 0)   // the reference, for cmp
    }

    // Re-open the signed IPA and check what we promised.
    let check = work.appendingPathComponent("check")
    try ZS.unzip(signedIPA, to: check, ipa: true)
    guard let app = AppInspector.findApp(in: check) else { print("FAIL: no app"); exit(1) }
    let info = (try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil)) as! [String: Any]
    let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    print("schemes: \(schemes)  plugins: \((try? FileManager.default.contentsOfDirectory(atPath: app.appendingPathComponent("PlugIns").path)) ?? [])")
    let insp = try AppInspector.inspect(app: app)
    print("inspect: \(insp.name) \(insp.bundleID) min \(insp.minimumOS) encrypted=\(insp.encrypted) ext=\(insp.extensions) injected=\(insp.injectedLibraries) icon=\(insp.iconPNG?.count ?? 0)B")
    try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { print("reverify: \($0)") })
    if tamper {
        // A changed resource, then an unsealed extra file, must each fail; restored, the app verifies again.
        let fm = FileManager.default
        var resource: URL?
        if let files = fm.enumerator(at: app, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for case let file as URL in files where !file.path.contains("_CodeSignature") && !["Info.plist", "PkgInfo", ".DS_Store", "embedded.mobileprovision"].contains(file.lastPathComponent) {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                if values.isRegularFile == true, values.isSymbolicLink != true, (1...(1 << 20)).contains(values.fileSize ?? 0), !ZS.isMachO(file) { resource = file; break }
            }
        }
        if let resource {
            let original = try Data(contentsOf: resource)
            var changed = original
            changed[changed.count / 2] ^= 0x01
            try changed.write(to: resource)
            do {
                try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { _ in })
                print("FAIL: changed resource passed verification"); exit(1)
            } catch let failure as InstallFailure { print("tamper caught (resource): \(failure.reason)") }
            try original.write(to: resource)
        } else { print("tamper (resource): no plain sealed resource in this app, skipped") }
        let extra = app.appendingPathComponent("unsealed.txt")
        try Data("x".utf8).write(to: extra)
        do {
            try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { _ in })
            print("FAIL: unsealed file passed verification"); exit(1)
        } catch let failure as InstallFailure { print("tamper caught (extra file): \(failure.reason)") }
        try fm.removeItem(at: extra)
        try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { print("restored: \($0)") })
        let exe = app.appendingPathComponent(info["CFBundleExecutable"] as! String)
        let handle = try FileHandle(forUpdating: exe)
        try handle.seek(toOffset: 0x4000 + 17)
        try handle.write(contentsOf: Data([0x5a]))
        try handle.close()
        do {
            try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { print($0) })
            print("FAIL: tampered binary passed verification"); exit(1)
        } catch let failure as InstallFailure {
            print("tamper caught (executable): \(failure.title): \(failure.reason)")
        }
    }
} catch let failure as InstallFailure {
    print("FAILED: \(failure.title): \(failure.reason) [\(failure.action ?? "")]\n\(failure.log)")
    exit(1)
}
