// Shared contracts for Blockintouch. UI code (UI/) and services (Accounts/, Engines/) both build
// against these. Change them only in coordination: both sides depend on the exact names.

import Foundation

/// Which Minecraft a profile plays.
enum GameEdition: String, Codable, CaseIterable, Identifiable, Sendable {
    case bedrock, java
    var id: String { rawValue }
    var title: String { self == .bedrock ? "Bedrock Edition" : "Java Edition" }
}

/// How a profile's game actually runs on the iPad.
enum EngineKind: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Your own Minecraft for iOS IPA, imported and run through LiveContainer (installed alongside).
    case bedrockIPA
    /// Horizon: Minecraft Java 26.4.1 rewritten natively in Rust (wgpu on Metal). Engine #1 for Java.
    case horizon
    /// Geode: the original Java game on a JVM, through a modified Crystall built into the app. Every
    /// version including 26.x, all mod loaders, Metal. Needs JIT (1.17 to 1.21.11 can do without).
    case geode
    /// The classic JVM path in the spirit of Amethyst (PojavLauncher lineage), up to 1.21.11; needs JIT.
    case amethyst
    /// FlameLauncher BT, a separate app (a modified FlameLauncher for iOS) with its own sign-in and
    /// files. JIT, or an interpreter without it up to 1.21.11.
    case flame
    /// Minecraft Java as a browser build (Eaglercraft) the player imports, run by WebKit. No JIT.
    case web

    var id: String { rawValue }
    var edition: GameEdition { self == .bedrockIPA ? .bedrock : .java }
    var title: String {
        switch self {
        case .bedrockIPA: "Minecraft for iOS"
        case .horizon: "Horizon (native)"
        case .geode: "Geode"
        case .amethyst: "Classic Java (JVM)"
        case .flame: "Flame"
        case .web: "Java (Web)"
        }
    }
}

/// One playable setup, like a Blockintosh profile / Java installation.
struct GameProfile: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    var engine: EngineKind
    /// Bedrock: the imported build's id (BedrockBuild.id). Java: a version id such as "26.4.1".
    var version: String
    /// Optional mod loader for the JVM engines ("fabric", "quilt", "forge", "neoforge", "optifine"), nil for
    /// vanilla. Its version, if pinned, is options["loaderVersion"] (JavaLoaders).
    var loader: String? = nil
    /// SF Symbol or bundled image name for the card.
    var icon: String = "cube.fill"
    var created: Date = Date()
    var lastPlayed: Date? = nil
    var playSeconds: Double = 0
    /// Extra launch arguments / options, per engine.
    var options: [String: String] = [:]

    var edition: GameEdition { engine.edition }
}

/// One imported Minecraft for iOS build (Bedrock), kept like Blockintosh keeps builds.
struct BedrockBuild: Codable, Identifiable, Hashable, Sendable {
    var id: String            // "<version>-<build>" e.g. "1.21.130-1"
    var version: String       // CFBundleShortVersionString
    var build: String         // CFBundleVersion
    var bundleID: String
    var isPreview: Bool
    var isEncrypted: Bool     // FairPlay-encrypted binaries won't run sideloaded
    var ipaFileName: String   // in AppPaths.bedrockBuilds
    var bytes: Int64
    var imported: Date = Date()
    /// The .app folder name LiveContainer installed it as, once handed over.
    var liveContainerBundleName: String? = nil
}

/// A signed-in Microsoft account (Java ownership + Xbox gamertag), or an offline one (a name only).
/// Tokens live in the Keychain only; offline accounts have none.
struct MinecraftAccount: Codable, Identifiable, Hashable, Sendable {
    var id: String { uuid }
    var uuid: String          // Java profile UUID, no dashes
    var name: String          // Java profile name
    var gamertag: String?
    var xuid: String?
    var ownsJava: Bool
    var skinURL: String?
    var added: Date = Date()
    var offline: Bool?        // nil in data saved before offline accounts: Microsoft

    var isOffline: Bool { offline == true }
}

/// The Minecraft session handed to a game (Horizon's session JSON).
struct GameSession: Codable, Sendable {
    var name: String
    var uuid: String
    var access_token: String
    var user_type: String = "msa"
    var xuid: String?
}

/// What an engine can say about itself before Play.
enum EngineReadiness: Equatable, Sendable {
    case ready
    case needsSetup(String)      // a short, player-facing reason + what to do
    case unavailable(String)     // can't work on this device/build
}

/// Progress for long operations (imports, downloads), shown in the Blockintosh-style progress bar.
struct TaskProgress: Equatable, Sendable {
    var title: String
    var detail: String = ""
    var fraction: Double? = nil  // nil = indeterminate
}

enum BlockintouchError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
}

/// Every engine implements this. LauncherModel (UI side) only talks to engines through it.
@MainActor
protocol GameEngine: AnyObject {
    var kind: EngineKind { get }
    func readiness(for profile: GameProfile) -> EngineReadiness
    /// Starts the game. Horizon never returns (it takes over the process); others hand off.
    func launch(_ profile: GameProfile, session: GameSession?, progress: @escaping (TaskProgress) -> Void) async throws
}
