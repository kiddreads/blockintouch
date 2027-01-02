// Java (Web): Minecraft Java as a browser build (Eaglercraft) that the player imports. No JIT: the
// game runs in WebKit, whose own process compiles its JavaScript and WebAssembly.

import CryptoKit
import Foundation

/// One imported browser build: a folder in Documents/Web Builds.
struct WebBuild: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    /// The Minecraft version found in the build ("1.8.8"), or "Unknown".
    var version: String
    var isWasm = false
    /// The page to open, inside the build's folder.
    var entry = "index.html"
    /// The same page with its built-in assets moved to separate files, when there were any.
    var unpacked: String? = nil
    var bytes: Int64 = 0
    var imported = Date()
    /// The build's localStorage prefix: where it keeps its profile and options.
    var namespace = "_eaglercraftX"

    var versionText: String { version == "Unknown" ? "Unknown version" : "Minecraft " + version }

    /// Ids are "<version>~<random>", so an installation can name its version by itself.
    static func versionText(id: String) -> String {
        let version = id.split(separator: "~").first.map(String.init) ?? ""
        return version.isEmpty ? "No client chosen" : version == "Unknown" ? "Web client" : "Minecraft " + version
    }
}

/// A server the player added for one installation.
struct WebServer: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    /// "ws://" or "wss://" for an Eaglercraft server, or "host" / "host:port" for a normal Java one.
    var address: String

    /// A normal Java server, which the game reaches through Blockintouch's relay.
    var isDirect: Bool { !address.lowercased().hasPrefix("ws://") && !address.lowercased().hasPrefix("wss://") }

    init(name: String, address: String) {
        self.name = name
        self.address = address
    }

    /// "host" and port of a direct address; nil when it isn't one.
    var target: (host: String, port: UInt16)? { Self.target(address) }

    static func target(_ address: String) -> (host: String, port: UInt16)? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        var host = text
        var port: UInt16 = 25565
        if text.hasPrefix("["), let end = text.firstIndex(of: "]") {
            host = String(text[text.index(after: text.startIndex)..<end])
            let rest = text[text.index(after: end)...]
            if rest.hasPrefix(":") {
                guard let number = UInt16(rest.dropFirst()) else { return nil }
                port = number
            } else if !rest.isEmpty {
                return nil
            }
        } else if let colon = text.lastIndex(of: ":"), text.firstIndex(of: ":") == colon {
            host = String(text[..<colon])
            guard let number = UInt16(text[text.index(after: colon)...]) else { return nil }
            port = number
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_:"))
        guard !host.isEmpty, port > 0, host.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return (host, port)
    }
}

/// One installation's settings for the web client, kept as JSON in `GameProfile.options["web"]`.
struct WebOptions: Codable, Equatable, Sendable {
    /// The build's own touch screen mode instead of Blockintouch's controls.
    var gameControls = false
    /// Blockintouch maps game controllers; off leaves them to the build.
    var mapController = true
    /// A Block button beside Attack, for the 1.8 and 1.5 builds, where swords block.
    var blockButton = true
    /// 0 keeps the game's own setting.
    var renderDistance = 0
    var maxFps = 0
    var servers: [WebServer] = []
    /// A server to join as the game starts.
    var joinServer: UUID? = nil
    /// The relay for shared worlds (Eaglercraft's "LAN" worlds), typed in by the player.
    var relay = ""
    var debugLogs = false
    var showStats = false
    var allowFiles = false
    var backup = true
    var hideHomeBar = true
    var useUnpacked = true

    static let key = "web"

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            if let found = try? c.decode(T.self, forKey: key) { value = found }
        }
        get(.gameControls, &gameControls)
        get(.mapController, &mapController)
        get(.blockButton, &blockButton)
        get(.renderDistance, &renderDistance)
        get(.maxFps, &maxFps)
        servers = (try? c.decode(LossyArray<WebServer>.self, forKey: .servers).elements) ?? []
        joinServer = try? c.decode(UUID.self, forKey: .joinServer)
        get(.relay, &relay)
        get(.debugLogs, &debugLogs)
        get(.showStats, &showStats)
        get(.allowFiles, &allowFiles)
        get(.backup, &backup)
        get(.hideHomeBar, &hideHomeBar)
        get(.useUnpacked, &useUnpacked)
    }

    init(profile: GameProfile) {
        let stored = profile.options[Self.key]?.data(using: .utf8)
        self = stored.flatMap { try? JSONDecoder().decode(WebOptions.self, from: $0) } ?? WebOptions()
    }

    var encoded: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static func newToken() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    /// The part of an installation's page and relay addresses that other apps on this iPad can't
    /// guess. It stays the same, so a server address kept by the game keeps working.
    static func token(for profile: UUID) -> String {
        struct Secret: Codable { var secret: String }
        let secret = JSONStore.read(Secret.self, from: "web-secret.json")?.secret ?? {
            let made = newToken() + newToken()
            JSONStore.write(Secret(secret: made), to: "web-secret.json")
            return made
        }()
        let code = HMAC<SHA256>.authenticationCode(for: Data(profile.uuidString.utf8), using: SymmetricKey(data: Data(secret.utf8)))
        return code.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
