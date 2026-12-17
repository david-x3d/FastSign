#if DEBUG
import Foundation

/// `-FSDownloadTest <url>`: one download through `Downloader` at launch, its progress and outcome drawn over the app
/// (logs from the phone drop lines too often to judge a download by). Add `-FSFailHandover YES` to act out iOS failing
/// to hand a finished background download over.
enum DownloadTest {
    nonisolated(unsafe) private static var current = ""
    private static let lock = NSLock()
    static var line: String { lock.withLock { current } }
    static var on: Bool { UserDefaults.standard.string(forKey: "FSDownloadTest") != nil }

    private static func set(_ line: String) { lock.withLock { current = line } }

    static func startIfAsked() {
        guard let raw = UserDefaults.standard.string(forKey: "FSDownloadTest"), let url = URL(string: raw) else { return }
        Task {
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("download-test.bin")
            let ticks = Counter()
            let began = Date()
            set("started")
            do {
                let got = try await Downloader(destination: dest) { got, total in
                    set("\(got) of \(total ?? -1), \(ticks.add()) ticks")
                }.run(url)
                set("ok \(BackgroundDownloads.size(got)) bytes, \(ticks.value) ticks, \(Int(Date().timeIntervalSince(began))) s")
            } catch {
                let ns = error as NSError
                set("failed \(ns.domain) \(ns.code), \(ticks.value) ticks")
            }
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() -> Int { lock.withLock { count += 1; return count } }
        var value: Int { lock.withLock { count } }
    }
}
#endif
