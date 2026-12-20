import Foundation

/// A tweak label for display: only the basename, without a trailing injected module suffix.
/// Removing one known suffix keeps dotted versions and project names such as `InstaOLEDv1.5` or
/// `unity.framework` intact.
enum TweakDisplayName {
    private static let moduleSuffixes = [".dylib", ".framework", ".bundle", ".so"]

    static func display(_ raw: String) -> String {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return raw }
        let base = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
        let lower = base.lowercased()
        for suffix in moduleSuffixes where lower.hasSuffix(suffix) {
            let stem = String(base.dropLast(suffix.count))
            if !stem.isEmpty { return stem }
        }
        // A slash can also separate two names in a human-readable label.
        let normal = path.replacingOccurrences(of: "\\", with: "/").lowercased()
        if normal.hasPrefix("/") || normal.hasPrefix("frameworks/") || normal.contains(".framework/") {
            return base
        }
        return path
    }
}
