import Foundation
import Network
import Security

/// Serves one file on http://127.0.0.1:<random port>/<token>/<name>. Loopback only, GET/HEAD with
/// Range and Content-Length, 404 for everything else, counts bytes. Not reachable from the network: the listener is
/// bound to 127.0.0.1 and refuses non-loopback peers.
final class LocalServer: @unchecked Sendable {
    enum Event: Sendable {
        case request(range: String?, head: Bool)
        case bytes(sent: Int64, total: Int64)       // cumulative bytes of the file sent (all requests)
        case finished                               // every byte of the file has been sent at least once
    }

    let file: URL
    let fileSize: Int64
    let token: String
    let name: String
    private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "dev.fastsign.server")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var sentTotal: Int64 = 0
    private var maxEnd: Int64 = 0
    private var finished = false
    private let onEvent: @Sendable (Event) -> Void

    static let selfCheckHeader = "x-fastsign-selfcheck"

    init(file: URL, name: String, onEvent: @escaping @Sendable (Event) -> Void) throws {
        self.file = file
        self.name = name
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        token = bytes.map { String(format: "%02x", $0) }.joined()
        self.onEvent = onEvent
    }

    var url: URL { URL(string: "http://127.0.0.1:\(port)/\(token)/\(name)")! }
    private var path: String { "/\(token)/\(name)" }

    /// Starts listening; returns when the port is known.
    func start() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        params.acceptLocalOnly = true
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params)
        listener = l
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = Once()
            l.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.port = l.port?.rawValue ?? 0
                    once.run { cont.resume() }
                case .failed(let e):
                    once.run { cont.resume(throwing: e) }
                case .cancelled:
                    once.run { cont.resume(throwing: CancellationError()) }
                default: break
                }
            }
            l.start(queue: queue)
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for c in self.connections.values { c.cancel() }
            self.connections.removeAll()
        }
    }

    private func accept(_ c: NWConnection) {
        // Loopback peers only.
        if case let .hostPort(host, _) = c.endpoint {
            let h = "\(host)"
            if !(h == "127.0.0.1" || h == "::1" || h.hasPrefix("127.") || h == "localhost") { c.cancel(); return }
        }
        let id = ObjectIdentifier(c)
        connections[id] = c
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.connections[id] = nil   // already on `queue`
            default: break
            }
        }
        c.start(queue: queue)
        readRequest(c, buffer: Data())
    }

    private func readRequest(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                self.handle(c, header: buf.subdata(in: buf.startIndex..<end.lowerBound))
            } else if buf.count > 16_384 || done || error != nil {
                c.cancel()
            } else {
                self.readRequest(c, buffer: buf)
            }
        }
    }

    private func respond(_ c: NWConnection, status: String, headers: [String: String], then: (@Sendable () -> Void)? = nil) {
        var s = "HTTP/1.1 \(status)\r\n"
        for (k, v) in headers { s += "\(k): \(v)\r\n" }
        s += "Connection: close\r\nCache-Control: no-store\r\n\r\n"
        c.send(content: Data(s.utf8), completion: .contentProcessed { _ in
            if let then { then() } else { c.cancel() }
        })
    }

    private func handle(_ c: NWConnection, header: Data) {
        let text = String(decoding: header, as: UTF8.self)
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { respond(c, status: "400 Bad Request", headers: ["Content-Length": "0"]); return }
        let method = String(first[0]), target = String(first[1])
        var fields: [String: String] = [:]
        for l in lines {
            guard let i = l.firstIndex(of: ":") else { continue }
            fields[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        guard (method == "GET" || method == "HEAD"), target == path else {
            respond(c, status: "404 Not Found", headers: ["Content-Length": "0"])
            return
        }
        let selfCheck = fields[Self.selfCheckHeader] != nil
        var start: Int64 = 0, end: Int64 = fileSize - 1
        var partial = false
        if let r = fields["range"], r.hasPrefix("bytes=") {
            let spec = r.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
            let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2 {
                if parts[0].isEmpty, let n = Int64(parts[1]) { start = max(0, fileSize - n) }
                else {
                    start = Int64(parts[0]) ?? 0
                    if let e = Int64(parts[1]) { end = min(e, fileSize - 1) }
                }
                partial = true
            }
            if start > end || start >= fileSize {
                respond(c, status: "416 Range Not Satisfiable", headers: ["Content-Range": "bytes */\(fileSize)", "Content-Length": "0"])
                return
            }
        }
        if !selfCheck { onEvent(.request(range: fields["range"], head: method == "HEAD")) }
        var headers = [
            "Content-Type": "application/octet-stream",
            "Content-Length": "\(end - start + 1)",
            "Accept-Ranges": "bytes",
        ]
        if partial { headers["Content-Range"] = "bytes \(start)-\(end)/\(fileSize)" }
        let status = partial ? "206 Partial Content" : "200 OK"
        if method == "HEAD" { respond(c, status: status, headers: headers); return }
        guard let fh = try? FileHandle(forReadingFrom: file) else {
            respond(c, status: "500 Internal Server Error", headers: ["Content-Length": "0"])
            return
        }
        respond(c, status: status, headers: headers) { [weak self, start, end] in
            try? fh.seek(toOffset: UInt64(start))
            self?.pump(c, fh: fh, offset: start, end: end, count: !selfCheck)
        }
    }

    /// Sends 256 KB at a time, next chunk only after the previous one left (back-pressure).
    private func pump(_ c: NWConnection, fh: FileHandle, offset: Int64, end: Int64, count: Bool) {
        let n = Int(min(256 * 1024, end - offset + 1))
        guard n > 0, let chunk = try? fh.read(upToCount: n), !chunk.isEmpty else {
            try? fh.close()
            c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
            return
        }
        c.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil { try? fh.close(); c.cancel(); return }
            let next = offset + Int64(chunk.count)
            if count {
                self.sentTotal += Int64(chunk.count)
                self.maxEnd = max(self.maxEnd, next)
                self.onEvent(.bytes(sent: min(self.sentTotal, self.fileSize), total: self.fileSize))
                if !self.finished && self.maxEnd >= self.fileSize {
                    self.finished = true
                    self.onEvent(.finished)
                }
            }
            self.pump(c, fh: fh, offset: next, end: end, count: count)
        })
    }
}

/// Runs a block once (thread-safe).
final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func run(_ f: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if !done { done = true; f() }
    }
}
