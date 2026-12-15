import UIKit

/// The engine's install check schemes (fsck00 to fsck19, InstallRun step 2), all listed in FastSign's
/// LSApplicationQueriesSchemes so canOpenURL may ask about them. Each installed copy FastSign signed answers one.
enum CheckScheme {
    static let pool: [String] = (0..<20).map { String(format: "fsck%02d", $0) }

    @MainActor static func answers(_ scheme: String) -> Bool {
        guard pool.contains(scheme), let url = URL(string: scheme + "://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }
}

/// IPAs opened from Files are copied to Library/Imports/<folder>/<name>.ipa and kept (LiveEngine.importIPA), so an
/// imported app can be signed again later. Records keep the path relative to that folder: the container's own path
/// changes when FastSign is reinstalled.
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
