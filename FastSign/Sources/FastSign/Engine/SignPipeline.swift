import Foundation

/// Unzip -> plan -> sign -> verify -> zip, off the main actor. Throws InstallFailure.
enum SignPipeline {
    struct Input: Sendable {
        var ipa: URL
        var deleteIPAAfterUnzip: Bool
        var work: URL
        var certificate: Certificate
        var p12: URL
        var password: String
        var profileURL: URL
        var profile: ProvisioningProfile
        var options: SignOptions
        var checkScheme: String?
    }

    struct Output: Sendable {
        var signedIPA: URL
        var bundleID: String
        var version: String          // CFBundleShortVersionString
        var build: String            // CFBundleVersion
        var name: String
        var sizeBytes: Int64
        var signSeconds: Double
    }

    typealias Report = @Sendable (InstallStage) -> Void
    typealias Log = @Sendable (String) -> Void

    static func fail(_ title: String, _ reason: String, _ action: String?, _ detail: String = "") -> InstallFailure {
        InstallFailure(title: title, reason: reason, action: action, log: detail)
    }

    static func run(_ input: Input, report: @escaping Report, log: @escaping Log) throws -> Output {
        let fm = FileManager.default
        let root = input.work.appendingPathComponent("root", isDirectory: true)
        let ents = input.work.appendingPathComponent("entitlements", isDirectory: true)
        let outDir = input.work.appendingPathComponent("out", isDirectory: true)
        try? fm.createDirectory(at: ents, withIntermediateDirectories: true)
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        // Space: unpacked + signed copy.
        let ipaSize = (try? fm.attributesOfItem(atPath: input.ipa.path)[.size] as? NSNumber)?.int64Value ?? 0
        if let free = freeSpace(input.work), free < ipaSize * 2 {
            throw fail("Not enough space", "This app needs about \(ByteCountFormatter.string(fromByteCount: ipaSize * 2, countStyle: .file)) free to sign.", "Free up space")
        }

        // 1. Unzip.
        report(.preparing)
        let t0 = Date()
        do { try ZS.unzip(input.ipa, to: root, ipa: true) } catch let e as ZSignFailure {
            throw fail("Couldn't open the app", "The IPA is damaged or incomplete.", "Download it again", e.description)
        }
        if input.deleteIPAAfterUnzip { try? fm.removeItem(at: input.ipa) }
        log("Unzipped in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        guard let app = AppInspector.findApp(in: root) else {
            throw fail("Couldn't open the app", "There's no app inside this IPA.", "Choose another file")
        }
        let inspection = try? AppInspector.inspect(app: app)
        if inspection?.encrypted == true {
            throw fail("App is encrypted", "This IPA comes from the App Store and is still encrypted, so it can't run when re-signed.", "Use a decrypted IPA")
        }

        // 2. Plan (B3-B6) and the completion check scheme.
        let plan = EntitlementPlanner.plan(app: app, profile: input.profile, options: input.options)
        plan.log.forEach(log)
        EntitlementPlanner.rewriteGroupStrings(app: app, map: plan.groupMap)
        if let scheme = input.checkScheme { injectScheme(scheme, app: app) }
        var entMap: [String: URL] = [:]
        var expected: [String: [String: Any]] = [:]
        for (i, b) in plan.bundles.enumerated() {
            let url = ents.appendingPathComponent("\(i).plist")
            guard let data = try? Entitlements.xml(b.entitlements) else { continue }
            try? data.write(to: url)
            entMap[b.relativePath] = url
            expected[b.relativePath] = b.entitlements
        }

        // 3. Sign.
        report(.signing(fraction: 0))
        let bundleCount = max(1, countBundles(app))
        let counter = Counter()
        let original = inspection?.bundleID
        let t1 = Date()
        do {
            try ZS.sign(.init(
                appFolder: root,
                p12: input.p12,
                password: input.password,
                profile: input.profileURL,
                bundleID: plan.finalBundleID != original ? plan.finalBundleID : nil,
                displayName: input.options.displayName,
                defaultEntitlements: entMap["/"],
                entitlements: entMap,
                removeBundles: plan.remove,
                removeWatch: true,
                strict: true
            ), log: { level, msg in
                if msg.contains("SignFolder:") {
                    let n = counter.increment()
                    report(.signing(fraction: min(0.99, Double(n) / Double(bundleCount))))
                }
                if level <= 2 { log((level == 1 ? "zsign error: " : "zsign: ") + msg) }
            })
        } catch let e as ZSignFailure {
            throw fail("Signing failed", e.file.isEmpty ? e.reason : "\(e.reason) File: \(e.file).", "Try Again", e.description)
        }
        let signSeconds = Date().timeIntervalSince(t1)
        log("Signed in \(String(format: "%.1f", signSeconds)) s")

        // 4. Verify.
        report(.verifying)
        try verify(app: app, expected: expected, profile: input.profile, log: log)

        // 5. Zip (STORE) and drop the unpacked copy.
        let info = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil)) as? [String: Any] ?? [:]
        let out = outDir.appendingPathComponent("app.ipa")
        do { try ZS.zip(folder: root, to: out, level: 0) } catch let e as ZSignFailure {
            throw fail("Couldn't package the app", "Writing the signed app failed. Your storage may be full.", "Free up space", e.description)
        }
        try? fm.removeItem(at: root)
        let size = (try? fm.attributesOfItem(atPath: out.path)[.size] as? NSNumber)?.int64Value ?? 0
        return Output(
            signedIPA: out,
            bundleID: info["CFBundleIdentifier"] as? String ?? plan.finalBundleID,
            version: info["CFBundleShortVersionString"] as? String ?? "1.0",
            build: info["CFBundleVersion"] as? String ?? "1",
            name: (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? "App",
            sizeBytes: size,
            signSeconds: signSeconds
        )
    }

    static func freeSpace(_ url: URL) -> Int64? {
        #if os(Linux)
        return nil
        #else
        return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        #endif
    }

    private final class Counter: @unchecked Sendable {
        private var n = 0
        private let lock = NSLock()
        func increment() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
    }

    private static func countBundles(_ app: URL) -> Int {
        var n = 1
        if let e = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil) {
            for case let u as URL in e where ["app", "appex", "framework", "xctest"].contains(u.pathExtension) { n += 1 }
        }
        return n
    }

    /// Adds a private URL scheme so we can see the app land with canOpenURL (A8, Atelier's approach).
    private static func injectScheme(_ scheme: String, app: URL) {
        let url = app.appendingPathComponent("Info.plist")
        var fmt = PropertyListSerialization.PropertyListFormat.xml
        guard let d = try? Data(contentsOf: url),
              var info = try? PropertyListSerialization.propertyList(from: d, options: [], format: &fmt) as? [String: Any] else { return }
        var types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        types.append(["CFBundleURLName": "dev.fastsign.check", "CFBundleURLSchemes": [scheme]])
        info["CFBundleURLTypes"] = types
        if let out = try? PropertyListSerialization.data(fromPropertyList: info, format: fmt, options: 0) {
            try? out.write(to: url, options: .atomic)
        }
    }

    /// B8: signature of every Mach-O, entitlements as planned, embedded profile present and sealed.
    static func verify(app: URL, expected: [String: [String: Any]], profile: ProvisioningProfile, log: Log) throws {
        let fm = FileManager.default
        let base = app.standardizedFileURL.path + "/"
        // Bundle executables -> bundle dir and relative path.
        var exes: [String: (dir: URL, rel: String)] = [:]
        var dirs: [URL] = [app]
        if let e = fm.enumerator(at: app, includingPropertiesForKeys: nil) {
            for case let u as URL in e where ["app", "appex", "framework", "xctest"].contains(u.pathExtension) { dirs.append(u) }
        }
        for d in dirs {
            guard let data = try? Data(contentsOf: d.appendingPathComponent("Info.plist")),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  let exe = info["CFBundleExecutable"] as? String else { continue }
            let p = d.standardizedFileURL.path
            let rel = d == app ? "/" : (p.hasPrefix(base) ? String(p.dropFirst(base.count)) : d.lastPathComponent)
            exes[d.appendingPathComponent(exe).standardizedFileURL.path] = (d, rel)
        }
        var checked = 0
        if let e = fm.enumerator(at: app, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let u as URL in e {
                guard (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, ZS.isMachO(u) else { continue }
                let key = u.standardizedFileURL.path
                let bundle = exes[key]
                let rel = key.hasPrefix(base) ? String(key.dropFirst(base.count)) : u.lastPathComponent
                let signedXML: String?
                do { signedXML = try ZS.verifyMachO(u, bundleDir: bundle?.dir) } catch let f as ZSignFailure {
                    throw fail("Signature check failed", "\(f.reason) File: \(rel).", "Try Again", f.description)
                }
                if let bundle, let plan = expected[bundle.rel] {
                    let got = Entitlements.parse(signedXML)
                    if !Entitlements.equal(got, plan) {
                        throw fail("Signature check failed", "Entitlements in \(rel) aren't what FastSign planned.", "Try Again",
                                   "expected: \(plan)\nsigned: \(got)")
                    }
                }
                checked += 1
            }
        }
        guard let embedded = try? Data(contentsOf: app.appendingPathComponent("embedded.mobileprovision")), embedded == profile.raw else {
            throw fail("Signature check failed", "The provisioning profile wasn't embedded in the app.", "Try Again")
        }
        // Every file must be sealed in CodeResources (except the executable and the seal itself).
        if let data = try? Data(contentsOf: app.appendingPathComponent("_CodeSignature/CodeResources")),
           let res = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
           let files2 = res["files2"] as? [String: Any] {
            if files2["embedded.mobileprovision"] == nil {
                throw fail("Signature check failed", "The embedded profile isn't sealed.", "Try Again")
            }
        } else {
            throw fail("Signature check failed", "The app's resource seal (CodeResources) is missing.", "Try Again")
        }
        log("Verified \(checked) Mach-O files")
    }
}
