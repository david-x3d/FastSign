import Foundation
import Network
import Security

/// Serves one file, the flash signer's IPA (FlashApp), or a zip built on the fly over the signed folder (VirtualZipBody), on
/// http://127.0.0.1:<random port>/<token>/<name>. Loopback only, GET/HEAD with Range and
/// Content-Length, 404 for everything else, counts bytes. Not reachable from the network: the listener is bound to
/// 127.0.0.1 and refuses non-loopback peers.
final class LocalServer: @unchecked Sendable {
    enum Event: Sendable {
        case request(range: String?, head: Bool)
        case bytes(sent: Int64, total: Int64)       // cumulative bytes of the file sent (all requests)
        case finished                               // every byte of the file has been sent at least once
        case failed(String)                         // the body couldn't be read (a served file changed)
    }

    private(set) var body: ServedBody
    var fileSize: Int64 { body.size }
    let token: String
    let name: String
    private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "dev.fastsign.server")
    /// A read can wait for a part that is still being signed, which mustn't hold up other requests.
    private let reads = DispatchQueue(label: "dev.fastsign.server.reads", qos: .userInitiated, attributes: .concurrent)
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var sentTotal: Int64 = 0
    private var coverage = ByteCoverage()
    private var finished = false
    private let onEvent: @Sendable (Event) -> Void

    static let selfCheckHeader = "x-fastsign-selfcheck"

    init(body: ServedBody, name: String, onEvent: @escaping @Sendable (Event) -> Void) {
        self.body = body
        self.name = name
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        token = bytes.hexString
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
        let listener = try NWListener(using: params)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.port = listener.port?.rawValue ?? 0
                    once.run { continuation.resume() }
                case .failed(let error):
                    once.run { continuation.resume(throwing: error) }
                case .cancelled:
                    once.run { continuation.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for connection in self.connections.values { connection.cancel() }
            self.connections.removeAll()
        }
    }

    /// Another body for the same address, before anyone has asked for the first.
    func replace(_ body: ServedBody) { queue.sync { self.body = body } }

    private func accept(_ connection: NWConnection) {
        // Loopback peers only.
        if case let .hostPort(host, _) = connection.endpoint {
            let peer = "\(host)"
            if !(peer == "127.0.0.1" || peer == "::1" || peer.hasPrefix("127.") || peer == "localhost") { connection.cancel(); return }
        }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.connections[id] = nil   // already on `queue`
            default: break
            }
        }
        connection.start(queue: queue)
        readRequest(connection, buffer: Data())
    }

    private func readRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.handle(connection, header: buffer.subdata(in: buffer.startIndex..<end.lowerBound))
            } else if buffer.count > 16_384 || done || error != nil {
                connection.cancel()
            } else {
                self.readRequest(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, status: String, headers: [String: String], then: (@Sendable () -> Void)? = nil) {
        var response = "HTTP/1.1 \(status)\r\n"
        for (name, value) in headers { response += "\(name): \(value)\r\n" }
        response += "Connection: close\r\nCache-Control: no-store\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            if let then { then() } else { connection.cancel() }
        })
    }

    private func handle(_ connection: NWConnection, header: Data) {
        let text = String(decoding: header, as: UTF8.self)
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { respond(connection, status: "400 Bad Request", headers: ["Content-Length": "0"]); return }
        let method = String(first[0]), target = String(first[1])
        var fields: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard (method == "GET" || method == "HEAD"), target == path else {
            respond(connection, status: "404 Not Found", headers: ["Content-Length": "0"])
            return
        }
        let selfCheck = fields[Self.selfCheckHeader] != nil
        var start: Int64 = 0, end: Int64 = fileSize - 1
        var partial = false
        if let range = fields["range"], range.hasPrefix("bytes=") {
            let spec = range.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
            let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2 {
                if parts[0].isEmpty, let suffix = Int64(parts[1]) {
                    start = max(0, fileSize - suffix)
                } else {
                    start = Int64(parts[0]) ?? 0
                    if let last = Int64(parts[1]) { end = min(last, fileSize - 1) }
                }
                partial = true
            }
            if start > end || start >= fileSize {
                respond(connection, status: "416 Range Not Satisfiable", headers: ["Content-Range": "bytes */\(fileSize)", "Content-Length": "0"])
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
        if method == "HEAD" { respond(connection, status: status, headers: headers); return }
        respond(connection, status: status, headers: headers) { [weak self, start, end] in
            guard let self else { return }
            queue.async { self.pump(connection, offset: start, end: end, count: !selfCheck) }
        }
    }

    /// Sends 256 KB at a time, next chunk only after the previous one left (back-pressure).
    private func pump(_ connection: NWConnection, offset: Int64, end: Int64, count: Bool) {
        let length = Int(min(256 * 1024, end - offset + 1))
        guard length > 0 else {
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        let body = body
        reads.async { [weak self] in
            let chunk: Data
            do { chunk = try body.read(at: offset, count: length) } catch {
                // Content-Length is already promised: drop the connection rather than send wrong bytes.
                if count { self?.onEvent(.failed("\(error)")) }
                connection.cancel()
                return
            }
            guard let self, !chunk.isEmpty else { connection.cancel(); return }
            queue.async { self.send(chunk, connection, offset: offset, end: end, count: count) }
        }
    }

    private func send(_ chunk: Data, _ connection: NWConnection, offset: Int64, end: Int64, count: Bool) {
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil { connection.cancel(); return }
            let next = offset + Int64(chunk.count)
            if count {
                self.sentTotal += Int64(chunk.count)
                self.coverage.add(offset, next)
                self.onEvent(.bytes(sent: min(self.sentTotal, self.fileSize), total: self.fileSize))
                if !self.finished && self.coverage.covers(self.fileSize) {
                    self.finished = true
                    self.onEvent(.finished)
                }
            }
            self.pump(connection, offset: next, end: end, count: count)
        })
    }
}

/// Runs a block once (thread-safe).
final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func run(_ block: () -> Void) {
        lock.withLock {
            if !done { done = true; block() }
        }
    }
}
