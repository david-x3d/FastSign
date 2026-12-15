import Foundation

/// B26: what to do when the app's own code is decrypted but an extension (appex, Watch app, App Clip) is still
/// encrypted from the App Store. Three of the 16 tweaked corpus IPAs look like this (Discord, Instagram, Spotify).
///
/// Shipped policy: `.removeEncryptedExtensions`. Feather and ESign (upstream zsign only logs
/// the encryption) sign such apps and they install; the encrypted extension just can't run. FastSign removes it
/// instead, signs the rest and says so in one line on the done screen. Encrypted code in the app itself (main
/// executable, frameworks, loose dylibs) always refuses. `current` is the single switch point: preflight
/// (LiveEngine) and the pipeline (SignPipeline) both ask `decide`, and the copy for both policies lives here.
///
/// The feed's `encrypted` fact covers the main binary only, so feed data still
/// blocks before download when it is true and an encrypted extension shows up only after download.
enum EncryptedPolicy: Sendable {
    /// Any encrypted binary refuses the whole app (the behaviour before B26).
    case refuseApp
    /// Remove each encrypted extension, sign the rest and say which extension won't work. Encrypted code in the
    /// app itself still refuses the app. Device proof DP8.
    case removeEncryptedExtensions

    static let current: EncryptedPolicy = .removeEncryptedExtensions

    enum Decision: Equatable, Sendable {
        case fine
        case refuse(title: String, reason: String, action: String, preflight: String)
        /// Remove these bundles (relative to the app) before signing; `note` is said to the user.
        case remove(bundles: [String], names: [String], note: String, preflight: String)
    }

    /// The bundle to remove for an encrypted file, or nil when the file belongs to the app itself.
    /// "PlugIns/X.appex/X" -> "PlugIns/X.appex"; "Watch/W.app/..." -> "Watch"; "AppClips/C.app/C" -> "AppClips/C.app".
    static func extensionBundle(of path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let first = parts.first else { return nil }
        if first == "Watch" || first == "com.apple.WatchPlaceholder" { return first }
        if first == "AppClips", parts.count >= 2 { return parts[0] + "/" + parts[1] }
        if let i = parts.firstIndex(where: { $0.hasSuffix(".appex") }) { return parts[0...i].joined(separator: "/") }
        return nil
    }

    // MARK: Names people know

    /// What people call an extension: an optional word plus a noun ("share" + "extension", nil + "widget").
    struct Label: Hashable, Sendable {
        var what: String?
        var noun: String
    }

    /// From the extension point when known (the pipeline reads it from the bundle's Info.plist), else a guess from
    /// the folder name (preflight only has paths). Every corpus extension gets the same label both ways.
    static func label(of bundle: String, point: String? = nil) -> Label {
        let last = (bundle as NSString).lastPathComponent
        if last == "Watch" || last == "com.apple.WatchPlaceholder" { return Label(what: nil, noun: "Apple Watch app") }
        if bundle.hasPrefix("AppClips/") { return Label(what: nil, noun: "App Clip") }
        if let point, let l = label(point: point) { return l }
        let name = (last as NSString).deletingPathExtension
        let lower = name.lowercased()
        let guesses: [(String, Label)] = [
            ("widget", Label(what: nil, noun: "widget")),
            ("notification", Label(what: "notification", noun: "extension")),
            ("share", Label(what: "share", noun: "extension")),
            ("intent", Label(what: "Siri", noun: "extension")),
            ("siri", Label(what: "Siri", noun: "extension")),
            ("broadcast", Label(what: "screen sharing", noun: "extension")),
            ("keyboard", Label(what: nil, noun: "keyboard")),
            ("imessage", Label(what: nil, noun: "iMessage app")),
            ("sticker", Label(what: nil, noun: "iMessage app")),
            ("message", Label(what: nil, noun: "iMessage app")),
            ("safari", Label(what: "Safari", noun: "extension")),
        ]
        for (key, l) in guesses where lower.contains(key) { return l }
        var stem = name
        for suffix in ["Extension", "Ext"] where stem.hasSuffix(suffix) && stem.count > suffix.count {
            stem.removeLast(suffix.count)
            break
        }
        return Label(what: stem, noun: "extension")
    }

    static func label(point: String) -> Label? {
        switch point {
        case "com.apple.widgetkit-extension", "com.apple.widget-extension": Label(what: nil, noun: "widget")
        case "com.apple.share-services": Label(what: "share", noun: "extension")
        case "com.apple.usernotifications.service", "com.apple.usernotifications.content-extension":
            Label(what: "notification", noun: "extension")
        case "com.apple.intents-service", "com.apple.intents-ui-service", "com.apple.appintents-extension":
            Label(what: "Siri", noun: "extension")
        case "com.apple.message-payload-provider": Label(what: nil, noun: "iMessage app")
        case "com.apple.broadcast-services-upload", "com.apple.broadcast-services-setupui":
            Label(what: "screen sharing", noun: "extension")
        case "com.apple.keyboard-service": Label(what: nil, noun: "keyboard")
        case "com.apple.Safari.web-extension", "com.apple.Safari.content-blocker", "com.apple.Safari.extension":
            Label(what: "Safari", noun: "extension")
        case "com.apple.fileprovider-nonui", "com.apple.fileprovider-actionsui": Label(what: "Files", noun: "extension")
        case "com.apple.callkit.call-directory": Label(what: "caller ID", noun: "extension")
        case "com.apple.networkextension.packet-tunnel": Label(what: "VPN", noun: "extension")
        default: nil
        }
    }

    /// "the widget", "the screen sharing, notification and share extensions", "the Siri and notification extensions
    /// and the iMessage app". `det` is "the" or "its".
    static func phrase(_ labels: [Label], det: String) -> String {
        var groups: [(noun: String, whats: [String], count: Int)] = []
        for l in labels {
            if let i = groups.firstIndex(where: { $0.noun == l.noun }) {
                if let w = l.what, !groups[i].whats.contains(w) { groups[i].whats.append(w) }
                groups[i].count += 1
            } else {
                groups.append((l.noun, l.what.map { [$0] } ?? [], 1))
            }
        }
        return list(groups.map { g in
            let noun = g.count > 1 ? g.noun + "s" : g.noun
            return g.whats.isEmpty ? "\(det) \(noun)" : "\(det) \(list(g.whats)) \(noun)"
        })
    }

    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    private static func capitalised(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    private static func labels(_ bundles: [String], _ points: [String: String]) -> [Label] {
        bundles.map { label(of: $0, point: points[$0]) }
    }

    /// The done screen's line for bundles FastSign removed because they're encrypted.
    static func removalNote(bundles: [String], points: [String: String] = [:]) -> String {
        let one = bundles.count == 1
        return "Removed \(phrase(labels(bundles, points), det: "the")): \(one ? "it's" : "they're") still encrypted "
            + "from the App Store. The app works without \(one ? "it" : "them")."
    }

    /// The extension point of each encrypted extension bundle, read from its Info.plist (missing ones are left out).
    static func extensionPoints(app: URL, encryptedParts: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for bundle in Set(encryptedParts.compactMap(extensionBundle(of:))) where bundle.hasSuffix(".appex") {
            guard let data = try? Data(contentsOf: app.appendingPathComponent(bundle).appendingPathComponent("Info.plist")),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
            else { continue }
            let point = ((info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String)
                ?? ((info["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String)
            if let point { out[bundle] = point }
        }
        return out
    }

    /// The bundles a plan that removes `remove` would still keep. Only these encrypted extensions change anything
    /// (Watch apps, App Clips and, under an explicit profile, every extension go anyway), so only these are told.
    static func keptBy(planRemoving remove: [String], _ bundles: [String]) -> [String] {
        bundles.filter { b in !remove.contains { b == $0 || b.hasPrefix($0 + "/") } }
    }

    // MARK: Decision

    /// `encryptedParts`: Mach-O files still encrypted, relative to the app (AppInspection.encryptedParts).
    /// `points`: extension point per bundle when known, for the names in the copy.
    static func decide(encryptedParts: [String], points: [String: String] = [:], policy: EncryptedPolicy = current) -> Decision {
        guard !encryptedParts.isEmpty else { return .fine }
        let bundles = encryptedParts.map(extensionBundle(of:))
        let core = bundles.contains { $0 == nil }
        let ext = Array(Set(bundles.compactMap { $0 })).sorted()
        let ls = labels(ext, points)
        let names = ls.map { phrase([$0], det: "the") }
        if core {
            return .refuse(
                title: "App is encrypted",
                reason: "This IPA comes from the App Store and is still encrypted, so it can't run when re-signed.",
                action: "Use a decrypted IPA",
                preflight: "This IPA comes from the App Store and is still encrypted, so it won't open. Use a decrypted IPA.")
        }
        let one = ext.count == 1
        let what = "\(capitalised(phrase(ls, det: "its"))) \(one ? "is" : "are") still encrypted from the App Store"
        switch policy {
        case .refuseApp:
            return .refuse(
                title: "Extension is encrypted",
                reason: "\(what), so FastSign can't sign this IPA.",
                action: "Use a fully decrypted IPA",
                preflight: "\(what), so FastSign can't sign this IPA. Use a fully decrypted IPA.")
        case .removeEncryptedExtensions:
            let them = one ? "it" : "them"
            return .remove(
                bundles: ext, names: names,
                note: removalNote(bundles: ext, points: points),
                preflight: "\(what), so FastSign removes \(them). The app works without \(them).")
        }
    }
}

extension AppInspection {
    /// True when encryption stops this app under the current policy. Without the per-file detail (feed or preview
    /// data) any encryption blocks: the feed's `encrypted` is the main binary's, which refuses under either policy.
    var blockedByEncryption: Bool {
        guard encrypted else { return false }
        guard let parts = encryptedParts else { return true }
        if case .refuse = EncryptedPolicy.decide(encryptedParts: parts) { return true }
        return false
    }
}
