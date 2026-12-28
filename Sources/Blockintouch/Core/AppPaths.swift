import Foundation

/// Where Blockintouch keeps everything. Documents is visible in the Files app (UIFileSharingEnabled),
/// so players can drop worlds, packs and Horizon resources in directly.
enum AppPaths {
    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var support: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Blockintouch", isDirectory: true) }

    /// Launcher state: profiles.json, accounts.json, settings.json, builds.json.
    static var state: URL { support.appendingPathComponent("state", isDirectory: true) }
    /// Imported Minecraft for iOS IPAs.
    static var bedrockBuilds: URL { documents.appendingPathComponent("Bedrock Builds", isDirectory: true) }
    /// Horizon's prepared resources, one folder per Minecraft version ("26.4.1").
    static var horizonResources: URL { documents.appendingPathComponent("Horizon Resources", isDirectory: true) }
    /// One game folder per Java profile (saves/, resourcepacks/, options.txt, horizon-mods/ ...).
    static func instance(_ profile: GameProfile) -> URL {
        documents.appendingPathComponent("Instances", isDirectory: true).appendingPathComponent(profile.id.uuidString, isDirectory: true)
    }
    /// Drop folder: anything put here (from Files/AirDrop) is offered for import.
    static var inbox: URL { documents.appendingPathComponent("Import", isDirectory: true) }

    static func ensure(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
