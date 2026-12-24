import Foundation

enum Device {
    /// The hardware model ("iPhone18,2"). Readable off the main actor, unlike UIDevice.
    static let model: String = {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()
    /// "iPad" or "iPhone", for copy.
    static let name = model.hasPrefix("iPad") ? "iPad" : "iPhone"
}
