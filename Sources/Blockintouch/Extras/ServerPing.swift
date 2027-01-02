// The question Minecraft's multiplayer list asks a Java server (the "server list ping"): its message
// of the day, players, version, icon and how long the answer takes.

import Foundation
import Network

struct ServerStatus: Equatable, Sendable {
    var motd = ""
    var online = 0
    var max = 0
    var version = ""
    var icon: Data?
    /// Milliseconds.
    var latency: Int?
}

/// The protocol's bytes, without any networking.
enum ServerPingProtocol {
    static func varInt(_ value: Int32) -> [UInt8] {
        var v = UInt32(bitPattern: value)
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }

    /// Nil while more bytes are needed; throws on a number longer than five bytes.
    static func readVarInt(_ bytes: [UInt8], _ at: inout Int) throws -> Int32? {
        var value: UInt32 = 0
        for i in 0..<5 {
            guard at < bytes.count else { return nil }
            let byte = bytes[at]
            at += 1
            value |= UInt32(byte & 0x7F) << (7 * i)
            if byte & 0x80 == 0 { return Int32(bitPattern: value) }
        }
        throw BlockintouchError.message("That isn’t a Minecraft server.")
    }

    static func packet(_ body: [UInt8]) -> [UInt8] { varInt(Int32(body.count)) + body }

    /// Handshake (state: status) followed by the status request.
    static func hello(host: String, port: UInt16) -> Data {
        let name = Array(host.utf8)
        var body: [UInt8] = [0x00]
        body += varInt(-1) // "whatever version you are"
        body += varInt(Int32(name.count)) + name
        body += [UInt8(port >> 8), UInt8(port & 0xFF)]
        body += varInt(1)
        return Data(packet(body) + packet([0x00]))
    }

    static let ping = Data(packet([0x01, 0, 0, 0, 0, 0, 0, 0, 7]))

    /// The first whole packet in `bytes`: its body and how much it took. Nil while incomplete.
    static func packet(in bytes: [UInt8]) throws -> (body: [UInt8], used: Int)? {
        var at = 0
        guard let length = try readVarInt(bytes, &at) else { return nil }
        guard length > 0, length <= 2 << 20 else { throw BlockintouchError.message("That isn’t a Minecraft server.") }
        guard bytes.count - at >= Int(length) else { return nil }
        return (Array(bytes[at..<(at + Int(length))]), at + Int(length))
    }

    static func status(fromResponse body: [UInt8]) throws -> ServerStatus {
        var at = 0
        guard try readVarInt(body, &at) == 0, let size = try readVarInt(body, &at), size >= 0,
              Int(size) <= body.count - at,
              let json = try? JSONSerialization.jsonObject(with: Data(body[at..<(at + Int(size))])) as? [String: Any] else {
            throw BlockintouchError.message("The server answered with something unreadable.")
        }
        var status = ServerStatus()
        let players = json["players"] as? [String: Any]
        status.online = count(players?["online"])
        status.max = count(players?["max"])
        status.version = plain((json["version"] as? [String: Any])?["name"] as? String ?? "")
        let words = plain(text(json["description"], depth: 0)).split(whereSeparator: \.isWhitespace)
        status.motd = String(words.joined(separator: " ").prefix(160))
        if let icon = json["favicon"] as? String, icon.utf8.count < 100_000, icon.hasPrefix("data:image/png;base64,") {
            status.icon = Data(base64Encoded: String(icon.dropFirst("data:image/png;base64,".count)),
                               options: .ignoreUnknownCharacters)
        }
        return status
    }

    private static func count(_ value: Any?) -> Int {
        guard let number = value as? NSNumber else { return 0 }
        return Int(Swift.max(0, Swift.min(99_999_999, number.doubleValue)))
    }

    /// A chat component: a string, or objects with "text" and "extra".
    private static func text(_ component: Any?, depth: Int) -> String {
        guard depth <= 16 else { return "" }
        switch component {
        case let string as String: return string
        case let list as [Any]: return list.map { text($0, depth: depth + 1) }.joined()
        case let object as [String: Any]:
            return text(object["text"] ?? object["translate"], depth: depth + 1) + text(object["extra"], depth: depth + 1)
        default: return ""
        }
    }

    /// Without the game's colour codes.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "§.", with: "", options: .regularExpression)
    }
}

enum ServerPing {
    struct Unreachable: LocalizedError {
        var errorDescription: String? { "No answer from this server." }
    }

    static func status(of address: String, timeout: TimeInterval = 7) async throws -> ServerStatus {
        guard var target = ServerAddress(address) else { throw Unreachable() }
        let named = target.host
        // as the game does: only an address without its own port may be sent elsewhere
        if target.port == nil || target.port == 25565, !isIP(target.host), let redirect = await redirect(target.host) {
            target.host = redirect.host
            target.port = redirect.port
        }
        let exchange = Exchange(named: named, host: target.host, port: target.port ?? 25565)
        return try await withTaskCancellationHandler {
            try await exchange.run(timeout: timeout)
        } onCancel: {
            exchange.cancel()
        }
    }

    /// The SRV record of the domain, if it has one (the same lookup Java (Web) joins with).
    private static func redirect(_ host: String) async -> (host: String, port: UInt16)? {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.blockintouch.srv")
            queue.async {
                ServiceRecord.resolve("_minecraft._tcp." + host, queue: queue) { continuation.resume(returning: $0) }
            }
        }
    }

    private static func isIP(_ host: String) -> Bool {
        IPv4Address(host) != nil || IPv6Address(host) != nil
    }

    /// One connection: ask, read the answer, time a ping. Everything runs on `queue`.
    private final class Exchange: @unchecked Sendable {
        private let queue = DispatchQueue(label: "com.blockintouch.ping")
        private let connection: NWConnection
        private let hello: Data
        private var buffer: [UInt8] = []
        private var status: ServerStatus?
        private var pingSent: DispatchTime?
        private var continuation: CheckedContinuation<ServerStatus, Error>?
        private var finished = false

        init(named: String, host: String, port: UInt16) {
            hello = ServerPingProtocol.hello(host: named, port: port)
            connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        }

        func run(timeout: TimeInterval) async throws -> ServerStatus {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    if finished {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    self.continuation = continuation
                    connection.stateUpdateHandler = { [weak self] state in
                        switch state {
                        case .ready: self?.begin()
                        case .failed: self?.finish()
                        // refused or unknown name: no point waiting. Anything else (iOS asking about
                        // the local network, say) gets until the timeout
                        case .waiting(let error):
                            switch error {
                            case .posix(.ECONNREFUSED), .dns: self?.finish()
                            default: break
                            }
                        default: break
                        }
                    }
                    connection.start(queue: queue)
                    queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish() }
                }
            }
        }

        func cancel() { queue.async { [self] in finish() } }

        private func begin() {
            connection.send(content: hello, completion: .contentProcessed { [weak self] error in
                if error != nil { self?.finish() }
            })
            receive()
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { [weak self] data, _, complete, error in
                guard let self, !finished else { return }
                if let data { buffer += data }
                do {
                    while !finished, let next = try ServerPingProtocol.packet(in: buffer) {
                        buffer.removeFirst(next.used)
                        try take(next.body)
                    }
                } catch {
                    finish()
                    return
                }
                if complete || error != nil || buffer.count > 3 << 20 { finish() } else if !finished { receive() }
            }
        }

        private func take(_ body: [UInt8]) throws {
            if status == nil {
                status = try ServerPingProtocol.status(fromResponse: body)
                pingSent = .now()
                connection.send(content: ServerPingProtocol.ping, completion: .contentProcessed { [weak self] error in
                    if error != nil { self?.finish() }
                })
                // some servers never answer the ping: the status is enough then
                queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.finish() }
            } else {
                if body.first == 0x01, let pingSent {
                    status?.latency = Int((DispatchTime.now().uptimeNanoseconds - pingSent.uptimeNanoseconds) / 1_000_000)
                }
                finish()
            }
        }

        private func finish() {
            guard !finished else { return }
            finished = true
            connection.stateUpdateHandler = nil
            connection.cancel()
            if let status { continuation?.resume(returning: status) }
            else { continuation?.resume(throwing: Unreachable()) }
            continuation = nil
        }
    }
}
