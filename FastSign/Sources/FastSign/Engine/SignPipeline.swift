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
        /// B26: the app uses EncryptedPolicy.current; the Linux harness sets it to build device proof DP8.
        var encryptedPolicy: EncryptedPolicy = .current
        /// F21: the picked icon's CustomIcon folder, nil = the app's own.
        var icon: URL? = nil
        /// I2: App Groups already handed out on this device; the plan adds this app's.
        var groupLedger = AppGroupLedger()
        /// E11: FastSign signing a newer FastSign over itself (SelfUpdate.swift). nil for every other app.
        var selfUpdate: SelfUpdate.Target? = nil
        /// B7: the ElleKit build for tweaks that need Cydia Substrate (FastSign's bundled copy; the harness passes one).
        var elleKit: URL? = TweakFixer.bundledElleKit()
    }

    /// The signed app: a STORE zip on disk, or the signed folder (holding Payload/) to serve as a virtual zip.
    enum Signed: Sendable { case zip(URL), folder(URL) }

    struct Output: Sendable {
        var signed: Signed
        var signedIPA: URL? { if case .zip(let u) = signed { return u } else { return nil } }
        var bundleID: String
        var version: String          // CFBundleShortVersionString
        var build: String            // CFBundleVersion
        var name: String
        var sizeBytes: Int64         // the zip on disk; virtual zip: SpacePlan's Z (within 2% on the corpus)
        var signSeconds: Double
        /// One-line notes for the user (B26: encrypted extensions removed). Calm news, not errors.
        var notes: [String] = []
        /// I2: the ledger with this app's App Groups recorded, for the caller to save.
        var groupLedger = AppGroupLedger()
        /// A14: blocklisted entitlements kept because the profile grants them (a refusal may point at them).
        var riskyEntitlements: [String] = []
    }

    typealias Report = @Sendable (InstallStage) -> Void
    typealias Log = @Sendable (String) -> Void

    static func fail(_ title: String, _ reason: String, _ action: String?, _ detail: String = "") -> InstallFailure {
        InstallFailure(title: title, reason: reason, action: action, log: detail)
    }

    /// B22: the disk filled up part way (zsign says so with ZS_ERR_NOSPACE). Never "damaged" or "try again".
    static func outOfSpace(_ doing: String, _ space: SpacePlan, _ work: URL, _ e: ZSignFailure) -> InstallFailure {
        let free = freeSpace(work).map { " \(SpacePlan.format($0)) is free now." } ?? ""
        return fail("Not enough space", "The device ran out of storage while FastSign was \(doing) the app. It needs about \(SpacePlan.format(space.needFree(onDisk: space.ipa))) free.\(free)",
                    "Free up space", e.description)
    }

    static func run(_ input: Input, report: @escaping Report, log: @escaping Log) throws -> Output {
        let fm = FileManager.default
        let root = input.work.appendingPathComponent("root", isDirectory: true)
        let ents = input.work.appendingPathComponent("entitlements", isDirectory: true)
        let outDir = input.work.appendingPathComponent("out", isDirectory: true)
        for dir in [ents, outDir] {
            do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
                throw fail("Couldn't prepare the app", "FastSign couldn't make its work folder. Your storage may be full.", "Free up space",
                           "\(dir.path): \(error)")
            }
        }

        // Space: every stage's peak from the central directory; the IPA is already on disk.
        let space: SpacePlan
        do { space = try SpacePlan.measure(ipa: input.ipa, keepsIPA: !input.deleteIPAAfterUnzip) } catch {
            throw fail("Couldn't open the app", "The IPA is damaged or incomplete.", "Download it again", "\(input.ipa.path): \(error)")
        }
        log("Space plan: IPA \(SpacePlan.format(space.ipa)), unpacked \(SpacePlan.format(space.unpacked)), peak \(SpacePlan.format(space.peak))")
        if let free = freeSpace(input.work), free < space.needFree(onDisk: space.ipa) {
            throw fail("Not enough space", space.shortfallMessage(free: free, onDisk: space.ipa), "Free up space")
        }

        // 1. Unzip.
        report(.preparing)
        let t0 = Date()
        do { try ZS.unzip(input.ipa, to: root, ipa: true) } catch let e as ZSignFailure {
            if e.noSpace { throw outOfSpace("unpacking", space, input.work, e) }
            // D8: a zip-slip entry or the same file twice is refused for what it is, not as a bad download.
            if e.reason.contains("unsafe path") {
                throw fail("This IPA isn't safe to open", "It contains a file that would be written outside the app, so FastSign won't unpack it.",
                           "Choose another file", e.description)
            }
            if e.reason.contains("this file twice") {
                throw fail("Couldn't open the app", "The IPA contains the same file twice, so there's no way to tell which one is right.",
                           "Choose another file", e.description)
            }
            throw fail("Couldn't open the app", "The IPA is damaged or incomplete.", "Download it again", e.description)
        }
        if input.deleteIPAAfterUnzip {
            do { try fm.removeItem(at: input.ipa) } catch { log("Couldn't delete the IPA after unzipping (\(input.ipa.lastPathComponent)): \(error)") }
        }
        log("Unzipped in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        guard let app = AppInspector.findApp(in: root) else {
            throw fail("Couldn't open the app", "There's no app inside this IPA.", "Choose another file")
        }
        // B13/B14: bundles zsign can't sign are removed (and listed) or refused before anything looks at them.
        var notes: [String] = []
        do {
            let hygiene = try BundleHygiene.clean(app: app)
            hygiene.log.forEach(log)
            notes += hygiene.notes
        } catch let r as BundleHygiene.Refusal {
            throw fail(r.title, r.reason, r.action, r.detail)
        }
        let inspection: AppInspection
        do { inspection = try AppInspector.inspect(app: app) } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? "FastSign couldn't read the app inside this IPA."
            throw fail("Couldn't open the app", reason, "Choose another file", "\(error)")
        }

        // Encrypted code: EncryptedPolicy decides, here and in preflight.
        var options = input.options
        // E11: only a newer FastSign, signed as the running one with nothing customised.
        if let su = input.selfUpdate {
            let info = (try? InfoPlistEditor.readDict(app.appendingPathComponent("Info.plist"))) ?? [:]
            if let r = SelfUpdate.refusal(info: info, target: su) { throw fail(r.title, r.reason, nil, "self-update: \(inspection.bundleID) \(inspection.version) (\(inspection.build))") }
            options = SelfUpdate.signOptions(options, target: su)
            log("Self-update: FastSign \(inspection.version) (\(inspection.build)) over \(su.running) as \(su.bundleID)")
        }
        let encryptedParts = inspection.encryptedParts ?? []
        let points = EncryptedPolicy.extensionPoints(app: app, encryptedParts: encryptedParts)
        var removeEncrypted: [String] = []
        switch EncryptedPolicy.decide(encryptedParts: encryptedParts, points: points, policy: input.encryptedPolicy) {
        case .fine: break
        case let .refuse(title, reason, action, _):
            throw fail(title, reason, action, "encrypted: " + encryptedParts.joined(separator: ", "))
        case let .remove(bundles, _, _, _):
            removeEncrypted = bundles
            log("Still encrypted from the App Store: " + encryptedParts.joined(separator: ", "))
        }

        // 2. Plan (B3-B6), then every Info.plist change in one step (B28, B15, B4 groups, A8 check scheme).
        var plan = EntitlementPlanner.plan(app: app, profile: input.profile, options: options, ledger: input.groupLedger)
        // B26: Watch apps, App Clips and (explicit profiles) every extension go anyway, so only the encrypted
        // extensions the plan would have kept are added, planned again and told to the user.
        let extra = EncryptedPolicy.keptBy(planRemoving: plan.remove, removeEncrypted)
        if !extra.isEmpty {
            options.removeExtensions += extra
            plan = EntitlementPlanner.plan(app: app, profile: input.profile, options: options, ledger: input.groupLedger)
            let note = EncryptedPolicy.removalNote(bundles: extra, points: points)
            notes.append(note)
            log(note)
        }
        if let kept = EncryptedPolicy.keptBy(planRemoving: plan.remove, removeEncrypted).first {
            throw fail("Signing failed", "FastSign couldn't remove an encrypted extension.", "Try Again", "still planned: \(kept)")
        }
        if let su = input.selfUpdate { SelfUpdate.pinEntitlements(&plan, target: su, profile: input.profile) }
        plan.log.forEach(log)
        if !plan.sharesGroupsWith.isEmpty {
            notes.append("Shares storage with \(plan.sharesGroupsWith.joined(separator: " and ")): the certificate has no free App Group left.")
        }
        if let icon = input.icon, !CustomIcon.isComplete(icon) {
            throw fail("Couldn't prepare the app", "The new icon is missing. Choose it again in Customise.", "Customise", icon.path)
        }
        do {
            try InfoPlistEditor.apply(app: app, options: options, plan: plan, checkScheme: input.checkScheme, icon: input.icon,
                                      selfUpdate: input.selfUpdate).forEach(log)
        } catch let e as InfoPlistEditor.Failure {
            throw fail("Couldn't prepare the app", "\(e.reason): \(e.file).", "Try Again", e.description)
        }
        do { try BundleHygiene.fillVersions(app: app, remove: plan.remove).forEach(log) } catch let e as InfoPlistEditor.Failure {
            throw fail("Couldn't prepare the app", "\(e.reason): \(e.file).", "Try Again", e.description)
        }
        // B7: tweak load paths, arm64e.old and missing jailbreak libraries, before anything is signed.
        do {
            let tweaks = try TweakFixer.run(app: app, remove: plan.remove, elleKit: input.elleKit)
            tweaks.log.forEach(log)
            notes += tweaks.notes
        } catch let r as TweakFixer.Refusal {
            throw fail(r.title, r.reason, r.action, r.detail)
        }
        var entMap: [String: URL] = [:]
        var expected: [String: [String: Any]] = [:]
        for (i, b) in plan.bundles.enumerated() {
            let url = ents.appendingPathComponent("\(i).plist")
            let name = b.relativePath == "/" ? "the app" : b.relativePath
            let data: Data
            do { data = try Entitlements.xml(b.entitlements) } catch {
                throw fail("Signing failed", "FastSign couldn't build the entitlements for \(name).", "Try Again", "\(error)")
            }
            do { try data.write(to: url) } catch {
                throw fail("Signing failed", "Writing the entitlements for \(name) failed. Your storage may be full.", "Free up space", "\(error)")
            }
            entMap[b.relativePath] = url
            expected[b.relativePath] = b.entitlements
        }

        // 3. Sign.
        report(.signing(fraction: 0))
        let bundleCount = max(1, codeBundles(app).count)
        let counter = Counter()
        let t1 = Date()
        do {
            try ZS.sign(.init(
                appFolder: root,
                p12: input.p12,
                password: input.password,
                profile: input.profileURL,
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
            if e.noSpace { throw outOfSpace("signing", space, input.work, e) }
            if e.reason.contains("p12") || e.reason.contains("private key") {
                throw fail("Certificate didn't open", "The certificate's password doesn't unlock its private key. Remove the certificate and add it again with the right password.",
                           nil, e.description)
            }
            throw fail("Signing failed", e.file.isEmpty ? e.reason : "\(e.reason) File: \(e.file).", "Try Again", e.description)
        }
        let signSeconds = Date().timeIntervalSince(t1)
        log("Signed in \(String(format: "%.1f", signSeconds)) s")

        // 4. Verify.
        report(.verifying)
        let t2 = Date()
        try verify(app: app, expected: expected, profile: input.profile, log: log)
        log("Verified in \(String(format: "%.1f", Date().timeIntervalSince(t2))) s")

        // 5. Zip (STORE) and drop the unpacked copy.
        let info: [String: Any]
        do {
            let data = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
            info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:]
        } catch {
            throw fail("Signature check failed", "The signed app's Info.plist can't be read.", "Try Again", "\(error)")
        }
        if space.virtualZip {
            log("Virtual zip: serving the signed folder, no zip written")
            return Output(
                signed: .folder(root),
                bundleID: info["CFBundleIdentifier"] as? String ?? plan.finalBundleID,
                version: info["CFBundleShortVersionString"] as? String ?? "1.0",
                build: info["CFBundleVersion"] as? String ?? "1",
                name: InstallTitle.fromInfo(info),
                sizeBytes: space.zipped,
                signSeconds: signSeconds,
                notes: notes,
                groupLedger: plan.groupLedger,
                riskyEntitlements: EntitlementPlanner.riskyKept(plan)
            )
        }
        if let free = freeSpace(input.work), free < space.needBeforePackaging {
            throw fail("Not enough space", "Packaging the signed app needs about \(SpacePlan.format(space.needBeforePackaging)) free and \(SpacePlan.format(free)) is free: free up \(SpacePlan.format(space.needBeforePackaging - free)) more.", "Free up space")
        }
        let out = outDir.appendingPathComponent("app.ipa")
        do { try ZS.zip(folder: root, to: out, level: 0) } catch let e as ZSignFailure {
            if e.noSpace { throw outOfSpace("packaging", space, input.work, e) }
            let free = freeSpace(input.work).map { " \(SpacePlan.format($0)) is free." } ?? ""
            throw fail("Couldn't package the app", "Writing the signed app failed. It needs about \(SpacePlan.format(space.needBeforePackaging)) free.\(free)", "Free up space", e.description)
        }
        do { try fm.removeItem(at: root) } catch { log("Couldn't delete the unpacked copy: \(error)") }
        let size: Int64
        do { size = (try fm.attributesOfItem(atPath: out.path)[.size] as? NSNumber)?.int64Value ?? 0 } catch {
            throw fail("Couldn't package the app", "The signed app wasn't written.", "Try Again", "\(error)")
        }
        return Output(
            signed: .zip(out),
            bundleID: info["CFBundleIdentifier"] as? String ?? plan.finalBundleID,
            version: info["CFBundleShortVersionString"] as? String ?? "1.0",
            build: info["CFBundleVersion"] as? String ?? "1",
            name: InstallTitle.fromInfo(info),
            sizeBytes: size,
            signSeconds: signSeconds,
            notes: notes,
            groupLedger: plan.groupLedger,
            riskyEntitlements: EntitlementPlanner.riskyKept(plan)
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

    /// A folder zsign signs as a bundle: .app, .appex and .xpc always; .framework, .xctest and .bundle when their
    /// Info.plist names an executable (a resource-only framework is sealed by its parent). App first.
    struct CodeBundle {
        var dir: URL
        var rel: String              // "/" = the app, else relative to it
        var exe: String?
    }

    static func codeBundles(_ app: URL) -> [CodeBundle] {
        func exe(_ d: URL) -> String? {
            guard let data = try? Data(contentsOf: d.appendingPathComponent("Info.plist")),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
            return info["CFBundleExecutable"] as? String
        }
        let root = app.standardizedFileURL
        var out = [CodeBundle(dir: root, rel: "/", exe: exe(root))]
        for (rel, kind) in FileTree.list(root.path) where kind == .dir {
            let ext = (rel as NSString).pathExtension
            guard ["app", "appex", "xpc", "framework", "xctest", "bundle"].contains(ext) else { continue }
            let u = root.appendingPathComponent(rel, isDirectory: true)
            let x = exe(u)
            guard x != nil || ["app", "appex", "xpc"].contains(ext) else { continue }
            out.append(CodeBundle(dir: u, rel: rel, exe: x))
        }
        return out
    }

    /// B8, B34: signature of every Mach-O, entitlements as planned, embedded profile present, and every bundle's
    /// files on disk match its CodeResources files2 (hash, symlink target, nothing unsealed, nothing missing).
    static func verify(app: URL, expected: [String: [String: Any]], profile: ProvisioningProfile, log: Log) throws {
        let bundles = codeBundles(app)
        var exes: [String: (dir: URL, rel: String)] = [:]
        for b in bundles { if let x = b.exe { exes[b.dir.appendingPathComponent(x).standardizedFileURL.path] = (b.dir, b.rel) } }
        var checked = 0
        for item in FileTree.list(app.path) where item.kind == .file {
            let u = app.appendingPathComponent(item.rel)
            guard ZS.isMachO(u) else { continue }
            let key = u.standardizedFileURL.path
            let bundle = exes[key]
            let rel = item.rel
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
        guard let embedded = try? Data(contentsOf: app.appendingPathComponent("embedded.mobileprovision")), embedded == profile.raw else {
            throw fail("Signature check failed", "The provisioning profile wasn't embedded in the app.", "Try Again")
        }
        var hashes: [String: Data] = [:]
        var sealed = 0
        for b in bundles { sealed += try checkSeal(b, bundles: bundles, hashes: &hashes) }
        log("Verified \(checked) Mach-O files and \(sealed) sealed files in \(bundles.count) bundles")
    }

    /// files2 of one bundle against the disk. Files are hashed once per run (`hashes`), however deeply nested.
    /// zsign seals a nested bundle's files in the parent too, its executable and CodeResources by hash, which binds
    /// the nested code directory. An Apple-style entry with a cdhash covers its folder, which must carry its own seal.
    static func checkSeal(_ b: CodeBundle, bundles: [CodeBundle], hashes: inout [String: Data]) throws -> Int {
        let fm = FileManager.default
        let name = b.rel == "/" ? "the app" : b.rel
        func prefix(_ r: String) -> String { b.rel == "/" ? r : b.rel + "/" + r }
        func bad(_ what: String, _ r: String) -> InstallFailure {
            fail("Signature check failed", "\(what): \(prefix(r)).", "Try Again", "seal of \(name)")
        }
        let crURL = b.dir.appendingPathComponent("_CodeSignature/CodeResources")
        guard let data = try? Data(contentsOf: crURL),
              let cr = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let files2 = cr["files2"] as? [String: Any] else {
            throw fail("Signature check failed", "\(name) has no resource seal (CodeResources).", "Try Again")
        }
        if b.rel == "/", files2["embedded.mobileprovision"] == nil {
            throw fail("Signature check failed", "The embedded profile isn't sealed.", "Try Again")
        }
        let nested = files2.compactMap { k, v in (v as? [String: Any])?["cdhash"] != nil ? k : nil }
        for n in nested where !bundles.contains(where: { $0.dir.standardizedFileURL.path == b.dir.appendingPathComponent(n).standardizedFileURL.path }) {
            throw bad("A nested bundle sealed by cdhash has no seal of its own", n)
        }
        func underNested(_ r: String) -> Bool { nested.contains { r == $0 || r.hasPrefix($0 + "/") } }
        func omitted(_ r: String) -> Bool {
            r == "Info.plist" || r == "PkgInfo" || (r as NSString).lastPathComponent == ".DS_Store" || r.hasSuffix(".lproj/locversion.plist")
        }

        var seen = Set<String>()
        let dirPath = b.dir.standardizedFileURL.path
        for (r, kind) in FileTree.list(dirPath) {
            if kind == .dir { continue }
            if r == b.exe || r == "_CodeSignature/CodeResources" || omitted(r) || underNested(r) { continue }
            seen.insert(r)
            guard let entry = files2[r] else { throw bad("A file isn't covered by the seal", r) }
            let dict = entry as? [String: Any]
            let path = dirPath + "/" + r
            if kind == .link {
                guard let want = dict?["symlink"] as? String else { throw bad("A symlink is sealed as a file", r) }
                let got = try? fm.destinationOfSymbolicLink(atPath: path)
                if got != want { throw bad("A symlink points somewhere other than its seal says", r) }
                continue
            }
            guard kind == .file else { throw bad("Not a file or a symlink", r) }
            if dict?["symlink"] != nil { throw bad("A file is sealed as a symlink", r) }
            guard let want = dict?["hash2"] as? Data else { throw bad("A file is sealed without a SHA-256", r) }
            let got: Data
            if let h = hashes[path] { got = h } else {
                guard let h = ZS.sha256(URL(fileURLWithPath: path)) else { throw bad("A sealed file can't be read", r) }
                hashes[path] = h
                got = h
            }
            if got != want { throw bad("A file doesn't match its seal", r) }
        }
        for (k, v) in files2 where !seen.contains(k) && !underNested(k) {
            if (v as? [String: Any])?["optional"] as? Bool == true { continue }
            throw bad("A sealed file is missing", k)
        }
        return seen.count
    }
}
