// Offline play: the last good Minecraft profile of each account, kept so singleplayer works
// without a network. Profiles only: no tokens are ever written here.

import CryptoKit
import Foundation

struct CachedProfile: Codable, Equatable, Sendable {
    var name: String
    var uuid: String
    var skinURL: String?
    var xuid: String?
    var saved: Date = Date()
}

/// AppPaths.state/offline-profiles.json, keyed by account UUID.
enum OfflineProfiles {
    private static let file = "offline-profiles.json"

    private static var all: [String: CachedProfile] {
        JSONStore.read([String: CachedProfile].self, from: file) ?? [:]
    }

    static func profile(for uuid: String) -> CachedProfile? { all[uuid] }

    static func remember(_ profile: CachedProfile) {
        var stored = all
        stored[profile.uuid] = profile
        JSONStore.write(stored, to: file)
    }

    static func forget(_ uuid: String) {
        var stored = all
        guard stored.removeValue(forKey: uuid) != nil else { return }
        JSONStore.write(stored, to: file)
    }
}

extension GameSession {
    /// Stands in for a Minecraft token offline. Horizon needs a non-empty token and user_type
    /// "msa"; singleplayer never checks it (only servers and Mojang's services do).
    static let offlineToken = "0"

    var isOffline: Bool { access_token == Self.offlineToken }

    static func offline(_ profile: CachedProfile) -> GameSession {
        GameSession(name: profile.name, uuid: profile.uuid, access_token: offlineToken, xuid: profile.xuid)
    }
}

extension MinecraftAccount {
    /// Why a name can't be used for an offline account; nil when it can.
    static func offlineNameProblem(_ name: String, among accounts: [MinecraftAccount]) -> String? {
        if !(3...16).contains(name.count) { return "Use 3 to 16 characters." }
        if !name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) {
            return "Use only letters A–Z, numbers and _."
        }
        if accounts.contains(where: { $0.isOffline && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return "There’s already an offline account with this name."
        }
        return nil
    }

    /// Java's UUID for an offline player: version 3 from MD5("OfflinePlayer:<name>"), written
    /// without dashes like the Mojang profile ids in `uuid`.
    static func offlineUUID(for name: String) -> String {
        var bytes = Array(Insecure.MD5.hash(data: Data("OfflinePlayer:\(name)".utf8)))
        bytes[6] = bytes[6] & 0x0f | 0x30
        bytes[8] = bytes[8] & 0x3f | 0x80
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

extension MinecraftAuth.Unreachable {
    /// The request never got through for want of a connection (not a refusal or a server error).
    var isNetworkDown: Bool {
        guard let code else { return false }
        return [.notConnectedToInternet, .timedOut, .cannotFindHost, .cannotConnectToHost,
                .networkConnectionLost, .dnsLookupFailed, .dataNotAllowed,
                .internationalRoamingOff, .callIsActive].contains(code)
    }
}

extension AccountService {
    /// Shown wherever an offline account meets a server address.
    nonisolated static let serversNeedMicrosoft =
        "Online servers need a Microsoft account. Offline accounts play singleplayer and LAN."
    nonisolated static let offlineNeedsOwner =
        "Offline accounts need a Microsoft account that owns Java Edition signed in on this device."

    var isOffline: Bool { network?.isOnline == false }

    /// A Microsoft account on this device owns the game; offline accounts play under it.
    var hasJavaOwner: Bool { accounts.contains { !$0.isOffline && $0.ownsJava } }

    func canPlayJava(_ account: MinecraftAccount) -> Bool {
        account.isOffline ? hasJavaOwner : account.ownsJava
    }

    /// The session for singleplayer without a network, from the profile saved at the last sign-in.
    func offlineSession(for account: MinecraftAccount) throws -> GameSession {
        guard let cached = OfflineProfiles.profile(for: account.uuid) else {
            throw BlockintouchError.message(
                "You’re offline, and this account has no saved profile yet. Connect to the internet and play once; after that singleplayer works offline.")
        }
        return .offline(cached)
    }
}
