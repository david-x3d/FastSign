import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A finished download is refused when it's shorter than the server said, before anything tries to unzip it.
/// URLSession normally reports a dropped connection, but a server that closes early on a keep-alive or proxied
/// connection can end a transfer "successfully" with part of the file. Foundation only, so tools/engine-linux tests it.
enum DownloadCheck {
    struct Short: Error, LocalizedError, Sendable {
        var got: Int64
        var expected: Int64
        var errorDescription: String? { "The download ended early: \(got) of \(expected) bytes." }
    }

    /// nil when the file is whole as far as the response can tell. A compressed transfer (Content-Encoding) can't be
    /// compared: URLSession has already inflated it, so the file is bigger than the length on the wire.
    static func problem(fileSize: Int64, response: URLResponse?) -> Short? {
        guard let http = response as? HTTPURLResponse else { return nil }
        let expected = http.expectedContentLength
        guard expected > 0 else { return nil }
        let encoding = (http.value(forHTTPHeaderField: "Content-Encoding") ?? "").lowercased()
        guard encoding.isEmpty || encoding == "identity" else { return nil }
        return fileSize < expected ? Short(got: fileSize, expected: expected) : nil
    }
}

/// A download that finished with nobody waiting (FastSign was closed) is kept for a day and reused by the next Get
/// of the same URL. A URL can serve a newer build under the same name ("latest.ipa"), so the copy is reused only when
/// the server still describes the same file: same ETag, or same Last-Modified and length. With no validators to
/// compare, it's reused only within the hour; when the server can't be asked (offline), the copy is used as is.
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
