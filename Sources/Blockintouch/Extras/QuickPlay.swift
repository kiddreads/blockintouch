// "Play this world" and "play on this server": which engines can open one directly at launch, and
// how the choice travels with the installation for that one launch.

import Foundation

enum QuickPlay {
    /// Launch-only keys in GameProfile.options. ProfileStore never saves them.
    static let prefix = "quick."
    static let serverKey = "quick.server"
    static let worldKey = "quick.world"

    enum Target: Equatable, Sendable {
        case server(String)
        /// A folder name in saves/.
        case world(String)
    }

    /// Horizon takes the game's own arguments; Geode hands them to Minecraft. Classic Java (the
    /// built-in Amethyst) has no way to pass them.
    static func supports(_ engine: EngineKind, minecraft: String, world: Bool) -> Bool {
        switch engine {
        case .horizon: true
        // joining works in every version; opening a world came with Minecraft 1.20
        case .geode: !world || minecraft.compare("1.20", options: .numeric) != .orderedAscending
        default: false
        }
    }

    /// The installation as it is launched this once.
    static func profile(_ profile: GameProfile, opening target: Target) -> GameProfile {
        var copy = stripped(profile)
        switch target {
        case .server(let address): copy.options[serverKey] = address
        case .world(let folder): copy.options[worldKey] = folder
        }
        return copy
    }

    static func stripped(_ profile: GameProfile) -> GameProfile {
        var copy = profile
        copy.options = copy.options.filter { !$0.key.hasPrefix(prefix) }
        return copy
    }
}
