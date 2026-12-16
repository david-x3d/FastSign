import Foundation
import os

/// Milliseconds since launch at each step of loading Discover, in the device log as "FSTiming". DEBUG only.
nonisolated enum LaunchTiming {
    #if DEBUG
    nonisolated(unsafe) private static let start = Date()
    private static let log = Logger(subsystem: "dev.fastsign", category: "timing")
    #endif

    static func begin() {
        #if DEBUG
        _ = start
        #endif
    }

    static func mark(_ step: @autoclosure () -> String) {
        #if DEBUG
        let ms = Int(Date().timeIntervalSince(start) * 1000), step = step()
        log.notice("FSTiming \(ms, privacy: .public) ms \(step, privacy: .public)")
        #endif
    }
}
