// TEMPORARY (ui branch only): the engine branch owns this file and its version wins at merge.
// The app obtains its engine only through EngineFactory.make().

import Foundation

@MainActor
enum EngineFactory {
    static func make() -> any SigningEngine {
        PreviewEngine()
    }
}
