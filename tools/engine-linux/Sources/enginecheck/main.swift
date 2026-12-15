import Foundation

// enginecheck IPA P12 PASSWORD PROFILE WORKDIR [--expect-id ID] [--id ID] [--name NAME] [--copy] [--tamper]
// enginecheck tests WORKDIR
let a = CommandLine.arguments
if a.count == 3, a[1] == "tests" { exit(try runTests(work: URL(fileURLWithPath: a[2]))) }
guard a.count >= 6 else {
    print("usage: enginecheck IPA P12 PASSWORD PROFILE WORKDIR [--expect-id ID] [--id ID] [--name NAME] [--copy] [--tamper]")
    exit(2)
}
let ipa = URL(fileURLWithPath: a[1]), p12 = URL(fileURLWithPath: a[2]), password = a[3]
let profileURL = URL(fileURLWithPath: a[4]), work = URL(fileURLWithPath: a[5])
let expectID = a.firstIndex(of: "--expect-id").map { a[$0 + 1] }
let tamper = a.contains("--tamper")
var options = SignOptions()
options.bundleID = a.firstIndex(of: "--id").map { a[$0 + 1] }
options.displayName = a.firstIndex(of: "--name").map { a[$0 + 1] }
options.secondCopy = a.contains("--copy")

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

let t = Date()
do {
    let out = try SignPipeline.run(
        .init(ipa: ipa, deleteIPAAfterUnzip: false, work: work, certificate: cert, p12: p12, password: password,
              profileURL: profileURL, profile: profile, options: options, checkScheme: "fsck07"),
        report: { print("stage: \($0)") },
        log: { print("log: \($0)") })
    print(String(format: "OK %@ %@ (%@) %lld bytes, sign %.2f s, total %.2f s", out.bundleID, out.version, out.build,
                 out.sizeBytes, out.signSeconds, Date().timeIntervalSince(t)))
    if let expectID, out.bundleID != expectID { print("FAIL: bundle ID \(out.bundleID) != \(expectID)"); exit(1) }

    // Re-open the signed IPA and check what we promised.
    let check = work.appendingPathComponent("check")
    try ZS.unzip(out.signedIPA, to: check, ipa: true)
    guard let app = AppInspector.findApp(in: check) else { print("FAIL: no app"); exit(1) }
    let info = (try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil)) as! [String: Any]
    let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    print("schemes: \(schemes)  plugins: \((try? FileManager.default.contentsOfDirectory(atPath: app.appendingPathComponent("PlugIns").path)) ?? [])")
    let insp = try AppInspector.inspect(app: app)
    print("inspect: \(insp.name) \(insp.bundleID) min \(insp.minimumOS) encrypted=\(insp.encrypted) ext=\(insp.extensions) injected=\(insp.injectedLibraries) icon=\(insp.iconPNG?.count ?? 0)B")
    try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { print("reverify: \($0)") })
    if tamper {
        // B34: a changed resource, then an unsealed extra file, must each fail; restored, the app verifies again.
        let fm = FileManager.default
        var resource: URL?
        if let e = fm.enumerator(at: app, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for case let u as URL in e where !u.path.contains("_CodeSignature") && !["Info.plist", "PkgInfo", ".DS_Store", "embedded.mobileprovision"].contains(u.lastPathComponent) {
                let v = try u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                if v.isRegularFile == true, v.isSymbolicLink != true, (1...(1 << 20)).contains(v.fileSize ?? 0), !ZS.isMachO(u) { resource = u; break }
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
            } catch let f as InstallFailure { print("tamper caught (resource): \(f.reason)") }
            try original.write(to: resource)
        } else { print("tamper (resource): no plain sealed resource in this app, skipped") }
        let extra = app.appendingPathComponent("unsealed.txt")
        try Data("x".utf8).write(to: extra)
        do {
            try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { _ in })
            print("FAIL: unsealed file passed verification"); exit(1)
        } catch let f as InstallFailure { print("tamper caught (extra file): \(f.reason)") }
        try fm.removeItem(at: extra)
        try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { print("restored: \($0)") })
        let exe = app.appendingPathComponent(info["CFBundleExecutable"] as! String)
        let fh = try FileHandle(forUpdating: exe)
        try fh.seek(toOffset: 0x4000 + 17)
        try fh.write(contentsOf: Data([0x5a]))
        try fh.close()
        do {
            try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { print($0) })
            print("FAIL: tampered binary passed verification"); exit(1)
        } catch let f as InstallFailure {
            print("tamper caught (executable): \(f.title): \(f.reason)")
        }
    }
} catch let f as InstallFailure {
    print("FAILED: \(f.title): \(f.reason) [\(f.action ?? "")]\n\(f.log)")
    exit(1)
}
