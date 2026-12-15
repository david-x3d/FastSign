import Foundation

/// Per-bundle entitlements. Works for wildcard and explicit App ID profiles.
struct SigningPlan {
    struct BundlePlan {
        var relativePath: String          // "/" = the app, else "PlugIns/X.appex"
        var originalID: String
        var finalID: String
        var entitlements: [String: Any]
    }

    var bundles: [BundlePlan] = []
    var remove: [String] = []             // nested bundles to delete
    var groupMap: [String: String] = [:]  // app's group -> profile's group
    var finalBundleID: String
    var log: [String] = []
    /// The signing team, for Info.plist's AppIdentifierPrefix. Empty in hand-built test plans.
    var teamID = ""
    /// I2: the ledger with this app's groups recorded, for the caller to save.
    var groupLedger = AppGroupLedger()
    /// I2: bundle IDs this app shares an App Group container with because the profile ran out.
    var sharesGroupsWith: [String] = []
}

enum EntitlementPlanner {
    /// Keys we always set ourselves.
    static let managed: Set<String> = [
        "application-identifier", "com.apple.developer.team-identifier", "keychain-access-groups", "get-task-allow",
        "com.apple.security.application-groups",
    ]

    /// A14: entitlements iOS has refused to install with when the profile doesn't grant them, with where we saw it.
    /// Any key the profile lacks is dropped anyway; these are named in the log, and one the profile does grant is
    /// kept but flagged (`riskyKept`) so a refusal can point at it. Grow this list from installd logs.
    static let installBlocklist: [String: String] = [
        "com.apple.developer.media-device-discovery-extension": "F#481",
    ]

    /// Blocklisted keys that survived into the plan because the profile grants them.
    static func riskyKept(_ plan: SigningPlan) -> [String] {
        Array(Set(plan.bundles.flatMap { $0.entitlements.keys.filter { installBlocklist[$0] != nil } })).sorted()
    }

    /// Extension points that can't work without entitlements a profile may lack.
    static let needs: [String: String] = [
        "com.apple.networkextension.packet-tunnel": "com.apple.developer.networking.networkextension",
        "com.apple.networkextension.app-proxy": "com.apple.developer.networking.networkextension",
        "com.apple.networkextension.dns-proxy": "com.apple.developer.networking.networkextension",
        "com.apple.networkextension.filter-data": "com.apple.developer.networking.networkextension",
        "com.apple.networkextension.filter-control": "com.apple.developer.networking.networkextension",
        "com.apple.fileprovider-nonui": "com.apple.security.application-groups",
        "com.apple.fileprovider-actionsui": "com.apple.security.application-groups",
    ]

    struct NestedBundle {
        var relativePath: String
        var info: [String: Any]
        var executable: URL?
        var isExtension: Bool { relativePath.hasSuffix(".appex") }
    }

    /// Lists .app/.appex bundles (not frameworks) under the app, deepest last.
    static func nestedBundles(app: URL) -> [NestedBundle] {
        var out: [NestedBundle] = []
        let base = app.standardizedFileURL.path + "/"
        func add(_ dir: URL, rel: String) {
            guard let d = try? Data(contentsOf: dir.appendingPathComponent("Info.plist")),
                  let info = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] else { return }
            let exe = (info["CFBundleExecutable"] as? String).map { dir.appendingPathComponent($0) }
            out.append(NestedBundle(relativePath: rel, info: info, executable: exe))
        }
        add(app, rel: "/")
        if let e = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isDirectoryKey]) {
            for case let u as URL in e where u.pathExtension == "appex" || u.pathExtension == "app" {
                let p = u.standardizedFileURL.path
                add(u, rel: p.hasPrefix(base) ? String(p.dropFirst(base.count)) : u.lastPathComponent)
            }
        }
        return out
    }

    static func plan(app: URL, profile: ProvisioningProfile, options: SignOptions,
                     ledger: AppGroupLedger = AppGroupLedger()) -> SigningPlan {
        let team = profile.teamID
        let bundles = nestedBundles(app: app)
        let mainInfo = bundles.first?.info ?? [:]
        let originalMain = mainInfo["CFBundleIdentifier"] as? String ?? ""

        // B5: an explicit App ID profile only pins application-identifier.
        // The app keeps its own CFBundleIdentifier, so one such certificate installs any number of apps.
        var finalMain = options.bundleID ?? originalMain
        if options.secondCopy && options.bundleID == nil { finalMain = originalMain + ".copy" }
        var plan = SigningPlan(finalBundleID: finalMain)
        plan.teamID = team
        if let explicit = profile.explicitBundleID {
            plan.log.append("Explicit profile (\(explicit)): keeping the bundle ID \(finalMain), application-identifier from the profile.")
        }

        // B6: removals.
        // By path, folder name ("Share.appex"), the feed's name ("Share") or bundle ID (F21 lists the feed's names).
        var remove = Set(options.removeExtensions.map { name in
            if name.contains("/") { return name }
            let hit = bundles.first { b in
                b.relativePath != "/" && (b.relativePath.hasSuffix("/" + name)
                    || ((b.relativePath as NSString).lastPathComponent as NSString).deletingPathExtension == name
                    || (b.info["CFBundleIdentifier"] as? String) == name)
            }
            return hit?.relativePath ?? "PlugIns/" + name
        })
        for b in bundles where b.relativePath != "/" {
            let rel = b.relativePath
            let top = rel.split(separator: "/").first.map(String.init) ?? ""
            if top == "AppClips" || top == "Watch" || rel.contains("_WatchKitStub") || top == "com.apple.WatchPlaceholder" {
                remove.insert(top == "Watch" || top == "AppClips" || top == "com.apple.WatchPlaceholder" ? top : rel)
                continue
            }
            if b.isExtension {
                if !profile.isWildcard {
                    remove.insert(rel)
                    continue
                }
                let point = ((b.info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String)
                    ?? ((b.info["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String) ?? ""
                if let key = needs[point], profile.entitlements[key] == nil {
                    remove.insert(rel)
                    plan.log.append("Removed \(rel): needs \(key), which the profile doesn't grant.")
                }
            }
        }
        if !profile.isWildcard && bundles.contains(where: { $0.isExtension }) {
            plan.log.append("Removed extensions: an explicit App ID profile covers one bundle ID only.")
        }
        plan.remove = remove.sorted()

        // App Groups: one mapping for every bundle, allocated per final bundle ID from the ledger, so two
        // apps (or an app and its copy) never share a container by accident.
        var appGroups: [String] = []
        let originals: [String: [String: Any]] = Dictionary(uniqueKeysWithValues: bundles.map { b in
            (b.relativePath, b.executable.map { Entitlements.parse(ZS.inspectMachO($0).entitlements) } ?? [:])
        })
        for b in bundles where !remove.contains(where: { b.relativePath == $0 || b.relativePath.hasPrefix($0 + "/") }) {
            for g in originals[b.relativePath]?["com.apple.security.application-groups"] as? [String] ?? [] where !appGroups.contains(g) {
                appGroups.append(g)
            }
        }
        plan.groupLedger = ledger
        if !appGroups.isEmpty {
            let a = plan.groupLedger.allocate(appGroups: appGroups, profileGroups: profile.appGroups.filter { $0 != "*" },
                                              team: team, finalID: finalMain, originalID: originalMain)
            plan.groupMap = a.map
            plan.sharesGroupsWith = a.sharesWith
            plan.log += a.log
        }

        for b in bundles where !remove.contains(where: { b.relativePath == $0 || b.relativePath.hasPrefix($0 + "/") }) {
            let original = b.info["CFBundleIdentifier"] as? String ?? ""
            var final = original
            if b.relativePath == "/" {
                final = finalMain
            } else if !originalMain.isEmpty, original.hasPrefix(originalMain + ".") {
                final = finalMain + original.dropFirst(originalMain.count)
            }
            let ents = entitlements(for: final, original: originals[b.relativePath] ?? [:], profile: profile,
                                    groupMap: plan.groupMap, log: &plan.log, label: b.relativePath,
                                    notifications: options.notifications)
            plan.bundles.append(.init(relativePath: b.relativePath, originalID: original, finalID: final, entitlements: ents))
        }
        _ = team
        return plan
    }

    /// B3: entitlements for one bundle.
    static func entitlements(for bundleID: String, original: [String: Any], profile: ProvisioningProfile,
                             groupMap: [String: String], log: inout [String], label: String,
                             notifications: Bool = true) -> [String: Any] {
        let team = profile.teamID
        let p = profile.entitlements
        var e: [String: Any] = [:]
        e["application-identifier"] = profile.isWildcard ? "\(team).\(bundleID)" : profile.applicationIdentifier
        e["com.apple.developer.team-identifier"] = team
        if let gta = p["get-task-allow"] as? Bool { e["get-task-allow"] = gta }

        // Keychain: own group first, then the app's groups with the team prefix rewritten (F#575: never TEAM.*).
        let allowedKC = p["keychain-access-groups"] as? [String] ?? ["\(team).*"]
        var kc = ["\(team).\(bundleID)"]
        for g in original["keychain-access-groups"] as? [String] ?? [] {
            var rewritten = g
            if let dot = g.firstIndex(of: "."), g[..<dot].count == 10 { rewritten = team + g[dot...] }
            if rewritten.contains("*") { continue }
            if !kc.contains(rewritten) { kc.append(rewritten) }
        }
        var kcAllowed = kc.filter { g in allowedKC.contains { Entitlements.matches(pattern: $0, value: g) } }
        // Explicit profile without TEAM.*: the app's own keychain group is the pinned application-identifier.
        if kcAllowed.isEmpty, !profile.isWildcard { kcAllowed = [profile.applicationIdentifier] }
        e["keychain-access-groups"] = kcAllowed

        let groups = (original["com.apple.security.application-groups"] as? [String] ?? []).compactMap { groupMap[$0] }
        if !groups.isEmpty { e["com.apple.security.application-groups"] = Array(NSOrderedSet(array: groups)) as? [String] ?? groups }

        for (k, v) in original where !managed.contains(k) {
            if k == "aps-environment", !notifications {
                log.append("\(label): dropped aps-environment (notifications off).")
                continue
            }
            guard let granted = p[k] else {
                if let seen = installBlocklist[k] {
                    log.append("\(label): removed \(k): the profile doesn't grant it and iOS refuses the install with it (A14, \(seen)).")
                } else {
                    log.append("\(label): dropped \(k) (not in the profile).")
                }
                continue
            }
            switch (v, granted) {
            case (_, let g as String):
                e[k] = g                                         // e.g. aps-environment: the profile decides
            case (let a as [String], let g as [String]):
                let kept = a.filter { item in g.contains { Entitlements.matches(pattern: $0, value: item) } }
                if kept.isEmpty { log.append("\(label): dropped \(k) (values not in the profile).") } else { e[k] = kept }
            case (let a as Bool, let g as Bool):
                if g || !a { e[k] = a } else { log.append("\(label): dropped \(k) (profile says false).") }
            case (_, let g as [String]) where g.contains("*"):
                e[k] = v
            default:
                e[k] = granted
            }
        }
        return e
    }
}
