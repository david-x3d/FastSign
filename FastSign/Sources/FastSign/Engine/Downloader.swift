import CryptoKit
import Foundation

/// One HTTPS download with progress on the app's background URLSession: it keeps going while FastSign is suspended,
/// and a drop is resumed from resume data up to twice.
final class Downloader: @unchecked Sendable {
    enum DownloadError: Error { case http(Int), cancelled }

    let destination: URL
    let title: String
    private let progress: @Sendable (Int64, Int64?) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var task: URLSessionDownloadTask?
    private var resumeData: Data?
    private var cancelled = false
    private let lock = NSLock()

    /// `title` names the app in a notification if FastSign was closed while this ran.
    init(destination: URL, title: String = "", progress: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.destination = destination
        self.title = title
        self.progress = progress
    }

    func run(_ url: URL) async throws -> URL {
        // A copy that finished after FastSign was closed (if it's still the file the server describes), or a
        // transfer still running from that time.
        if await BackgroundDownloads.shared.takeFinished(url, to: destination) {
            let size = BackgroundDownloads.size(destination)
            progress(size, size)
            return destination
        }
        var attempt = 0
        var orphan = await BackgroundDownloads.shared.orphan(for: url)
        while true {
            do {
                let adopting = orphan
                orphan = nil
                return try await withTaskCancellationHandler {
                    try await once(url, adopting: adopting)
                } onCancel: { self.cancel() }
            } catch {
                attempt += 1
                let canResume = lock.withLock { resumeData != nil && !cancelled }
                if Task.isCancelled || !canResume || attempt > 2 { throw error }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func cancel() {
        let running = lock.withLock { cancelled = true; return task }
        running?.cancel()
    }

    private func once(_ url: URL, adopting: URLSessionDownloadTask?) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let session: URLSession = BackgroundDownloads.shared.session
            lock.lock()
            self.continuation = continuation
            let download: URLSessionDownloadTask
            if let adopting { download = adopting }
            else if let resumeData { download = session.downloadTask(withResumeData: resumeData) }
            else { download = session.downloadTask(with: url) }
            resumeData = nil
            task = download
            let isCancelled = cancelled
            lock.unlock()
            if isCancelled { finish(.failure(DownloadError.cancelled)); return }
            BackgroundDownloads.shared.attach(self, to: download)
            if download.state == .suspended { download.resume() }
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<URL, Error>? in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: result)
    }

    // Called by BackgroundDownloads on its delegate queue.

    fileprivate func didWrite(_ got: Int64, _ total: Int64?) { progress(got, total) }

    fileprivate func didComplete(_ error: Error?, moveError: Error?) {
        if let error {
            lock.withLock { resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data }
            finish(.failure(error))
        } else if let moveError {
            finish(.failure(moveError))
        } else {
            finish(.success(destination))
        }
    }
}

/// The app's one background URLSession. Transfers continue in iOS's download daemon while FastSign is
/// suspended; iOS relaunches FastSign when they end (`handleEvents`). A transfer that ends with nobody waiting
/// (FastSign was closed by the system) is kept in Caches/Downloads for a day, and the next Get of that URL uses it.
final class BackgroundDownloads: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundDownloads()

    private(set) var session: URLSession!
    private let lock = NSLock()
    private var waiting: [Int: Downloader] = [:]           // by task identifier
    private var moveErrors: [Int: Error] = [:]
    private var eventsDone: (() -> Void)?
    private var eventsFinishedEarly = false
    /// Set by the app: called on the main actor when a transfer finished for a Get that no longer exists.
    var orphanFinished: (@MainActor @Sendable (_ title: String) -> Void)?

    static var identifier: String { (Bundle.main.bundleIdentifier ?? "dev.fastsign.app") + ".downloads" }

    static var finishedDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
    }

    private override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false          // started from a tap: run now, not when iOS finds it convenient
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 3600
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        DispatchQueue.global(qos: .utility).async { Self.pruneFinished() }
    }

    /// Reconnects to the session (iOS replays delegate events for transfers that ended while FastSign was closed).
    func reconnect() { _ = session }

    /// From `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    func handleEvents(_ identifier: String, completion: @escaping () -> Void) {
        guard identifier == Self.identifier else { completion(); return }
        // The events may already have been delivered (the session reconnects at launch).
        let alreadyDone = lock.withLock { () -> Bool in
            if eventsFinishedEarly { eventsFinishedEarly = false; return true }
            eventsDone = completion
            return false
        }
        if alreadyDone { completion() }
    }

    func attach(_ downloader: Downloader, to task: URLSessionDownloadTask) {
        task.taskDescription = Self.describe(destination: downloader.destination, title: downloader.title)
        lock.withLock { waiting[task.taskIdentifier] = downloader }
    }

    /// A transfer of this URL still running from before FastSign was last closed, with nobody waiting on it.
    func orphan(for url: URL) async -> URLSessionDownloadTask? {
        let tasks = await session.allTasks
        let owned = lock.withLock { Set(waiting.keys) }
        return tasks.compactMap { $0 as? URLSessionDownloadTask }.first {
            !owned.contains($0.taskIdentifier) && ($0.state == .running || $0.state == .suspended)
                && ($0.originalRequest?.url == url || $0.currentRequest?.url == url)
        }
    }

    /// Moves a finished orphan of this URL to `destination`. False when there is none, or when the server now
    /// describes a different file (DownloadCheck.reuse); a stale copy is deleted.
    func takeFinished(_ url: URL, to destination: URL) async -> Bool {
        let finished = Self.finishedFile(for: url)
        guard FileManager.default.fileExists(atPath: finished.path) else { return false }
        let side = Self.validatorsFile(for: finished)
        let modified = (try? finished.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let saved = (try? Data(contentsOf: side)).flatMap { try? JSONDecoder().decode(DownloadCheck.Validators.self, from: $0) }
            ?? DownloadCheck.Validators(savedAt: modified ?? .distantPast)
        var current: DownloadCheck.Validators?
        if saved.comparable {
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.httpMethod = "HEAD"
            if let (_, response) = try? await URLSession.shared.data(for: req), let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode) {
                current = DownloadCheck.Validators(http)
            }
        } else {
            current = DownloadCheck.Validators()   // nothing to ask: age decides
        }
        try? FileManager.default.removeItem(at: side)
        guard DownloadCheck.reuse(saved: saved, now: current) else {
            try? FileManager.default.removeItem(at: finished)
            return false
        }
        try? FileManager.default.removeItem(at: destination)
        return (try? FileManager.default.moveItem(at: finished, to: destination)) != nil
    }

    static func validatorsFile(for finished: URL) -> URL { finished.deletingPathExtension().appendingPathExtension("json") }

    // MARK: Delegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let downloader = lock.withLock { waiting[downloadTask.taskIdentifier] }
        downloader?.didWrite(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file at `location` is deleted when this returns, so it moves now.
        let id = downloadTask.taskIdentifier
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            lock.withLock { moveErrors[id] = Downloader.DownloadError.http(http.statusCode) }
            return
        }
        let downloader = lock.withLock { waiting[id] }
        let destination: URL
        if let downloader { destination = downloader.destination }
        else if let url = downloadTask.originalRequest?.url {
            destination = Self.finishedFile(for: url)
            try? FileManager.default.createDirectory(at: Self.finishedDir, withIntermediateDirectories: true)
        } else { return }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            // Shorter than the server said is a failed download, never a damaged app.
            if let short = DownloadCheck.problem(fileSize: Self.size(destination), response: downloadTask.response) {
                try? FileManager.default.removeItem(at: destination)
                lock.withLock { moveErrors[id] = short }
            } else if downloader == nil, let data = try? JSONEncoder().encode(DownloadCheck.Validators(downloadTask.response)) {
                try? data.write(to: Self.validatorsFile(for: destination))   // what the server said this file was
            }
        } catch {
            lock.withLock { moveErrors[id] = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        let (downloader, moveError) = lock.withLock { (waiting.removeValue(forKey: id), moveErrors.removeValue(forKey: id)) }
        if let downloader {
            downloader.didComplete(error, moveError: moveError)
        } else if error == nil, moveError == nil {
            let title = Self.title(from: task.taskDescription)
            if let orphanFinished { Task { @MainActor in orphanFinished(title) } }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let done = lock.withLock { () -> (() -> Void)? in
            defer { eventsDone = nil }
            if eventsDone == nil { eventsFinishedEarly = true }
            return eventsDone
        }
        if let done { DispatchQueue.main.async { done() } }
    }

    // MARK: Helpers

    static func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func finishedFile(for url: URL) -> URL {
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(12).hexString
        return finishedDir.appendingPathComponent("\(hash).ipa")
    }

    private static func describe(destination: URL, title: String) -> String {
        let fields = ["t": title, "d": destination.path]
        guard let data = try? JSONSerialization.data(withJSONObject: fields) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func title(from description: String?) -> String {
        guard let data = description?.data(using: .utf8),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return "" }
        return fields["t"] ?? ""
    }

    /// Finished orphans older than a day go.
    private static func pruneFinished() {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: finishedDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for item in items {
            let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if date < Date().addingTimeInterval(-86_400) { try? fm.removeItem(at: item) }
        }
    }
}
