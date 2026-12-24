import Foundation
import os

/// Milliseconds since launch at each step of loading Discover, in the device log as "FSTiming". DEBUG only.
/// `-FSStalls YES`: also every time the main thread was busy for more than 50 ms (a dropped frame or more), and how much
/// memory FastSign uses.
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

    /// Asks the main thread to answer, over and over, and notes how long it takes.
    static func watchForStalls() {
        #if DEBUG
        guard UserDefaults.standard.bool(forKey: "FSStalls") else { return }
        Thread.detachNewThread {
            var memory = 0
            while true {
                let asked = ContinuousClock.now, answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let took = (ContinuousClock.now - asked) / .milliseconds(1)
                if took > 50 { mark("STALL \(Int(took)) ms") }
                let now = footprint()
                if abs(now - memory) >= 50 {
                    memory = now
                    mark("memory \(now) MB")
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        #endif
    }

    #if DEBUG
    /// What iOS counts as FastSign's memory, in MB.
    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint >> 20) : 0
    }
    #endif
}
