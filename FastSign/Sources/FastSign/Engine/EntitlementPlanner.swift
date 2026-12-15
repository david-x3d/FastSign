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
}

enum EntitlementPlanner {
    /// Keys we always set ourselves.
    static let managed: Set<String> = [
        "application-identifier", "com.apple.developer.team-identifier", "keychain-access-groups", "get-task-allow",
        "com.apple.security.application-groups",
    ]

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

    static func plan(app: URL, profile: ProvisioningProfile, options: SignOptions) -> SigningPlan {
        let team = profile.teamID
        let bundles = nestedBundles(app: app)
        let mainInfo = bundles.first?.info ?? [:]
        let originalMain = mainInfo["CFBundleIdentifier"] as? String ?? ""

        // B5: an explicit App ID profile only pins application-identifier.
        // The app keeps its own CFBundleIdentifier, so one such certificate installs any number of apps.
        var finalMain = options.bundleID ?? originalMain
        if options.secondCopy && options.bundleID == nil { finalMain = originalMain + ".copy" }
        var plan = SigningPlan(finalBundleID: finalMain)
        if let explicit = profile.explicitBundleID {
            plan.log.append("Explicit profile (\(explicit)): keeping the bundle ID \(finalMain), application-identifier from the profile.")
        }

        // B6: removals.
        var remove = Set(options.removeExtensions.map { name in
            name.contains("/") ? name : (bundles.first { $0.relativePath.hasSuffix("/" + name) }?.relativePath ?? "PlugIns/" + name)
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

        // App Group mapping, consistent across bundles.
        var appGroupsInOrder: [String] = []
        let originals: [String: [String: Any]] = Dictionary(uniqueKeysWithValues: bundles.map { b in
            (b.relativePath, b.executable.map { Entitlements.parse(ZS.inspectMachO($0).entitlements) } ?? [:])
        })
        for b in bundles {
            for g in originals[b.relativePath]?["com.apple.security.application-groups"] as? [String] ?? [] where !appGroupsInOrder.contains(g) {
                appGroupsInOrder.append(g)
            }
        }
        let profileGroups = profile.appGroups.filter { $0 != "*" }
        let wildcardGroups = profile.appGroups.contains { $0.hasSuffix("*") }
        for (i, g) in appGroupsInOrder.enumerated() {
            if profile.appGroups.contains(where: { Entitlements.matches(pattern: $0, value: g) }) {
                plan.groupMap[g] = g
            } else if i < profileGroups.count, !wildcardGroups {
                plan.groupMap[g] = profileGroups[i]
                plan.log.append("App Group \(g) -> \(profileGroups[i]).")
            } else {
                plan.log.append("Dropped App Group \(g): the profile has no group left for it.")
            }
        }

        for b in bundles where !remove.contains(where: { b.relativePath == $0 || b.relativePath.hasPrefix($0 + "/") }) {
            let original = b.info["CFBundleIdentifier"] as? String ?? ""
            var final = original
            if b.relativePath == "/" {
                final = finalMain
            } else if original.hasPrefix(originalMain) {
                final = finalMain + original.dropFirst(originalMain.count)
            }
            let ents = entitlements(for: final, original: originals[b.relativePath] ?? [:], profile: profile,
                                    groupMap: plan.groupMap, log: &plan.log, label: b.relativePath)
            plan.bundles.append(.init(relativePath: b.relativePath, originalID: original, finalID: final, entitlements: ents))
        }
        _ = team
        return plan
    }

    /// B3: entitlements for one bundle.
    static func entitlements(for bundleID: String, original: [String: Any], profile: ProvisioningProfile,
                             groupMap: [String: String], log: inout [String], label: String) -> [String: Any] {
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
            guard let granted = p[k] else {
                log.append("\(label): dropped \(k) (not in the profile).")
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

    /// Rewrites Info.plist string values that name an original App Group (apps often read their group from there).
    static func rewriteGroupStrings(app: URL, map: [String: String]) {
        let changes = map.filter { $0.key != $0.value }
        guard !changes.isEmpty else { return }
        for b in nestedBundles(app: app) {
            let dir = b.relativePath == "/" ? app : app.appendingPathComponent(b.relativePath)
            let url = dir.appendingPathComponent("Info.plist")
            guard let d = try? Data(contentsOf: url),
                  var fmt = Optional(PropertyListSerialization.PropertyListFormat.xml),
                  let obj = try? PropertyListSerialization.propertyList(from: d, options: [.mutableContainersAndLeaves], format: &fmt) else { continue }
            var changed = false
            func walk(_ o: Any) -> Any {
                if let s = o as? String, let m = changes[s] { changed = true; return m }
                if let dict = o as? [String: Any] { return dict.mapValues(walk) }
                if let arr = o as? [Any] { return arr.map(walk) }
                return o
            }
            let out = walk(obj)
            if changed, let data = try? PropertyListSerialization.data(fromPropertyList: out, format: fmt, options: 0) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
