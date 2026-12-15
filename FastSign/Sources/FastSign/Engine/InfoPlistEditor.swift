import Foundation

/// Every Info.plist change made before signing. One step, `apply`, that takes the user's SignOptions and
/// the signing plan; Customise adds its edits there and nowhere else.
///
/// Files are read and written with Foundation's PropertyListSerialization in their own format (binary stays binary,
/// XML stays XML), atomically, and any failure throws with the file named. zsign's plist writer is never used: it
/// turned emoji into CESU-8, shifted dates by 8 hours and overwrote CFBundleName (SIGNING-SAFETY-AUDIT.md 2.6).
enum InfoPlistEditor {
    struct Failure: Error, CustomStringConvertible {
        var file: String                 // relative to the app ("Info.plist", "PlugIns/X.appex/Info.plist")
        var reason: String
        var description: String { "\(reason) (\(file))" }
    }

    /// Keys whose string value names a bundle ID of this app, rewritten by prefix when the main bundle ID changes
    ///. They can sit anywhere in the plist (WKAppBundleIdentifier lives under NSExtension.NSExtensionAttributes).
    static let bundleIDReferenceKeys: Set<String> = [
        "WKAppBundleIdentifier",          // Watch extension -> its Watch app
        "WKCompanionAppBundleIdentifier", // Watch app -> the iPhone app
        "EXExtensionPointIdentifier",     // ExtensionKit: points the app defines are "<app ID>.<name>"
        "BGTaskSchedulerPermittedIdentifiers", // iOS refuses task IDs not prefixed by the running bundle ID (H-dev4)
    ]
    // NSExtensionFileProviderDocumentGroup holds an App Group ID, so plan.groupMap covers it.

    /// Applies everything the options and plan ask for. Returns one log line per change.
    /// - plan.bundles: each kept .app/.appex gets its final CFBundleIdentifier (and the B15 references rewritten).
    /// - plan.groupMap: App Group IDs in any string value are mapped onto the profile's groups.
    /// - options.displayName: the main app's CFBundleDisplayName (CFBundleName is left alone).
    /// - checkScheme: our private URL scheme on the main app, so the install can be seen landing.
    /// - icon: a CustomIcon folder of loose PNGs, copied into the app and named by CFBundleIcons.
    /// Always, in every kept bundle: UISupportedDevices removed, AppIdentifierPrefix set to the signing team.
    /// Customise on the main app: version, file sharing, ProMotion, Game Mode, Liquid Glass off,
    /// URL schemes, and the display name in every localisation.
    /// - selfUpdate: FastSign signing itself: SelfUpdate.rewriteInfo on the main app, after everything else.
    @discardableResult
    static func apply(app: URL, options: SignOptions, plan: SigningPlan, checkScheme: String?, icon: URL? = nil,
                      selfUpdate: SelfUpdate.Target? = nil) throws -> [String] {
        var log: [String] = []
        let newVersion = options.version?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let mainVersion = newVersion == nil ? nil
            : (try? readDict(app.appendingPathComponent("Info.plist")))?["CFBundleShortVersionString"] as? String
        let main = plan.bundles.first { $0.relativePath == "/" }
        let originalMain = main?.originalID ?? ""
        let finalMain = main?.finalID ?? plan.finalBundleID
        let idChanged = !originalMain.isEmpty && originalMain != finalMain
        let groups = plan.groupMap.filter { $0.key != $0.value }

        func renamed(_ s: String) -> String? {
            guard idChanged else { return nil }
            if s == originalMain { return finalMain }
            if s.hasPrefix(originalMain + ".") { return finalMain + s.dropFirst(originalMain.count) }
            return nil
        }

        // Rewrites B15 references and App Group strings anywhere in the tree.
        func rewrite(_ o: Any, key: String?, rel: String) -> Any {
            if let s = o as? String {
                if let key, bundleIDReferenceKeys.contains(key), let r = renamed(s) {
                    log.append("\(rel): \(key) \(s) -> \(r)")
                    return r
                }
                if let g = groups[s] {
                    log.append("\(rel): App Group \(s) -> \(g)")
                    return g
                }
                return s
            }
            if let d = o as? [String: Any] {
                var out: [String: Any] = [:]
                for (k, v) in d { out[k] = rewrite(v, key: k, rel: rel) }
                return out
            }
            if let a = o as? [Any] { return a.map { rewrite($0, key: key, rel: rel) } }
            return o
        }

        for b in plan.bundles {
            let rel = b.relativePath == "/" ? "Info.plist" : b.relativePath + "/Info.plist"
            let url = b.relativePath == "/" ? app.appendingPathComponent("Info.plist")
                : app.appendingPathComponent(b.relativePath).appendingPathComponent("Info.plist")
            try edit(url, file: rel) { info in
                let before = NSDictionary(dictionary: info)
                info = rewrite(info, key: nil, rel: rel) as? [String: Any] ?? info
                if (info["CFBundleIdentifier"] as? String) != b.finalID, !b.finalID.isEmpty {
                    log.append("\(rel): CFBundleIdentifier \(info["CFBundleIdentifier"] as? String ?? "none") -> \(b.finalID)")
                    info["CFBundleIdentifier"] = b.finalID
                }
                // I5: decrypted IPAs often carry the dumping device's model list and refuse every other model.
                if info.removeValue(forKey: "UISupportedDevices") != nil { log.append("\(rel): removed UISupportedDevices") }
                // B6: Info.plist's own copy of the team prefix ("ABCDE12345."), read by apps that build keychain groups.
                if !plan.teamID.isEmpty, let p = info["AppIdentifierPrefix"] as? String, p != plan.teamID + "." {
                    info["AppIdentifierPrefix"] = plan.teamID + "."
                    log.append("\(rel): AppIdentifierPrefix \(p) -> \(plan.teamID).")
                }
                // An extension's version must match its app's, so it follows the main version when it matched it.
                if let newVersion, let old = info["CFBundleShortVersionString"] as? String, old != newVersion,
                   b.relativePath == "/" || old == mainVersion {
                    info["CFBundleShortVersionString"] = newVersion
                    log.append("\(rel): CFBundleShortVersionString \(old) -> \(newVersion)")
                }
                if b.relativePath == "/" {
                    // A16: an empty display name leaves the Home Screen label blank; iOS falls back to CFBundleName.
                    if let dn = info["CFBundleDisplayName"] as? String, dn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        log.append("\(rel): removed the empty CFBundleDisplayName")
                        info.removeValue(forKey: "CFBundleDisplayName")
                    }
                    customise(&info, options: options, rel: rel, log: &log)
                    if let icon { try setIcon(&info, folder: icon, app: app, rel: rel, log: &log) }
                    if let name = options.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                       (info["CFBundleDisplayName"] as? String) != name {
                        log.append("\(rel): CFBundleDisplayName \(info["CFBundleDisplayName"] as? String ?? "none") -> \(name)")
                        info["CFBundleDisplayName"] = name
                    }
                    if let selfUpdate {
                        log += SelfUpdate.rewriteInfo(&info, target: selfUpdate, originalID: originalMain, rel: rel)
                    }
                    if let checkScheme {
                        var types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
                        types.append(["CFBundleURLName": "dev.fastsign.check", "CFBundleURLSchemes": [checkScheme]])
                        info["CFBundleURLTypes"] = types
                    }
                }
                return !before.isEqual(to: info)
            }
        }

        // I8: the localised names, or a rename never shows on a non-English phone.
        if let name = options.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            log += try LocalizedNames.rename(app: app, to: name)
        }

        // ExtensionKit point definitions (Extensions/*.appexpt) carry the app's ID in EXExtensionPointIdentifier too.
        if idChanged, let e = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil) {
            for case let u as URL in e where u.pathExtension == "appexpt" {
                let url = u.appendingPathComponent("Info.plist")
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                let rel = relative(url, to: app)
                try edit(url, file: rel) { info in
                    let before = NSDictionary(dictionary: info)
                    info = rewrite(info, key: nil, rel: rel) as? [String: Any] ?? info
                    return !before.isEqual(to: info)
                }
            }
        }
        return log
    }

    /// The main app's Customise switches. Off means untouched, never "set to false".
    static func customise(_ info: inout [String: Any], options: SignOptions, rel: String, log: inout [String]) {
        func set(_ key: String, _ on: Bool) {
            guard on, info[key] as? Bool != true else { return }
            info[key] = true
            log.append("\(rel): \(key) = true")
        }
        set("UIFileSharingEnabled", options.fileSharing)
        set("UISupportsDocumentBrowser", options.fileSharing)
        set("CADisableMinimumFrameDurationOnPhone", options.proMotion)
        set("GCSupportsGameMode", options.gameMode)
        set("UIDesignRequiresCompatibility", options.liquidGlassOff)
        if !options.keepURLSchemes, info.removeValue(forKey: "CFBundleURLTypes") != nil {
            log.append("\(rel): removed CFBundleURLTypes (the copy's links stay with the original)")
        }
    }

    /// F21: the picked icon as loose PNGs at the app's root, named by CFBundleIcons and CFBundleIcons~ipad. The
    /// primary icon's CFBundleIconName goes, or iOS keeps reading the asset catalogue's icon.
    static func setIcon(_ info: inout [String: Any], folder: URL, app: URL, rel: String, log: inout [String]) throws {
        let fm = FileManager.default
        for f in CustomIcon.files {
            let src = folder.appendingPathComponent(f.name), dst = app.appendingPathComponent(f.name)
            guard fm.fileExists(atPath: src.path) else { throw Failure(file: f.name, reason: "The new icon is missing a size") }
            do {
                if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                try fm.copyItem(at: src, to: dst)
            } catch {
                throw Failure(file: f.name, reason: "Couldn't copy the new icon into the app (storage full?)")
            }
        }
        for (key, names) in [("CFBundleIcons", CustomIcon.phoneNames), ("CFBundleIcons~ipad", CustomIcon.padNames)] {
            var icons = info[key] as? [String: Any] ?? [:]
            var primary = icons["CFBundlePrimaryIcon"] as? [String: Any] ?? [:]
            primary["CFBundleIconFiles"] = names
            primary.removeValue(forKey: "CFBundleIconName")
            icons["CFBundlePrimaryIcon"] = primary
            info[key] = icons
        }
        info["CFBundleIconFiles"] = CustomIcon.phoneNames
        info.removeValue(forKey: "CFBundleIconFile")
        info.removeValue(forKey: "CFBundleIconName")
        log.append("\(rel): icon -> \(CustomIcon.files.map(\.name).joined(separator: ", "))")
    }

    static func readDict(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:]
    }

    /// Reads one plist, lets `body` change it, and writes it back in the same format when `body` returns true.
    static func edit(_ url: URL, file: String, _ body: (inout [String: Any]) throws -> Bool) throws {
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw Failure(file: file, reason: "Couldn't read the Info.plist")
        }
        var format = PropertyListSerialization.PropertyListFormat.xml
        let obj: Any
        do { obj = try PropertyListSerialization.propertyList(from: data, options: [], format: &format) } catch {
            throw Failure(file: file, reason: "The Info.plist isn't a valid property list")
        }
        guard var dict = obj as? [String: Any] else {
            throw Failure(file: file, reason: "The Info.plist isn't a dictionary")
        }
        guard try body(&dict) else { return }
        let out: Data
        do { out = try PropertyListSerialization.data(fromPropertyList: dict, format: format, options: 0) } catch {
            throw Failure(file: file, reason: "Couldn't encode the changed Info.plist")
        }
        do { try out.write(to: url, options: .atomic) } catch {
            throw Failure(file: file, reason: "Couldn't write the Info.plist (storage full?)")
        }
    }

    static func relative(_ url: URL, to app: URL) -> String {
        let base = app.standardizedFileURL.path + "/"
        let p = url.standardizedFileURL.path
        return p.hasPrefix(base) ? String(p.dropFirst(base.count)) : url.lastPathComponent
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
