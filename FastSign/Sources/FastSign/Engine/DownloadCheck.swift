import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Catches a download that's shorter than it should be, before we try to unzip it. You'd think URLSession would notice,
/// but if the server hangs up at the wrong moment it just says it's done.
enum DownloadCheck {
    struct Short: Error, LocalizedError, Sendable {
        var got: Int64
        var expected: Int64
        var errorDescription: String? { "The download ended early: \(got) of \(expected) bytes." }
    }

    /// nil if it looks complete. If it was compressed on the way we can't tell, because the size is from before.
    static func problem(fileSize: Int64, response: URLResponse?) -> Short? {
        guard let http = response as? HTTPURLResponse else { return nil }
        let expected = http.expectedContentLength
        guard expected > 0 else { return nil }
        let encoding = (http.value(forHTTPHeaderField: "Content-Encoding") ?? "").lowercased()
        guard encoding.isEmpty || encoding == "identity" else { return nil }
        return fileSize < expected ? Short(got: fileSize, expected: expected) : nil
    }
}

/// A download that finished while FastSign was closed is kept for a day. But some links always have the newest version
/// ("latest.ipa"), so first ask the server if it's still the same file. If it can't tell us, only use it for an hour.
/// If you're offline, just use it.
extension DownloadCheck {
    struct Validators: Codable, Sendable, Equatable {
        var etag: String?
        var lastModified: String?
        var length: Int64?
        var savedAt: Date

        init(etag: String? = nil, lastModified: String? = nil, length: Int64? = nil, savedAt: Date = Date()) {
            self.etag = etag
            self.lastModified = lastModified
            self.length = length
            self.savedAt = savedAt
        }

        init(_ response: URLResponse?, savedAt: Date = Date()) {
            let http = response as? HTTPURLResponse
            etag = http?.value(forHTTPHeaderField: "ETag")
            lastModified = http?.value(forHTTPHeaderField: "Last-Modified")
            let expected = http?.expectedContentLength ?? -1
            length = expected > 0 ? expected : nil
            self.savedAt = savedAt
        }

        var comparable: Bool { etag != nil || lastModified != nil }
    }

    static let unvalidatedReuse: TimeInterval = 3600

    /// `now` nil means the server couldn't be asked.
    static func reuse(saved: Validators, now current: Validators?, at date: Date = Date()) -> Bool {
        guard let current else { return true }
        if let old = saved.etag, let new = current.etag { return weakETag(old) == weakETag(new) }
        if let old = saved.lastModified, let new = current.lastModified {
            return old == new && (saved.length == nil || current.length == nil || saved.length == current.length)
        }
        return date.timeIntervalSince(saved.savedAt) < unvalidatedReuse
    }

    /// W/"x" and "x" name the same file for this purpose.
    private static func weakETag(_ tag: String) -> String {
        tag.hasPrefix("W/") ? String(tag.dropFirst(2)) : tag
    }
}
