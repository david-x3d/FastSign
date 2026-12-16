import Foundation

/// What signing does to each bundle: final bundle IDs, entitlements, App Group mapping and removals. Works for
/// wildcard and explicit App ID profiles.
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
    /// The ledger with this app's groups recorded, for the caller to save.
    var groupLedger = AppGroupLedger()
    /// Bundle IDs this app shares an App Group container with because the profile ran out.
    var sharesGroupsWith: [String] = []
}

enum EntitlementPlanner {
    /// Keys we always set ourselves.
    static let managed: Set<String> = [
        "application-identifier", "com.apple.developer.team-identifier", "keychain-access-groups", "get-task-allow",
        "com.apple.security.application-groups",
    ]

    /// Entitlements iOS has refused to install with when the profile doesn't grant them, with where we saw it.
    /// Any key the profile lacks is dropped anyway; these are named in the log, and one the profile does grant is
    /// kept but flagged (`riskyKept`) so a refusal can point at it. Grow this list from installd logs.
    static let installBlocklist: [String: String] = [
        "com.apple.developer.media-device-discovery-extension": "Feather #481",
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
        var found: [NestedBundle] = []
        func add(_ dir: URL, rel: String) {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("Info.plist")),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
            else { return }
            let exe = (info["CFBundleExecutable"] as? String).map { dir.appendingPathComponent($0) }
            found.append(NestedBundle(relativePath: rel, info: info, executable: exe))
        }
        add(app, rel: "/")
        if let walk = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isDirectoryKey]) {
            for case let url as URL in walk where url.pathExtension == "appex" || url.pathExtension == "app" {
                add(url, rel: InfoPlistEditor.relative(url, to: app))
            }
        }
        return found
    }

    static func plan(app: URL, profile: ProvisioningProfile, options: SignOptions,
                     ledger: AppGroupLedger = AppGroupLedger()) -> SigningPlan {
        let team = profile.teamID
        let bundles = nestedBundles(app: app)
        let mainInfo = bundles.first?.info ?? [:]
        let originalMain = mainInfo["CFBundleIdentifier"] as? String ?? ""

        // An explicit App ID profile only pins application-identifier. The app keeps its own CFBundleIdentifier, so
        // one such certificate installs any number of apps.
        var finalMain = options.bundleID ?? originalMain
        if options.secondCopy && options.bundleID == nil { finalMain = originalMain + ".copy" }
        var plan = SigningPlan(finalBundleID: finalMain)
        plan.teamID = team
        if let explicit = profile.explicitBundleID {
            plan.log.append("Explicit profile (\(explicit)): keeping the bundle ID \(finalMain), application-identifier from the profile.")
        }

        // Removals, named by path, folder name ("Share.appex"), the feed's name ("Share") or bundle ID.
        var remove = Set(options.removeExtensions.map { name in
            if name.contains("/") { return name }
            let hit = bundles.first { bundle in
                bundle.relativePath != "/" && (bundle.relativePath.hasSuffix("/" + name)
                    || ((bundle.relativePath as NSString).lastPathComponent as NSString).deletingPathExtension == name
                    || (bundle.info["CFBundleIdentifier"] as? String) == name)
            }
            return hit?.relativePath ?? "PlugIns/" + name
        })
        for bundle in bundles where bundle.relativePath != "/" {
            let rel = bundle.relativePath
            let top = rel.split(separator: "/").first.map(String.init) ?? ""
            let removedWhole = ["AppClips", "Watch", "com.apple.WatchPlaceholder"].contains(top)
            if removedWhole || rel.contains("_WatchKitStub") {
                remove.insert(removedWhole ? top : rel)
                continue
            }
            if bundle.isExtension {
                if !profile.isWildcard {
                    remove.insert(rel)
                    continue
                }
                let point = ((bundle.info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String)
                    ?? ((bundle.info["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String) ?? ""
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

        // App Groups: one mapping for every bundle, allocated per final bundle ID from the ledger.
        let kept = bundles.filter { bundle in
            !remove.contains { bundle.relativePath == $0 || bundle.relativePath.hasPrefix($0 + "/") }
        }
        let originals: [String: [String: Any]] = Dictionary(uniqueKeysWithValues: bundles.map { bundle in
            (bundle.relativePath, bundle.executable.map { Entitlements.parse(ZS.inspectMachO($0).entitlements) } ?? [:])
        })
        var appGroups: [String] = []
        for bundle in kept {
            for group in originals[bundle.relativePath]?["com.apple.security.application-groups"] as? [String] ?? []
            where !appGroups.contains(group) {
                appGroups.append(group)
            }
        }
        plan.groupLedger = ledger
        if !appGroups.isEmpty {
            let allocation = plan.groupLedger.allocate(appGroups: appGroups, profileGroups: profile.appGroups.filter { $0 != "*" },
                                                       team: team, finalID: finalMain, originalID: originalMain)
            plan.groupMap = allocation.map
            plan.sharesGroupsWith = allocation.sharesWith
            plan.log += allocation.log
        }

        for bundle in kept {
            let original = bundle.info["CFBundleIdentifier"] as? String ?? ""
            var final = original
            if bundle.relativePath == "/" {
                final = finalMain
            } else if !originalMain.isEmpty, original.hasPrefix(originalMain + ".") {
                final = finalMain + original.dropFirst(originalMain.count)
            }
            let granted = entitlements(for: final, original: originals[bundle.relativePath] ?? [:], profile: profile,
                                       groupMap: plan.groupMap, log: &plan.log, label: bundle.relativePath,
                                       notifications: options.notifications)
            plan.bundles.append(.init(relativePath: bundle.relativePath, originalID: original, finalID: final,
                                      entitlements: granted))
        }
        return plan
    }

    /// The entitlements one bundle is signed with: FastSign's own keys, then the app's, filtered by the profile.
    static func entitlements(for bundleID: String, original: [String: Any], profile: ProvisioningProfile,
                             groupMap: [String: String], log: inout [String], label: String,
                             notifications: Bool = true) -> [String: Any] {
        let team = profile.teamID
        let profileGrants = profile.entitlements
        var result: [String: Any] = [:]
        result["application-identifier"] = profile.isWildcard ? "\(team).\(bundleID)" : profile.applicationIdentifier
        result["com.apple.developer.team-identifier"] = team
        if let getTaskAllow = profileGrants["get-task-allow"] as? Bool { result["get-task-allow"] = getTaskAllow }

        // Keychain: own group first, then the app's groups with the team prefix rewritten, never TEAM.*.
        let allowedKeychain = profileGrants["keychain-access-groups"] as? [String] ?? ["\(team).*"]
        var keychain = ["\(team).\(bundleID)"]
        for group in original["keychain-access-groups"] as? [String] ?? [] {
            var rewritten = group
            if let dot = group.firstIndex(of: "."), group[..<dot].count == 10 { rewritten = team + group[dot...] }
            if rewritten.contains("*") { continue }
            if !keychain.contains(rewritten) { keychain.append(rewritten) }
        }
        var keychainAllowed = keychain.filter { group in
            allowedKeychain.contains { Entitlements.matches(pattern: $0, value: group) }
        }
        // Explicit profile without TEAM.*: the app's own keychain group is the pinned application-identifier.
        if keychainAllowed.isEmpty, !profile.isWildcard { keychainAllowed = [profile.applicationIdentifier] }
        result["keychain-access-groups"] = keychainAllowed

        let groups = (original["com.apple.security.application-groups"] as? [String] ?? []).compactMap { groupMap[$0] }
        if !groups.isEmpty {
            result["com.apple.security.application-groups"] = Array(NSOrderedSet(array: groups)) as? [String] ?? groups
        }

        for (key, value) in original where !managed.contains(key) {
            if key == "aps-environment", !notifications {
                log.append("\(label): dropped aps-environment (notifications off).")
                continue
            }
            guard let granted = profileGrants[key] else {
                if let seen = installBlocklist[key] {
                    log.append("\(label): removed \(key): the profile doesn't grant it and iOS refuses the install with it (seen in \(seen)).")
                } else {
                    log.append("\(label): dropped \(key) (not in the profile).")
                }
                continue
            }
            switch (value, granted) {
            case (_, let grantedValue as String):
                result[key] = grantedValue                       // e.g. aps-environment: the profile decides
            case (let wanted as [String], let grantedValues as [String]):
                let kept = wanted.filter { item in grantedValues.contains { Entitlements.matches(pattern: $0, value: item) } }
                if kept.isEmpty { log.append("\(label): dropped \(key) (values not in the profile).") } else { result[key] = kept }
            case (let wanted as Bool, let grantedFlag as Bool):
                if grantedFlag || !wanted { result[key] = wanted } else { log.append("\(label): dropped \(key) (profile says false).") }
            case (_, let grantedValues as [String]) where grantedValues.contains("*"):
                result[key] = value
            default:
                result[key] = granted
            }
        }
        return result
    }
}
