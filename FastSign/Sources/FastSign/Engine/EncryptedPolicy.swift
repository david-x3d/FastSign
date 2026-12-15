import Foundation

/// B26: what to do when the app's own code is decrypted but an extension (appex, Watch app, App Clip) is still
/// encrypted from the App Store. Three of the 16 tweaked corpus IPAs look like this (Discord, Instagram, Spotify).
///
/// I'm choosing between the two policies. `current` is the single switch point: preflight (LiveEngine) and the
/// pipeline (SignPipeline) both ask `decide`, and the copy for both policies lives here.
enum EncryptedPolicy: Sendable {
    /// Any encrypted binary refuses the whole app (the behaviour before B26).
    case refuseApp
    /// Remove each encrypted extension, sign the rest and say which extension won't work. Encrypted code in the
    /// app itself (main executable, frameworks, loose dylibs) still refuses the app. Needs device proof DP8.
    case removeEncryptedExtensions

    static let current: EncryptedPolicy = .refuseApp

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

    static func displayName(of bundle: String) -> String {
        let last = (bundle as NSString).lastPathComponent
        if last == "Watch" || last == "com.apple.WatchPlaceholder" { return "Apple Watch app" }
        return (last as NSString).deletingPathExtension
    }

    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    /// `encryptedParts`: Mach-O files still encrypted, relative to the app (AppInspection.encryptedParts).
    static func decide(encryptedParts: [String], policy: EncryptedPolicy = current) -> Decision {
        guard !encryptedParts.isEmpty else { return .fine }
        let bundles = encryptedParts.map(extensionBundle(of:))
        let core = bundles.contains { $0 == nil }
        let ext = Array(Set(bundles.compactMap { $0 })).sorted()
        let names = ext.map(displayName(of:))
        if core {
            return .refuse(
                title: "App is encrypted",
                reason: "This IPA comes from the App Store and is still encrypted, so it can't run when re-signed.",
                action: "Use a decrypted IPA",
                preflight: "This IPA comes from the App Store and is still encrypted, so it won't open. Use a decrypted IPA.")
        }
        let what = names.count == 1 ? "Its \(names[0]) extension is" : "Its \(list(names)) extensions are"
        switch policy {
        case .refuseApp:
            return .refuse(
                title: "Extension is encrypted",
                reason: "\(what) still encrypted from the App Store, so FastSign can't sign this IPA.",
                action: "Use a fully decrypted IPA",
                preflight: "\(what) still encrypted from the App Store, so FastSign can't sign this IPA. Use a fully decrypted IPA.")
        case .removeEncryptedExtensions:
            let them = names.count == 1 ? "it" : "them"
            return .remove(
                bundles: ext, names: names,
                note: "Removed \(list(names)): still encrypted from the App Store. The app works without \(them).",
                preflight: "\(what) still encrypted from the App Store, so FastSign removes \(them). The app works, \(names.count == 1 ? "that extension doesn't" : "those extensions don't").")
        }
    }
}

extension AppInspection {
    /// True when encryption stops this app under the current policy. Without the per-file detail (feed or preview
    /// data) any encryption blocks.
    var blockedByEncryption: Bool {
        guard encrypted else { return false }
        guard let parts = encryptedParts else { return true }
        if case .refuse = EncryptedPolicy.decide(encryptedParts: parts) { return true }
        return false
    }
}
