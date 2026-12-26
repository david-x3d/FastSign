import Foundation

/// What to do with code that's still encrypted by the App Store, and what to say about it.
///
/// - Extensions, Watch apps and App Clips can't run like that, so they go. We tell you at the end.
/// - If it's the app itself, you get a warning and we sign it anyway. Sometimes it's just some framework nobody loads,
///   and the only way to know is to open it.
///
/// A store only knows about the main executable, so the rest shows up after downloading.
enum EncryptedCode {
    /// Extensions to take out before signing, relative to the app.
    struct Removal: Equatable {
        var bundles: [String]
        var names: [String]
        /// Said before Get.
        var preflight: String
    }

    /// What to remove for an encrypted file, or nil if it's the app itself. "PlugIns/X.appex/X" gives
    /// "PlugIns/X.appex", anything in Watch gives "Watch".
    static func extensionBundle(of path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let first = parts.first else { return nil }
        if first == "Watch" || first == "com.apple.WatchPlaceholder" { return first }
        if first == "AppClips", parts.count >= 2 { return parts[0] + "/" + parts[1] }
        if let i = parts.firstIndex(where: { $0.hasSuffix(".appex") }) { return parts[0...i].joined(separator: "/") }
        return nil
    }

    // MARK: - Names people know

    /// What people call it, like "share extension" or "widget".
    struct Label: Hashable, Sendable {
        var what: String?
        var noun: String
    }

    /// The Info.plist says what kind it is. Before the download we only have the folder's name, so we guess.
    static func label(of bundle: String, point: String? = nil) -> Label {
        let last = (bundle as NSString).lastPathComponent
        if last == "Watch" || last == "com.apple.WatchPlaceholder" { return Label(what: nil, noun: "Apple Watch app") }
        if bundle.hasPrefix("AppClips/") { return Label(what: nil, noun: "App Clip") }
        if let point, let known = label(point: point) { return known }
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
        for (key, guess) in guesses where lower.contains(key) { return guess }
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

    /// "the widget", or "the screen sharing, notification and share extensions". `article` is "the" or "its".
    static func phrase(_ labels: [Label], article: String) -> String {
        var groups: [(noun: String, whats: [String], count: Int)] = []
        for label in labels {
            if let i = groups.firstIndex(where: { $0.noun == label.noun }) {
                if let what = label.what, !groups[i].whats.contains(what) { groups[i].whats.append(what) }
                groups[i].count += 1
            } else {
                groups.append((label.noun, label.what.map { [$0] } ?? [], 1))
            }
        }
        return list(groups.map { group in
            let noun = group.count > 1 ? group.noun + "s" : group.noun
            return group.whats.isEmpty ? "\(article) \(noun)" : "\(article) \(list(group.whats)) \(noun)"
        })
    }

    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    private static func capitalised(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    private static func labels(_ bundles: [String], _ points: [String: String]) -> [Label] {
        bundles.map { label(of: $0, point: points[$0]) }
    }

    /// The done screen's line for bundles FastSign removed because they're encrypted.
    static func removalNote(bundles: [String], points: [String: String] = [:]) -> String {
        let one = bundles.count == 1
        return "Removed \(phrase(labels(bundles, points), article: "the")): \(one ? "it's" : "they're") still encrypted "
            + "from the App Store. The app works without \(one ? "it" : "them")."
    }

    /// What kind each encrypted extension is, from its Info.plist.
    static func extensionPoints(app: URL, encryptedParts: [String]) -> [String: String] {
        var points: [String: String] = [:]
        for bundle in Set(encryptedParts.compactMap(extensionBundle(of:))) where bundle.hasSuffix(".appex") {
            guard let data = try? Data(contentsOf: app.appendingPathComponent(bundle).appendingPathComponent("Info.plist")),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
            else { continue }
            let point = ((info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String)
                ?? ((info["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String)
            if let point { points[bundle] = point }
        }
        return points
    }

    /// The ones that aren't going anyway. Watch apps and App Clips always go, so there's no point asking about those.
    static func keptBy(planRemoving remove: [String], _ bundles: [String]) -> [String] {
        bundles.filter { bundle in !remove.contains { bundle == $0 || bundle.hasPrefix($0 + "/") } }
    }

    // MARK: - What to do

    /// What to remove and what to say about it, or nil if no extension is encrypted. `points` is what kind each one is,
    /// if we know.
    static func removal(encryptedParts: [String], points: [String: String] = [:]) -> Removal? {
        let extensions = Array(Set(encryptedParts.compactMap(extensionBundle(of:)))).sorted()
        guard !extensions.isEmpty else { return nil }
        let labels = labels(extensions, points)
        let (are, them) = extensions.count == 1 ? ("is", "it") : ("are", "them")
        return Removal(bundles: extensions, names: labels.map { phrase([$0], article: "the") },
                       preflight: "\(capitalised(phrase(labels, article: "its"))) \(are) still encrypted from the App Store, "
                           + "so FastSign removes \(them). The app works without \(them).")
    }

    /// The warning for when the app itself is encrypted.
    static func warning(encryptedParts: [String]) -> String? {
        let own = encryptedParts.filter { extensionBundle(of: $0) == nil }
        guard !own.isEmpty else { return nil }
        // The main executable is the one file of code at the top that isn't a library.
        if own.contains(where: { !$0.contains("/") && !$0.hasSuffix(".dylib") }) {
            return "This IPA is still encrypted from the App Store, so it probably won't open. A decrypted IPA will."
        }
        return "Part of this app is still encrypted from the App Store, so it may not open."
    }
}

extension AppInspection {
    /// The warning for this app. Without a list of files, `encrypted` is only about the main one.
    var encryptionWarning: String? {
        encrypted ? EncryptedCode.warning(encryptedParts: encryptedParts ?? ["(app)"]) : nil
    }
}
