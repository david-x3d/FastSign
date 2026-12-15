import Foundation

/// One HTTPS download with progress, resumed automatically (resume data) up to twice after a network drop.
final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum DownloadError: Error { case http(Int), cancelled }

    private let destination: URL
    private let progress: @Sendable (Int64, Int64?) -> Void
    private var session: URLSession!
    private var cont: CheckedContinuation<URL, Error>?
    private var task: URLSessionDownloadTask?
    private var resumeData: Data?
    private var moveError: Error?
    private var cancelled = false
    private let lock = NSLock()

    init(destination: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.destination = destination
        self.progress = progress
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    func run(_ url: URL) async throws -> URL {
        defer { session.finishTasksAndInvalidate() }
        var attempt = 0
        while true {
            do {
                return try await withTaskCancellationHandler {
                    try await once(url)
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
        lock.lock(); cancelled = true; let t = task; lock.unlock()
        t?.cancel()
    }

    private func once(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL, Error>) in
            lock.lock()
            cont = c
            moveError = nil
            let t: URLSessionDownloadTask
            if let r = resumeData { t = session.downloadTask(withResumeData: r) } else { t = session.downloadTask(with: url) }
            resumeData = nil
            task = t
            let isCancelled = cancelled
            lock.unlock()
            if isCancelled { finish(.failure(DownloadError.cancelled)); return }
            t.resume()
        }
    }

    private func finish(_ r: Result<URL, Error>) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(with: r)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            moveError = DownloadError.http(http.statusCode)
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch { moveError = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            let ns = error as NSError
            lock.lock(); resumeData = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data; lock.unlock()
            finish(.failure(error))
        } else if let moveError {
            finish(.failure(moveError))
        } else {
            finish(.success(destination))
        }
    }
}
