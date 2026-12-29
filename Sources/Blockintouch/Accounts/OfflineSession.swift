// Offline play: the last good Minecraft profile of each account, kept so singleplayer works
// without a network. Profiles only: no tokens are ever written here.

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
    var isOffline: Bool { network?.isOnline == false }

    /// The session for singleplayer without a network, from the profile saved at the last sign-in.
    func offlineSession(for account: MinecraftAccount) throws -> GameSession {
        guard let cached = OfflineProfiles.profile(for: account.uuid) else {
            throw BlockintouchError.message(
                "You’re offline, and this account has no saved profile yet. Connect to the internet and play once; after that singleplayer works offline.")
        }
        return .offline(cached)
    }
}
