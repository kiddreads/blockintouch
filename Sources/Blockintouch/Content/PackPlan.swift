// What a modpack asks for, read from a Modrinth .mrpack's modrinth.index.json or a CurseForge zip's
// manifest.json. Nothing here touches the disk or the network.

import Foundation

struct PackPlan: Sendable {
    struct File: Sendable {
        var path: String
        var urls: [URL]
        var sha512: String
        var sha1: String
        var size: Int64
    }
    struct CurseFile: Sendable {
        var projectID: Int
        var fileID: Int
        var required: Bool
    }

    var name: String
    var versionName = ""
    var minecraft: String
    var loader: String?
    var loaderVersion: String?
    /// Modrinth packs list their downloads.
    var files: [File] = []
    /// CurseForge packs list ids, looked up with the player's key.
    var curseFiles: [CurseFile] = []
    /// Folders of the zip copied into the game folder, in this order.
    var overrides: [String]

    static let indexName = "modrinth.index.json"
    static let manifestName = "manifest.json"
    /// Where the mrpack format lets a file come from.
    static let hosts: Set<String> = ["cdn.modrinth.com", "github.com", "raw.githubusercontent.com", "gitlab.com"]

    static func allowed(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && hosts.contains(url.host?.lowercased() ?? "") && url.user == nil
    }

    private static func fail(_ reason: String) -> BlockintouchError { .message(reason) }

    // MARK: Modrinth

    private struct Index: Decodable {
        struct Entry: Decodable {
            struct Env: Decodable { var client: String? }
            var path: String
            var hashes: [String: String]
            var env: Env?
            var downloads: [String]
            var fileSize: Int64?
        }
        var formatVersion: Int
        var game: String
        var versionId: String?
        var name: String
        var files: [Entry]
        var dependencies: [String: String]
    }

    static func mrpack(_ data: Data) throws -> PackPlan {
        guard let index = try? JSONDecoder().decode(Index.self, from: data) else {
            throw fail("This modpack’s index can’t be read.")
        }
        guard index.formatVersion == 1, index.game == "minecraft" else {
            throw fail("This modpack is in a newer format than Blockintouch reads. Update Blockintouch.")
        }
        guard let minecraft = index.dependencies["minecraft"], ContentRules.safeVersion(minecraft) else {
            throw fail("This modpack doesn’t say which Minecraft it needs.")
        }
        var plan = PackPlan(name: index.name, versionName: index.versionId ?? "", minecraft: minecraft,
                            overrides: ["overrides", "client-overrides"])
        let loaders = ["fabric-loader": "fabric", "quilt-loader": "quilt", "forge": "forge", "neoforge": "neoforge"]
        for (key, version) in index.dependencies where key != "minecraft" {
            guard let loader = loaders[key] else { throw fail("This modpack needs “\(key)”, which Blockintouch can’t install.") }
            guard plan.loader == nil, ContentRules.safeVersion(version) else { throw fail("This modpack names its mod loader wrongly.") }
            (plan.loader, plan.loaderVersion) = (loader, version)
        }
        for entry in index.files {
            if entry.env?.client == "unsupported" { continue } // for servers
            guard let path = ContentRules.safeRelativePath(entry.path) else {
                throw fail("This modpack wants to write outside its folder (\(entry.path)), so it wasn’t installed.")
            }
            let urls = entry.downloads.compactMap(URL.init(string:)).filter(allowed)
            guard !urls.isEmpty else {
                throw fail("This modpack downloads \(path) from a place modpacks may not use, so it wasn’t installed.")
            }
            guard let sha512 = entry.hashes["sha512"]?.lowercased(), sha512.count == 128 else {
                throw fail("This modpack gives no checksum for \(path), so it wasn’t installed.")
            }
            plan.files.append(File(path: path, urls: urls, sha512: sha512, sha1: entry.hashes["sha1"]?.lowercased() ?? "",
                                   size: max(0, entry.fileSize ?? 0)))
        }
        return plan
    }

    // MARK: CurseForge

    private struct Manifest: Decodable {
        struct Game: Decodable {
            struct Loader: Decodable {
                var id: String
                var primary: Bool?
            }
            var version: String
            var modLoaders: [Loader]?
        }
        struct Entry: Decodable {
            var projectID: Int
            var fileID: Int
            var required: Bool?
        }
        var minecraft: Game
        var manifestType: String?
        var name: String?
        var version: String?
        var files: [Entry]?
        var overrides: String?
    }

    static func curseforge(_ data: Data) throws -> PackPlan {
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.manifestType == "minecraftModpack",
              ContentRules.safeVersion(manifest.minecraft.version) else {
            throw fail("That isn’t a CurseForge modpack.")
        }
        guard let overrides = ContentRules.safeRelativePath(manifest.overrides ?? "overrides") else {
            throw fail("This modpack wants to write outside its folder, so it wasn’t installed.")
        }
        var plan = PackPlan(name: manifest.name ?? "Modpack", versionName: manifest.version ?? "",
                            minecraft: manifest.minecraft.version, overrides: [overrides])
        plan.curseFiles = (manifest.files ?? []).map {
            CurseFile(projectID: $0.projectID, fileID: $0.fileID, required: $0.required ?? true)
        }
        let loaders = manifest.minecraft.modLoaders ?? []
        if let chosen = loaders.first(where: { $0.primary == true }) ?? loaders.first {
            // "forge-47.2.0", "neoforge-21.1.77", "fabric-0.16.0"
            let parts = chosen.id.split(separator: "-", maxSplits: 1).map(String.init)
            guard parts.count == 2, ContentRules.modLoaderNames.contains(parts[0].lowercased()), ContentRules.safeVersion(parts[1]) else {
                throw fail("This modpack needs “\(chosen.id)”, which Blockintouch can’t install.")
            }
            (plan.loader, plan.loaderVersion) = (parts[0].lowercased(), parts[1])
        }
        return plan
    }
}
