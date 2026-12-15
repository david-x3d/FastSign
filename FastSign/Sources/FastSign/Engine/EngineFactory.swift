import Foundation

/// The UI's only way in: `EngineFactory.make()` returns the shared on-device engine.
enum EngineFactory {
    @MainActor private static var shared: LiveEngine?

    @MainActor static func make() -> any SigningEngine {
        if let shared { return shared }
        let e = LiveEngine()
        shared = e
        return e
    }
}
