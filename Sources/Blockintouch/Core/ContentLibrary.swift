import Foundation
import SwiftUI
import ZIPFoundation

/// Worlds, resource packs, shader packs and mods for Java profiles; Bedrock content handed to the game.
@MainActor
final class ContentLibrary: ObservableObject {
    struct Item: Identifiable, Hashable, Sendable {
        enum Kind: String, Sendable { case world, resourcePack, shaderPack, mod, bedrockContent }
        var id: URL { url }
        var url: URL
        var name: String
        var kind: Kind
        var bytes: Int64
        var modified: Date
    }

    private nonisolated static let bedrockExtensions: Set<String> = ["mcworld", "mcpack", "mcaddon", "mctemplate"]
    /// Where .mcworld/.mcpack/.mcaddon files wait to be shared to Minecraft. A subfolder of the Import
    /// folder, whose top level holds files still to be added (the UI clears those once they are).
    nonisolated static var bedrockContentFolder: URL {
        AppPaths.inbox.appendingPathComponent("Minecraft.bedrock", isDirectory: true)
    }
    /// Folder sizes are costly and `items` is called while drawing.
    private var sizes: [String: (modified: Date, bytes: Int64)] = [:]

    init() { _ = AppPaths.ensure(AppPaths.inbox) }

    func items(for profile: GameProfile, kind: Item.Kind) -> [Item] {
        if kind == .bedrockContent {
            if BedrockRuntime.shared.runsInApp && profile.engine == .bedrockIPA {
                // Minecraft's own folders in this version's container (worlds, packs, templates)
                let root = BedrockRuntime.shared.comMojang(forBuildID: profile.version)
                return BedrockAddons.contentFolders.flatMap { name in
                    list(root.appendingPathComponent(name, isDirectory: true), kind: kind) { Files.isDirectory($0) }
                }
            }
            return list(Self.bedrockContentFolder, kind: kind) { Self.bedrockExtensions.contains($0.pathExtension.lowercased()) }
        }
        guard profile.edition == .java else { return [] }
        let instance = AppPaths.instance(profile)
        func folder(_ name: String) -> URL { instance.appendingPathComponent(name, isDirectory: true) }
        switch kind {
        case .world:
            return list(folder("saves"), kind: kind) { Files.isDirectory($0) }
        case .resourcePack:
            return list(folder("resourcepacks"), kind: kind) {
                $0.pathExtension.lowercased() == "zip" || Files.exists($0.appendingPathComponent("pack.mcmeta"))
            }
        case .shaderPack:
            return list(folder("shaderpacks"), kind: kind) {
                ["zip", "hshader"].contains($0.pathExtension.lowercased()) || Files.isDirectory($0)
            }
        case .mod:
            let jars = list(folder("mods"), kind: kind) { $0.pathExtension.lowercased() == "jar" }
            let horizon = list(folder("horizon-mods"), kind: kind) {
                $0.pathExtension.lowercased() == "hmod" || Files.exists($0.appendingPathComponent("horizon-mod.toml"))
            }
            return Self.sorted(jars + horizon)
        case .bedrockContent:
            return []
        }
    }

    private func list(_ folder: URL, kind: Item.Kind, where keep: (URL) -> Bool) -> [Item] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                      options: .skipsHiddenFiles)) ?? []
        return Self.sorted(contents.filter(keep).map { url in
            let level = url.appendingPathComponent("level.dat")
            let modified = Files.modified(kind == .world && Files.exists(level) ? level : url)
            var bytes: Int64
            if let cached = sizes[url.path], cached.modified == modified {
                bytes = cached.bytes
            } else {
                bytes = Files.size(url)
                sizes[url.path] = (modified, bytes)
            }
            let name = Files.isDirectory(url) ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
            return Item(url: url, name: name, kind: kind, bytes: bytes, modified: modified)
        })
    }

    private static func sorted(_ items: [Item]) -> [Item] {
        items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func importContent(_ url: URL, into profile: GameProfile) async throws -> Item.Kind {
        let engine = profile.engine
        if engine == .flame {
            throw BlockintouchError.message("Flame keeps its own worlds, packs and mods. Add this file in Flame.")
        }
        if engine == .bedrockIPA, BedrockRuntime.shared.runsInApp,
           BedrockAddons.extensions.contains(url.pathExtension.lowercased()) {
            // straight into Minecraft's folders for this version
            let runtime = BedrockRuntime.shared
            try runtime.applyDataMode(forBuildID: profile.version)
            let container = BedrockRuntime.container(forBuildID: profile.version)
            try await Task.detached(priority: .userInitiated) {
                try Files.reading(url) { source in _ = try BedrockAddons.install(source, into: container) }
            }.value
            sizes.removeAll()
            objectWillChange.send()
            return .bedrockContent
        }
        let instance = AppPaths.instance(profile)
        let bedrock = AppPaths.ensure(Self.bedrockContentFolder)
        let kind = try await Task.detached(priority: .userInitiated) {
            try Files.reading(url) { source in
                try Self.place(source, engine: engine, instance: instance, bedrock: bedrock)
            }
        }.value
        sizes.removeAll()
        objectWillChange.send()
        return kind
    }

    private nonisolated static func place(_ source: URL, engine: EngineKind, instance: URL, bedrock: URL) throws -> Item.Kind {
        let ext = source.pathExtension.lowercased()
        let name = Files.safeName(source.lastPathComponent)
        let stem = Files.safeName(source.deletingPathExtension().lastPathComponent)
        let manager = FileManager.default

        if bedrockExtensions.contains(ext) {
            if !Files.isSame(source.deletingLastPathComponent(), bedrock) {
                try manager.copyItem(at: source, to: Files.unused(name, in: bedrock))
            }
            return .bedrockContent
        }
        if engine == .bedrockIPA {
            throw BlockintouchError.message("Bedrock profiles take .mcworld, .mcpack and .mcaddon files.")
        }

        func copy(to folder: String, as fileName: String) throws {
            let directory = AppPaths.ensure(instance.appendingPathComponent(folder, isDirectory: true))
            if Files.isSame(source.deletingLastPathComponent(), directory) { return }
            let target = directory.appendingPathComponent(fileName)
            // Importing the same pack or mod again replaces it; worlds are never overwritten.
            let destination = folder == "saves" ? Files.unused(fileName, in: directory) : target
            if Files.exists(destination) { try manager.removeItem(at: destination) }
            try manager.copyItem(at: source, to: destination)
        }
        func addHorizonMod(as fileName: String) throws {
            if engine != .horizon {
                throw BlockintouchError.message(".hmod mods are for Horizon. This profile uses .jar mods.")
            }
            try copy(to: "horizon-mods", as: fileName)
        }

        if Files.isDirectory(source) {
            func has(_ path: String) -> Bool { Files.exists(source.appendingPathComponent(path)) }
            if has("level.dat") { try copy(to: "saves", as: name); return .world }
            if has("horizon-mod.toml") { try addHorizonMod(as: name); return .mod }
            if has("horizon-shaders.toml") || has("shaders") { try copy(to: "shaderpacks", as: name); return .shaderPack }
            if has("pack.mcmeta") { try copy(to: "resourcepacks", as: name); return .resourcePack }
            throw BlockintouchError.message("That folder isn't a world, resource pack, shader pack or mod.")
        }

        switch ext {
        case "jar":
            if engine == .horizon {
                throw BlockintouchError.message("Horizon uses .hmod mods, not Java .jar mods.")
            }
            try copy(to: "mods", as: name)
            return .mod
        case "hmod":
            try addHorizonMod(as: name)
            return .mod
        case "hshader":
            try copy(to: "shaderpacks", as: name)
            return .shaderPack
        case "wasm":
            throw BlockintouchError.message("A .wasm file alone isn't a mod. Import the mod's .hmod file.")
        case "ipa":
            throw BlockintouchError.message("Import IPAs from the Bedrock builds page.")
        case "zip":
            break
        default:
            throw BlockintouchError.message("Blockintouch can't use .\(ext) files here.")
        }

        let archive = try Zip.open(source)
        let members = Zip.files(archive)
        let paths = Set(members.map(\.path))

        if let prefix = Zip.root(holding: "level.dat", in: members, maxDepth: 2) {
            let folderName = prefix.split(separator: "/").last.map { Files.safeName(String($0)) } ?? stem
            let saves = AppPaths.ensure(instance.appendingPathComponent("saves", isDirectory: true))
            let staging = saves.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
            defer { try? manager.removeItem(at: staging) }
            try Zip.extract(members, under: prefix, from: archive, to: staging) { _ in }
            try manager.moveItem(at: staging, to: Files.unused(folderName, in: saves))
            return .world
        }
        if paths.contains("horizon-mod.toml") {
            try addHorizonMod(as: stem + ".hmod")
            return .mod
        }
        if paths.contains("horizon-shaders.toml") {
            try copy(to: "shaderpacks", as: name)
            return .shaderPack
        }
        if paths.contains("pack.mcmeta") {
            if paths.contains(where: { $0.hasPrefix("data/") }) && !paths.contains(where: { $0.hasPrefix("assets/") }) {
                throw BlockintouchError.message(engine == .horizon
                    ? "That's a data pack. Add it on Mods & Packs, under Data Packs."
                    : "That's a data pack. Put it in a world's datapacks folder in Files.")
            }
            try copy(to: "resourcepacks", as: name)
            return .resourcePack
        }
        if members.contains(where: { $0.path.hasPrefix("shaders/") || $0.path.contains("/shaders/") && !$0.path.hasPrefix("assets/") })
            && Zip.root(holding: "pack.mcmeta", in: members, maxDepth: 2) == nil {
            try copy(to: "shaderpacks", as: name)
            return .shaderPack
        }
        if Zip.root(holding: "pack.mcmeta", in: members, maxDepth: 2) != nil {
            throw BlockintouchError.message("This pack is wrapped in an extra folder. Zip the files inside it instead.")
        }
        throw BlockintouchError.message("That zip isn't a world, resource pack, shader pack or mod.")
    }

    func delete(_ item: Item) {
        // Only ever remove things inside Blockintouch's own Documents.
        let documents = AppPaths.documents.resolvingSymlinksInPath().path + "/"
        // and Minecraft's folders in the Bedrock containers
        let bedrock = BedrockRuntime.root.resolvingSymlinksInPath().path + "/"
        let path = item.url.resolvingSymlinksInPath().path
        guard path.hasPrefix(documents) || path.hasPrefix(bedrock) else { return }
        try? FileManager.default.removeItem(at: item.url)
        sizes[item.url.path] = nil
        objectWillChange.send()
    }

    /// Zips a world for sharing (Blockintosh's .mcworld export equivalent).
    func exportWorld(_ item: Item) async throws -> URL {
        guard item.kind == .world else { throw BlockintouchError.message("Only worlds can be exported.") }
        let world = item.url
        let name = Files.safeName(item.name, fallback: "World")
        return try await Task.detached(priority: .userInitiated) {
            let manager = FileManager.default
            let folder = manager.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
            try? manager.removeItem(at: folder)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let zip = folder.appendingPathComponent(name + ".zip")
            try manager.zipItem(at: world, to: zip, shouldKeepParent: true, compressionMethod: .deflate)
            return zip
        }.value
    }
}
