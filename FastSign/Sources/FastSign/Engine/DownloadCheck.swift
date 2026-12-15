import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// D6: a finished download is refused when it's shorter than the server said, before anything tries to unzip it.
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
