import Foundation

/// What to do with code that is still encrypted from the App Store, and what FastSign says about it. Both preflight
/// (LiveEngine) and the pipeline (SignPipeline) ask here.
///
/// - An extension (appex, Watch app, App Clip) is often left that way in tweaked IPAs. It can't run, so it is removed,
///   the rest is signed, and the done screen says so in one line.
/// - The app's own code (main executable, frameworks, loose dylibs) gets a warning and is signed all the same: a
///   framework nothing loads does no harm, and only opening the app settles it.
///
/// The feed only knows about the main executable, so an encrypted extension shows up after the download.
enum EncryptedCode {
    /// Extensions to take out before signing, relative to the app.
    struct Removal: Equatable {
        var bundles: [String]
        var names: [String]
        /// Said before Get.
        var preflight: String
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

    // MARK: - Names people know

    /// What people call an extension: an optional word plus a noun ("share" + "extension", nil + "widget").
    struct Label: Hashable, Sendable {
        var what: String?
        var noun: String
    }

    /// From the extension point when known (the pipeline reads it from the bundle's Info.plist), else a guess from
    /// the folder name (preflight only has paths). Every extension in the test corpus gets the same label both ways.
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

    /// "the widget", "the screen sharing, notification and share extensions", "the Siri and notification extensions
    /// and the iMessage app". `article` is "the" or "its".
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

    /// The extension point of each encrypted extension bundle, read from its Info.plist (missing ones are left out).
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

    /// The bundles a plan that removes `remove` would still keep. Only these encrypted extensions change anything
    /// (Watch apps and App Clips go anyway), so only these are told.
    static func keptBy(planRemoving remove: [String], _ bundles: [String]) -> [String] {
        bundles.filter { bundle in !remove.contains { bundle == $0 || bundle.hasPrefix($0 + "/") } }
    }

    // MARK: - What to do

    /// `encryptedParts`: Mach-O files still encrypted, relative to the app (AppInspection.encryptedParts).
    /// `points`: extension point per bundle when known, for the names in the copy. nil when no extension is encrypted.
    static func removal(encryptedParts: [String], points: [String: String] = [:]) -> Removal? {
        let extensions = Array(Set(encryptedParts.compactMap(extensionBundle(of:)))).sorted()
        guard !extensions.isEmpty else { return nil }
        let labels = labels(extensions, points)
        let (are, them) = extensions.count == 1 ? ("is", "it") : ("are", "them")
        return Removal(bundles: extensions, names: labels.map { phrase([$0], article: "the") },
                       preflight: "\(capitalised(phrase(labels, article: "its"))) \(are) still encrypted from the App Store, "
                           + "so FastSign removes \(them). The app works without \(them).")
    }

    /// Said before Get and on the done screen when code of the app itself is encrypted. nil when it isn't.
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
    /// EncryptedCode.warning for this app. Without the per-file detail (feed or preview data) `encrypted` is the
    /// main executable's.
    var encryptionWarning: String? {
        encrypted ? EncryptedCode.warning(encryptedParts: encryptedParts ?? ["(app)"]) : nil
    }
}
