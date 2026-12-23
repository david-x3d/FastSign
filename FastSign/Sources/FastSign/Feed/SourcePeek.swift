import Foundation

/// What is inside an app a user's source lists, without downloading it: a zip keeps the list of its files at the end, so
/// two or three small reads are enough (64 KB for most apps, a megabyte or two for the biggest).
enum SourcePeek {
    /// Part of a remote file: the bytes asked for, the whole file's size, and where the file really is.
    struct Part: Sendable { var data: Data, total: Int64, url: URL }

    enum Problem: Error {
        /// The host answered, but not with part of the file. Asking again won't help.
        case refused
        case gone
        /// Nothing came back: offline, or the host is having a moment.
        case unreachable
    }

    typealias Fetch = @Sendable (_ url: URL, _ from: Int64, _ through: Int64) async throws -> Part

    /// nil when it's worth trying again later.
    static func look(at url: URL, fetch: Fetch) async -> PeekedFiles? {
        do { return PeekedFiles(names: TweakLine.names(in: try await paths(in: url, fetch: fetch))) }
        catch Problem.refused { return PeekedFiles() }
        catch Problem.gone { return PeekedFiles(isGone: true) }
        catch { return nil }
    }

    private static let tail: Int64 = 65_536
    private static let longest: Int64 = 12 << 20

    static func paths(in url: URL, fetch: Fetch) async throws -> [String] {
        // The size first: GitHub refuses a read counted from the end.
        let head = try await fetch(url, 0, 0)
        guard head.total >= 22 else { throw Problem.refused }
        let start = max(0, head.total - tail)
        let end = try await fetch(head.url, start, head.total - 1)
        guard end.total == head.total, Int64(end.data.count) == head.total - start,
              let mark = end.data.lastRange(of: Data([0x50, 0x4b, 0x05, 0x06])) else { throw Problem.refused }
        let bytes = [UInt8](end.data), at = mark.lowerBound - end.data.startIndex
        guard at + 22 <= bytes.count else { throw Problem.refused }
        var count = bytes.number(at + 10, 2), size = bytes.number(at + 12, 4), offset = bytes.number(at + 16, 4)
        if count == 0xFFFF || size == 0xFFFF_FFFF || offset == 0xFFFF_FFFF {
            // Too big for the plain record: its zip64 twin sits a little before it.
            guard at >= 20, bytes.number(at - 20, 4) == 0x0706_4b50 else { throw Problem.refused }
            let twin = Int64(clamping: bytes.number(at - 12, 8)) - start
            guard twin >= 0, twin + 56 <= Int64(bytes.count), bytes.number(Int(twin), 4) == 0x0606_4b50 else { throw Problem.refused }
            count = bytes.number(Int(twin) + 32, 8)
            size = bytes.number(Int(twin) + 40, 8)
            offset = bytes.number(Int(twin) + 48, 8)
        }
        guard size > 0, size <= UInt64(longest), offset <= UInt64(head.total), offset + size <= UInt64(head.total) else { throw Problem.refused }
        let from = Int64(offset), length = Int(size)
        let list: [UInt8]
        if from >= start {
            list = Array(bytes[Int(from - start)..<Int(from - start) + length])
        } else {
            let part = try await fetch(head.url, from, from + Int64(length) - 1)
            guard part.data.count == length else { throw Problem.refused }
            list = [UInt8](part.data)
        }
        var out: [String] = [], p = 0
        for _ in 0..<count {
            guard p + 46 <= list.count, list.number(p, 4) == 0x0201_4b50 else { throw Problem.refused }
            let name = Int(list.number(p + 28, 2)), next = p + 46 + name + Int(list.number(p + 30, 2)) + Int(list.number(p + 32, 2))
            guard next <= list.count else { throw Problem.refused }
            out.append(String(decoding: list[(p + 46)..<(p + 46 + name)], as: UTF8.self))
            p = next
        }
        return out
    }

    #if !canImport(FoundationNetworking)
    private static let session: URLSession = {
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 15
        setup.timeoutIntervalForResource = 40
        return URLSession(configuration: setup)
    }()

    static let live: Fetch = { url, from, through in
        var request = URLRequest(url: url)
        request.setValue("bytes=\(from)-\(through)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (stream, answer): (URLSession.AsyncBytes, URLResponse)
        do { (stream, answer) = try await session.bytes(for: request) } catch { throw Problem.unreachable }
        // A host that ignores the range starts sending the whole app: hang up before it does.
        guard let http = answer as? HTTPURLResponse else { stream.task.cancel(); throw Problem.refused }
        switch http.statusCode {
        case 206: break
        case 404, 410: stream.task.cancel(); throw Problem.gone
        case 408, 429, 500, 502, 503, 504: stream.task.cancel(); throw Problem.unreachable
        default: stream.task.cancel(); throw Problem.refused
        }
        guard let range = http.value(forHTTPHeaderField: "Content-Range"),
              let total = range.split(separator: "/").last.flatMap({ Int64($0) }) else { stream.task.cancel(); throw Problem.refused }
        var data = Data()
        data.reserveCapacity(Int(through - from + 1))
        do { for try await byte in stream { data.append(byte); if data.count > through - from + 1 { break } } }
        catch { throw Problem.unreachable }
        return Part(data: data, total: total, url: http.url ?? url)
    }
    #endif
}

private extension Array where Element == UInt8 {
    func number(_ at: Int, _ width: Int) -> UInt64 {
        (0..<width).reduce(0) { $0 | UInt64(self[at + $1]) << UInt64(8 * $1) }
    }
}
