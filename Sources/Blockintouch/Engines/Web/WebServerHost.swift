// A small server on the iPad's own loopback address, for one page: the imported build. It serves the
// build's files with the headers that allow SharedArrayBuffer (WebKit ignores them on custom URL
// schemes) and upgrades to WebSockets for the Java server relay. Every address carries a secret
// token, so nothing else on the iPad can use it.

import CryptoKit
import Foundation
import Network

final class WebServerHost: @unchecked Sendable {
    /// Saves belong to the page's origin, which includes the port: it must never change.
    static let standardPort: UInt16 = 47625
    static let shared = WebServerHost()

    struct Mount: @unchecked Sendable {
        /// The build's folder; nil serves only the empty page used to reach the saves.
        var folder: URL?
        var relay: WebRelay.Config?
    }

    var log: (String) -> Void = { _ in }
    let port: UInt16
    private let queue = DispatchQueue(label: "net.blockintouch.web.server")
    private var listener: NWListener?
    private var waiting: [CheckedContinuation<Void, Error>] = [] // callers of the start in progress
    private var mounts: [String: Mount] = [:]
    private var sessions: [ObjectIdentifier: (token: String, session: WebRelay)] = [:]

    init(port: UInt16 = WebServerHost.standardPort) { self.port = port }

    var origin: String { "http://127.0.0.1:\(port)" }
    func url(_ token: String, _ path: String) -> URL {
        let escaped = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return URL(string: "\(origin)/\(token)/\(escaped)")!
    }
    /// The address a game server list holds for a Java server reached through the relay.
    func relayAddress(_ token: String, host: String, port target: UInt16) -> String {
        let name = host.contains(":") ? "[\(host)]" : host
        return "ws://127.0.0.1:\(port)/\(token)/mc/\(name):\(target)"
    }

    func mount(_ token: String, _ mount: Mount) {
        queue.sync { mounts[token] = mount }
    }

    func unmount(_ token: String) {
        queue.sync {
            mounts[token] = nil
            for (key, entry) in sessions where entry.token == token {
                entry.session.close()
                sessions[key] = nil
            }
        }
    }

    /// Starts listening, or does nothing when already listening. Fails when the port is taken.
    /// Callers during a start all wait for that one.
    func start() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { self.listen(done) }
        }
    }

    private func listen(_ done: CheckedContinuation<Void, Error>) {
        if listener?.state == .ready { return done.resume() }
        waiting.append(done)
        guard waiting.count == 1 else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        listener?.cancel()
        let next: NWListener
        do { next = try NWListener(using: parameters) } catch { return started(.failure(error)) }
        listener = next
        next.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        next.stateUpdateHandler = { [weak self, weak next] state in
            guard let self, let next, self.listener === next else { return }
            switch state {
            case .ready: self.started(.success(()))
            case .failed(let error), .waiting(let error):
                self.log("Local server: \(error)")
                next.cancel()
                self.listener = nil
                self.started(.failure(BlockintouchError.message(
                    "Java (Web) couldn't start: something else on this iPad is using its local port. Restart Blockintouch and try again.")))
            default: break
            }
        }
        next.start(queue: queue)
    }

    private func started(_ result: Result<Void, Error>) {
        let all = waiting
        waiting = []
        all.forEach { $0.resume(with: result) }
    }

    // MARK: - requests

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 << 10) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.answer(connection, head: String(decoding: buffer[..<end.lowerBound], as: UTF8.self),
                            rest: Data(buffer[end.upperBound...]))
            } else if error != nil || complete || buffer.count > 32 << 10 {
                connection.cancel()
            } else {
                self.read(connection, buffer)
            }
        }
    }

    private func answer(_ connection: NWConnection, head: String, rest: Data) {
        var lines = head.components(separatedBy: "\r\n")
        let request = lines.removeFirst().split(separator: " ")
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // the Host check keeps out pages that point their own domain at 127.0.0.1
        guard request.count >= 2, request[0] == "GET" || request[0] == "HEAD", headers["host"] == "127.0.0.1:\(port)" else {
            return refuse(connection, "400 Bad Request")
        }
        var path = String(request[1].prefix { $0 != "?" && $0 != "#" }.dropFirst())
        guard let slash = path.firstIndex(of: "/"), let mount = mounts[String(path[..<slash])] else {
            return refuse(connection, "404 Not Found")
        }
        let token = String(path[..<slash])
        path = String(path[path.index(after: slash)...])

        if headers["upgrade"]?.lowercased() == "websocket" {
            guard path.hasPrefix("mc/"), let config = mount.relay, headers["origin"] == origin,
                  let key = headers["sec-websocket-key"],
                  let decoded = String(path.dropFirst(3)).removingPercentEncoding,
                  let target = WebServer.target(decoded), config.allows(target.host, target.port) else {
                return refuse(connection, "403 Forbidden")
            }
            upgrade(connection, key: key, rest: rest, token: token, config: config, host: target.host, port: target.port)
            return
        }
        let headOnly = request[0] == "HEAD"
        if path == "__prepare" {
            return send(connection, body: Data("<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body></body></html>".utf8),
                        type: "text/html; charset=utf-8", headOnly: headOnly)
        }
        guard let folder = mount.folder, let decoded = path.removingPercentEncoding, let safe = Self.safePath(decoded),
              case let file = folder.appendingPathComponent(safe),
              file.resolvingSymlinksInPath().path.hasPrefix(folder.resolvingSymlinksInPath().path + "/"),
              let body = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            return refuse(connection, "404 Not Found")
        }
        send(connection, body: body, type: Self.mimeType(file.pathExtension), headOnly: headOnly)
    }

    static func safePath(_ path: String) -> String? {
        let parts = path.split(separator: "/").filter { $0 != "." }
        guard !parts.isEmpty, !parts.contains(".."), !path.contains("\\"), !path.contains("\0") else { return nil }
        return parts.joined(separator: "/")
    }

    static func mimeType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": "text/html; charset=utf-8"
        case "js", "mjs": "text/javascript; charset=utf-8"
        case "wasm": "application/wasm"
        case "json": "application/json"
        case "css": "text/css"
        case "txt", "lang": "text/plain; charset=utf-8"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "ico": "image/x-icon"
        case "ogg": "audio/ogg"
        case "mp3": "audio/mpeg"
        default: "application/octet-stream"
        }
    }

    private static let isolation = "Cross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Embedder-Policy: require-corp\r\n"
        + "Cross-Origin-Resource-Policy: same-origin\r\nCache-Control: no-store\r\nConnection: close\r\n"

    private func refuse(_ connection: NWConnection, _ status: String) {
        let head = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func send(_ connection: NWConnection, body: Data, type: String, headOnly: Bool) {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n\(Self.isolation)\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil || headOnly { connection.cancel() } else { self?.send(connection, rest: body) }
        })
    }

    /// In slices, so a large file is never copied into memory whole.
    private func send(_ connection: NWConnection, rest: Data) {
        guard !rest.isEmpty else {
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        let chunk = rest.prefix(1 << 20)
        connection.send(content: Data(chunk), completion: .contentProcessed { [weak self] error in
            if error != nil { connection.cancel() } else { self?.send(connection, rest: rest.dropFirst(chunk.count)) }
        })
    }

    private func upgrade(_ connection: NWConnection, key: String, rest: Data, token: String,
                         config: WebRelay.Config, host: String, port target: UInt16) {
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        let socket = WebSocketPeer(connection: connection)
        let session = WebRelay(socket: socket, host: host, port: target, config: config, queue: queue, log: log)
        let id = ObjectIdentifier(session)
        sessions[id] = (token, session)
        session.onEnd = { [weak self] in self?.sessions[id] = nil }
        socket.start(with: rest)
    }
}

/// The server side of one WebSocket (RFC 6455), on the server's queue.
final class WebSocketPeer {
    var onMessage: (Data, _ isText: Bool) -> Void = { _, _ in }
    var onClose: () -> Void = {}
    private let connection: NWConnection
    private var buffer = Data()
    private var message = Data()
    private var messageIsText = false
    private var closed = false
    private static let limit = 4 << 20

    init(connection: NWConnection) { self.connection = connection }

    func start(with early: Data) {
        buffer = early
        drain()
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            if let data { self.buffer.append(data); self.drain() }
            if error != nil || complete { self.close() } else { self.receive() }
        }
    }

    private func drain() {
        while !closed {
            let bytes = [UInt8](buffer.prefix(14))
            guard bytes.count >= 2 else { return }
            let final = bytes[0] & 0x80 != 0, opcode = bytes[0] & 0x0f, masked = bytes[1] & 0x80 != 0
            var length = Int(bytes[1] & 0x7f), header = 2
            if length == 126 {
                guard bytes.count >= 4 else { return }
                length = Int(bytes[2]) << 8 | Int(bytes[3])
                header = 4
            } else if length == 127 {
                guard bytes.count >= 10 else { return }
                length = bytes[2..<10].reduce(0) { $0 << 8 | Int($1) }
                header = 10
            }
            // clients must mask
            guard masked, length >= 0, length <= Self.limit, message.count + length <= Self.limit else { return close() }
            guard buffer.count >= header + 4 + length else { return }
            var payload = [UInt8](buffer.dropFirst(header).prefix(4 + length))
            let mask = Array(payload.prefix(4))
            payload.removeFirst(4)
            for index in payload.indices { payload[index] ^= mask[index & 3] }
            buffer = Data(buffer.dropFirst(header + 4 + length))
            switch opcode {
            case 0x0, 0x1, 0x2:
                if opcode != 0 { message = Data(); messageIsText = opcode == 0x1 }
                message.append(contentsOf: payload)
                if final {
                    let done = message
                    message = Data()
                    onMessage(done, messageIsText)
                }
            case 0x8: close()
            case 0x9: write(0xA, Data(payload))
            default: break
            }
        }
    }

    func send(_ data: Data) { write(0x2, data) }
    func send(text: String) { write(0x1, Data(text.utf8)) }

    private func write(_ opcode: UInt8, _ payload: Data) {
        guard !closed else { return }
        var frame = Data([0x80 | opcode])
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count < 0x10000 {
            frame.append(126)
            frame.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 0xff)])
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) { frame.append(UInt8(truncatingIfNeeded: payload.count >> shift)) }
        }
        frame.append(payload)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.close() }
        })
    }

    func close() {
        guard !closed else { return }
        closed = true
        connection.send(content: Data([0x88, 0x00]), completion: .contentProcessed { [connection] _ in connection.cancel() })
        onClose()
    }
}
