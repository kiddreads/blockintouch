// The relay: Eaglercraft's WebSocket protocol on one side, a normal Java server on the other. The
// Microsoft login (session join and encryption) happens here, in Swift: the page never sees a token.
// Protocol facts follow EaglercraftX's public server software (EaglerXServer) and ViaProxy's login.

import dnssd
import Foundation
import Network

/// Lives on the server's queue.
final class WebRelay: @unchecked Sendable {
    struct Login: Sendable {
        var name: String?
        var uuid: String?
        /// Nil for offline accounts, which only offline-mode servers accept.
        var accessToken: String?
    }

    struct Config {
        /// Only the servers the player added: the page must not be able to sign in anywhere else.
        var allows: @Sendable (String, UInt16) -> Bool
        /// Who to log in as; asked once per connection.
        var login: @Sendable () async throws -> Login
        var sessionJoin = URL(string: "https://sessionserver.mojang.com/session/minecraft/join")!
    }

    /// 1.8.x and 1.12.2, the protocols the browser clients speak.
    static let protocols: Set<Int> = [47, 340]

    var onEnd: () -> Void = {}
    private let socket: WebSocketPeer
    private let host: String
    private let port: UInt16
    private let config: Config
    private let queue: DispatchQueue
    private let log: (String) -> Void
    private var server: JavaConnection?

    private enum Stage { case hello, login, joining, profile, play, ended }
    private var stage = Stage.hello
    private var version = 47
    private var handshake = 2
    private var pending: [Data] = []
    private var pendingBytes = 0

    init(socket: WebSocketPeer, host: String, port: UInt16, config: Config, queue: DispatchQueue,
         log: @escaping (String) -> Void) {
        self.socket = socket
        self.host = host
        self.port = port
        self.config = config
        self.queue = queue
        self.log = log
        socket.onMessage = { [weak self] data, isText in self?.received(data, isText: isText) }
        socket.onClose = { [weak self] in self?.close() }
    }

    func close() {
        guard stage != .ended else { return }
        stage = .ended
        server?.close()
        server = nil
        socket.close()
        onEnd()
    }

    // MARK: - from the game

    private func received(_ data: Data, isText: Bool) {
        switch stage {
        case .hello:
            if isText {
                if String(decoding: data, as: UTF8.self).lowercased() == "accept: motd" { sendStatus() } else { close() }
            } else {
                hello(data)
            }
        case .login:
            var reader = PacketReader(data)
            guard !isText, reader.byte() == 0x04, let username = reader.shortString() else { return close() }
            join(username: username)
        case .joining:
            break
        case .profile:
            guard !isText else { return }
            if data.first == 0x08 {
                socket.send(Data([0x09]))
                stage = .play
                pending.forEach { socket.send($0) }
                pending = []
            }
        case .play:
            guard !isText, !isEaglerMessage(data) else { return }
            server?.send(data)
        case .ended:
            break
        }
    }

    /// CLIENT_VERSION: the handshake versions and Minecraft protocols the game offers.
    private func hello(_ data: Data) {
        var reader = PacketReader(data)
        guard reader.byte() == 0x01, let marker = reader.byte() else { return close() }
        var handshakes: [Int] = [], games: [Int] = []
        if marker == 1 { // the oldest form: one Minecraft protocol
            handshakes = [1]
            if let game = reader.byte() { games = [Int(game)] }
        } else {
            for _ in 0..<min(Int(reader.short() ?? 0), 16) { if let value = reader.short() { handshakes.append(Int(value)) } }
            for _ in 0..<min(Int(reader.short() ?? 0), 64) { if let value = reader.short() { games.append(Int(value)) } }
        }
        guard let chosen = [2, 3].first(where: handshakes.contains), let game = games.first(where: Self.protocols.contains) else {
            deny("Blockintouch’s relay supports 1.8 and 1.12.2 servers with a newer client build.", versionMismatch: true)
            return
        }
        handshake = chosen
        version = game
        var out = PacketWriter()
        out.byte(0x02)
        out.short(UInt16(chosen))
        out.short(UInt16(game))
        out.shortString("Blockintouch")
        out.shortString("1.0")
        out.byte(0) // no password
        out.short(0)
        socket.send(out.data)
        stage = .login
    }

    private func isEaglerMessage(_ data: Data) -> Bool {
        var reader = PacketReader(data)
        guard reader.varInt() == (version == 47 ? 0x17 : 0x09), let channel = reader.string() else { return false }
        return channel.hasPrefix("EAG|")
    }

    private func deny(_ message: String, versionMismatch: Bool = false) {
        log("Relay: \(message)")
        var out = PacketWriter()
        if versionMismatch {
            out.byte(0x03)
            out.short(2); out.short(2); out.short(3)
            out.short(2); out.short(47); out.short(340)
        } else {
            out.byte(0x06)
        }
        let json = (try? JSONSerialization.data(withJSONObject: ["text": message])).map { String(decoding: $0, as: UTF8.self) }
        if versionMismatch || handshake == 2 {
            out.shortString(message)
        } else {
            out.longString(json ?? message)
        }
        socket.send(out.data)
        close()
    }

    /// A disconnect once the game is in: the server's own message, in a play-state packet.
    private func kick(_ reason: String) {
        guard stage == .play else { return deny(reason) }
        var out = PacketWriter()
        out.varInt(version == 47 ? 0x40 : 0x1A)
        let json = (try? JSONSerialization.data(withJSONObject: ["text": reason])) ?? Data()
        out.string(String(decoding: json, as: UTF8.self))
        socket.send(out.data)
        close()
    }

    // MARK: - to the Java server

    private func join(username: String) {
        stage = .joining
        let config = config
        Task { [weak self] in
            let result: Result<Login, Error>
            do { result = .success(try await config.login()) } catch { result = .failure(error) }
            self?.queue.async {
                guard let self, self.stage == .joining else { return }
                switch result {
                case .success(let login): self.connect(login: login, username: login.name ?? username)
                case .failure(let error): self.deny(error.localizedDescription)
                }
            }
        }
    }

    /// Connects where the name's `_minecraft._tcp` record points, when it has one.
    private func open(then body: @escaping (JavaConnection) -> Void) {
        let start = { [weak self] (target: (host: String, port: UInt16)) in
            guard let self, self.stage == .joining else { return }
            let connection = JavaConnection(host: target.host, port: target.port, queue: self.queue)
            self.server = connection
            body(connection)
        }
        // only a name without a port of its own is looked up
        guard port == 25565, host.contains(where: \.isLetter), !host.contains(":"), host != "localhost",
              !host.hasSuffix(".local") else { return start((host, port)) }
        ServiceRecord.resolve("_minecraft._tcp." + host, queue: queue) { [host, port] found in start(found ?? (host, port)) }
    }

    private func connect(login: Login, username: String) {
        open { [weak self] connection in
            self?.start(connection, login: login, username: username)
        }
    }

    private func start(_ connection: JavaConnection, login: Login, username: String) {
        connection.onClose = { [weak self] message in
            guard let self, self.stage != .ended else { return }
            self.kick(message ?? "The server closed the connection.")
        }
        connection.onPacket = { [weak self] packet in self?.loginPacket(packet, login: login, username: username) }
        var hello = PacketWriter()
        hello.varInt(0x00)
        hello.varInt(version)
        hello.string(host)
        hello.short(port)
        hello.varInt(2)
        connection.send(hello.data)
        var start = PacketWriter()
        start.varInt(0x00)
        start.string(username)
        connection.send(start.data)
    }

    private func loginPacket(_ packet: Data, login: Login, username: String) {
        var reader = PacketReader(packet)
        switch reader.varInt() {
        case 0x00:
            deny(Self.plainText(json: reader.string() ?? "") ?? "The server refused the connection.")
        case 0x01:
            guard let serverID = reader.string(), let key = reader.byteArray(), let verify = reader.byteArray() else {
                return deny("The server sent a login request that couldn't be read.")
            }
            encrypt(serverID: serverID, key: key, verify: verify, login: login)
        case 0x02:
            guard let uuid = reader.string(), let name = reader.string() else { return deny("The server's reply couldn't be read.") }
            loggedIn(uuid: uuid, name: name)
        case 0x03:
            server?.threshold = reader.varInt() ?? -1
        default:
            break
        }
    }

    private func encrypt(serverID: String, key: Data, verify: Data, login: Login) {
        guard let token = login.accessToken, let uuid = login.uuid else {
            return deny("This server checks Microsoft accounts. Sign in with one in Accounts and use it for this installation.")
        }
        let secret = WebCrypto.randomBytes(16)
        let hash = WebCrypto.serverHash([Data(serverID.utf8), secret, key])
        var request = URLRequest(url: config.sessionJoin, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "accessToken": token, "selectedProfile": uuid.replacingOccurrences(of: "-", with: ""), "serverId": hash,
        ])
        URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            self?.queue.async {
                guard let self, self.stage == .joining, let connection = self.server else { return }
                guard error == nil, status == 204 || status == 200 else {
                    let reason = status == 403 ? "Microsoft didn't allow this account to join servers."
                        : status == 429 ? "Too many logins. Wait a minute, then try again."
                        : "Minecraft's sign-in server couldn't be reached."
                    return self.deny(reason)
                }
                do {
                    let publicKey = try WebCrypto.rsaKey(fromSubjectPublicKeyInfo: key)
                    var reply = PacketWriter()
                    reply.varInt(0x01)
                    reply.byteArray(try WebCrypto.rsaEncrypt(secret, key: publicKey))
                    reply.byteArray(try WebCrypto.rsaEncrypt(verify, key: publicKey))
                    connection.send(reply.data)
                    try connection.encrypt(with: secret)
                } catch {
                    self.deny("The encrypted connection couldn't be set up.")
                }
            }
        }.resume()
    }

    private func loggedIn(uuid: String, name: String) {
        let hex = uuid.replacingOccurrences(of: "-", with: "")
        guard hex.count == 32, let most = UInt64(hex.prefix(16), radix: 16), let least = UInt64(hex.suffix(16), radix: 16) else {
            return deny("The server's reply couldn't be read.")
        }
        var out = PacketWriter()
        out.byte(0x05)
        out.shortString(name)
        out.long(most)
        out.long(least)
        socket.send(out.data)
        stage = .profile
        log("Relay: joined \(host):\(port) (protocol \(version))")
        server?.onPacket = { [weak self] packet in self?.playPacket(packet) }
    }

    private func playPacket(_ packet: Data) {
        var reader = PacketReader(packet)
        // 1.8 can change compression during play; the game must not hear of it
        if version == 47, reader.varInt() == 0x46 {
            server?.threshold = reader.varInt() ?? -1
            return
        }
        if stage == .play {
            socket.send(packet)
        } else if stage == .profile {
            pending.append(packet)
            pendingBytes += packet.count
            if pendingBytes > 32 << 20 { close() }
        }
    }

    // MARK: - server list status

    private func sendStatus() {
        stage = .joining
        open { [weak self] connection in self?.askStatus(connection) }
        queue.asyncAfter(deadline: .now() + 8) { [weak self] in self?.close() }
    }

    private func askStatus(_ connection: JavaConnection) {
        connection.onClose = { [weak self] _ in self?.close() }
        connection.onPacket = { [weak self] packet in
            guard let self else { return }
            var reader = PacketReader(packet)
            guard reader.varInt() == 0x00, let json = reader.string() else { return self.close() }
            self.socket.send(text: Self.motd(status: json))
            self.close()
        }
        var hello = PacketWriter()
        hello.varInt(0x00)
        hello.varInt(47)
        hello.string(host)
        hello.short(port)
        hello.varInt(1)
        connection.send(hello.data)
        connection.send(Data([0x00]))
    }

    /// A Java status reply as the answer Eaglercraft's server list expects.
    static func motd(status json: String) -> String {
        let found = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        let players = found?["players"] as? [String: Any]
        let lines = plainText(found?["description"]).components(separatedBy: "\n")
        let reply: [String: Any] = [
            "name": "Blockintouch relay", "brand": "Blockintouch", "vers": "Blockintouch/1.0", "cracked": true,
            "time": Int(Date().timeIntervalSince1970 * 1000), "uuid": "00000000-0000-0000-0000-000000000000", "type": "motd",
            "data": ["cache": false, "motd": Array(lines.prefix(2)), "icon": false, "online": players?["online"] as? Int ?? 0,
                     "max": players?["max"] as? Int ?? 0, "players": [String]()],
        ]
        return (try? JSONSerialization.data(withJSONObject: reply)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static func plainText(json: String) -> String? {
        let object = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
        let text = plainText(object)
        return text.isEmpty ? nil : String(text.prefix(300))
    }

    /// The words of a chat component.
    static func plainText(_ component: Any?, depth: Int = 0) -> String {
        guard depth < 12 else { return "" }
        if let text = component as? String { return text }
        if let list = component as? [Any] { return list.map { plainText($0, depth: depth + 1) }.joined() }
        guard let object = component as? [String: Any] else { return "" }
        var text = object["text"] as? String ?? (object["translate"] as? String ?? "")
        text += plainText(object["extra"], depth: depth + 1)
        return text
    }
}

/// A TCP connection speaking Java's packet framing: length, optional zlib, optional AES.
final class JavaConnection {
    var onPacket: (Data) -> Void = { _ in }
    var onClose: (String?) -> Void = { _ in }
    /// Set by the server's Set Compression; negative is off.
    var threshold = -1
    private let connection: NWConnection
    private var buffer = Data()
    private var encrypter: WebCrypto.Stream?
    private var decrypter: WebCrypto.Stream?
    private var closed = false
    private var connected = false
    private static let limit = 8 << 20

    init(host: String, port: UInt16, queue: DispatchQueue) {
        let options = NWProtocolTCP.Options()
        options.connectionTimeout = 20
        options.noDelay = true
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!,
                                  using: NWParameters(tls: nil, tcp: options))
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.connected = true
            case .failed: self?.fail(nil)
            // refused is final; anything else (the local network prompt, no route yet) gets the time below
            case .waiting(.posix(.ECONNREFUSED)): self?.fail(nil)
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
        queue.asyncAfter(deadline: .now() + 20) { [weak self] in
            if self?.connected == false { self?.fail(nil) }
        }
    }

    /// Everything after this call is encrypted, both ways.
    func encrypt(with secret: Data) throws {
        encrypter = try WebCrypto.Stream(secret: secret, decrypting: false)
        decrypter = try WebCrypto.Stream(secret: secret, decrypting: true)
    }

    func send(_ packet: Data) {
        guard !closed else { return }
        var body = PacketWriter()
        if threshold >= 0 {
            if packet.count >= threshold, let packed = try? WebCrypto.deflate(packet) {
                body.varInt(packet.count)
                body.data.append(packed)
            } else {
                body.varInt(0)
                body.data.append(packet)
            }
        } else {
            body.data = packet
        }
        var frame = PacketWriter()
        frame.varInt(body.data.count)
        frame.data.append(body.data)
        let bytes = encrypter?.apply(frame.data) ?? frame.data
        connection.send(content: bytes, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.fail(nil) }
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            if let data {
                // decrypted as it arrives: encryption only starts between the server's packets
                self.buffer.append(self.decrypter?.apply(data) ?? data)
                self.drain()
            }
            if error != nil || complete { self.fail(nil) } else { self.receive() }
        }
    }

    private func drain() {
        while !closed {
            var reader = PacketReader(buffer)
            guard let length = reader.varInt() else {
                if buffer.count >= 5 { fail("The server sent something that isn't Minecraft.") }
                return
            }
            guard length > 0, length <= Self.limit else { return fail("The server sent something that isn't Minecraft.") }
            guard reader.remaining >= length, var packet = reader.bytes(length) else { return }
            buffer = Data(buffer.suffix(reader.remaining))
            if threshold >= 0 {
                var inner = PacketReader(packet)
                guard let size = inner.varInt(), size >= 0, size <= Self.limit else { return fail(nil) }
                let rest = inner.rest()
                if size == 0 {
                    packet = rest
                } else {
                    guard let opened = try? WebCrypto.inflate(rest, size: size) else { return fail(nil) }
                    packet = opened
                }
            }
            onPacket(packet)
        }
    }

    private func fail(_ message: String?) {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onClose(message ?? (connected ? nil : "The server couldn't be reached."))
    }

    func close() {
        closed = true
        connection.cancel()
    }
}

/// One SRV lookup, through the system resolver.
final class ServiceRecord {
    private var reference: DNSServiceRef?
    private var answer: (((host: String, port: UInt16)?) -> Void)?

    static func resolve(_ name: String, queue: DispatchQueue, answer: @escaping ((host: String, port: UInt16)?) -> Void) {
        let lookup = ServiceRecord()
        lookup.answer = answer
        let context = Unmanaged.passRetained(lookup).toOpaque()
        let callback: DNSServiceQueryRecordReply = { _, _, _, error, _, _, _, length, data, _, context in
            guard let context else { return }
            let lookup = Unmanaged<ServiceRecord>.fromOpaque(context).takeUnretainedValue()
            guard error == kDNSServiceErr_NoError, let data else { return lookup.finish(nil) }
            lookup.finish(ServiceRecord.parse(Data(bytes: data, count: Int(length))))
        }
        guard DNSServiceQueryRecord(&lookup.reference, kDNSServiceFlagsTimeout | kDNSServiceFlagsReturnIntermediates, 0, name,
                                    UInt16(kDNSServiceType_SRV), UInt16(kDNSServiceClass_IN), callback, context) == kDNSServiceErr_NoError,
              let reference = lookup.reference, DNSServiceSetDispatchQueue(reference, queue) == kDNSServiceErr_NoError else {
            return lookup.finish(nil)
        }
        queue.asyncAfter(deadline: .now() + 3) { lookup.finish(nil) }
    }

    /// Answers once, then lets go of the query and of itself.
    private func finish(_ found: (host: String, port: UInt16)?) {
        guard let answer else { return }
        self.answer = nil
        if let reference { DNSServiceRefDeallocate(reference) }
        reference = nil
        Unmanaged.passUnretained(self).release()
        answer(found)
    }

    /// priority, weight, port, then the target as DNS labels.
    static func parse(_ record: Data) -> (host: String, port: UInt16)? {
        var reader = PacketReader(record)
        guard reader.short() != nil, reader.short() != nil, let port = reader.short() else { return nil }
        var labels: [String] = []
        while let length = reader.byte(), length > 0 {
            guard length < 64, let label = reader.bytes(Int(length)) else { return nil }
            labels.append(String(decoding: label, as: UTF8.self))
        }
        guard port > 0, !labels.isEmpty else { return nil }
        return (labels.joined(separator: "."), port)
    }
}

struct PacketReader {
    private let data: Data
    private var index: Data.Index
    init(_ data: Data) {
        self.data = data
        index = data.startIndex
    }
    var remaining: Int { data.endIndex - index }

    mutating func byte() -> UInt8? {
        guard index < data.endIndex else { return nil }
        defer { index += 1 }
        return data[index]
    }
    mutating func bytes(_ count: Int) -> Data? {
        guard count >= 0, count <= remaining else { return nil }
        defer { index += count }
        return Data(data[index..<index + count])
    }
    mutating func rest() -> Data { bytes(remaining) ?? Data() }
    mutating func short() -> UInt16? {
        guard let high = byte(), let low = byte() else { return nil }
        return UInt16(high) << 8 | UInt16(low)
    }
    mutating func varInt() -> Int? {
        var value: UInt32 = 0
        for shift in stride(from: 0, to: 35, by: 7) {
            guard let next = byte() else { return nil }
            value |= UInt32(next & 0x7f) << UInt32(shift)
            if next & 0x80 == 0 { return Int(Int32(bitPattern: value)) }
        }
        return nil
    }
    /// VarInt length, then UTF-8 (Java).
    mutating func string() -> String? {
        guard let length = varInt(), let found = bytes(length) else { return nil }
        return String(data: found, encoding: .utf8)
    }
    /// One-byte length, then ASCII (Eaglercraft).
    mutating func shortString() -> String? {
        guard let length = byte(), let found = bytes(Int(length)) else { return nil }
        return String(data: found, encoding: .utf8)
    }
    mutating func byteArray() -> Data? {
        guard let length = varInt() else { return nil }
        return bytes(length)
    }
}

struct PacketWriter {
    var data = Data()
    mutating func byte(_ value: UInt8) { data.append(value) }
    mutating func short(_ value: UInt16) { data.append(contentsOf: [UInt8(value >> 8), UInt8(value & 0xff)]) }
    mutating func long(_ value: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) { data.append(UInt8(truncatingIfNeeded: value >> UInt64(shift))) }
    }
    mutating func varInt(_ value: Int) {
        var rest = UInt32(bitPattern: Int32(truncatingIfNeeded: value))
        while rest & ~0x7f != 0 {
            data.append(UInt8(rest & 0x7f) | 0x80)
            rest >>= 7
        }
        data.append(UInt8(rest))
    }
    mutating func string(_ value: String) {
        varInt(value.utf8.count)
        data.append(contentsOf: value.utf8)
    }
    mutating func shortString(_ value: String) {
        let bytes = Array(value.utf8.prefix(255))
        data.append(UInt8(bytes.count))
        data.append(contentsOf: bytes)
    }
    mutating func longString(_ value: String) {
        let bytes = Array(value.utf8.prefix(65535))
        short(UInt16(bytes.count))
        data.append(contentsOf: bytes)
    }
    mutating func byteArray(_ value: Data) {
        varInt(value.count)
        data.append(value)
    }
}
