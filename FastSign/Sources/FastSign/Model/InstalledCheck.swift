import UIKit

/// Every app we sign answers to one of these. They have to be in our Info.plist, or iOS won't let us ask.
enum CheckScheme {
    @MainActor static func answers(_ scheme: String) -> Bool {
        guard SelfUpdate.checkSchemes.contains(scheme), let url = URL(string: scheme + "://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }
}

/// We keep a copy of apps you open from a file, so you can sign them again. Only save the path from that folder on,
/// because the rest changes when FastSign gets reinstalled.
enum ImportedIPA {
    static var root: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Imports", isDirectory: true)
    }

    /// "<folder>/<name>.ipa" for a file under Imports, else nil.
    static func relativePath(_ url: URL) -> String? {
        let base = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return nil }
        return String(path.dropFirst(base.count + 1))
    }

    /// The kept file, when it's still there.
    static func file(_ relative: String?) -> URL? {
        guard let relative, !relative.contains("..") else { return nil }
        let url = root.appendingPathComponent(relative)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
