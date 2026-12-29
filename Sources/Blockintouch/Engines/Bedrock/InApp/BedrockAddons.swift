import Foundation
import ZIPFoundation

/// Bedrock add-ons and worlds put straight into an installation's container, where Minecraft finds
/// them: Documents/games/com.mojang/{minecraftWorlds, resource_packs, behavior_packs, skin_packs,
/// world_templates}.
enum BedrockAddons {
    static let extensions: Set<String> = ["mcworld", "mcpack", "mcaddon", "mctemplate"]

    static func comMojang(in container: URL) -> URL {
        container.appendingPathComponent("Documents/games/com.mojang", isDirectory: true)
    }

    /// Folders shown as an installation's Bedrock content.
    static let contentFolders = ["minecraftWorlds", "resource_packs", "behavior_packs", "skin_packs", "world_templates"]

    /// Installs a .mcworld, .mcpack, .mcaddon or .mctemplate. Returns what was added, for the message.
    @discardableResult
    static func install(_ file: URL, into container: URL) throws -> [String] {
        let root = comMojang(in: container)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        switch file.pathExtension.lowercased() {
        case "mcworld": return [try installWorld(file, root: root)]
        case "mcpack", "mctemplate": return try installPacks(file, root: root, template: file.pathExtension.lowercased() == "mctemplate")
        case "mcaddon": return try installAddon(file, root: root, container: container)
        default: throw BlockintouchError.message("Bedrock installations take .mcworld, .mcpack, .mcaddon and .mctemplate files.")
        }
    }

    // MARK: Worlds

    private static func installWorld(_ file: URL, root: URL) throws -> String {
        let archive = try Zip.open(file)
        let members = Zip.files(archive)
        guard let prefix = Zip.root(holding: "level.dat", in: members, maxDepth: 2) else {
            throw BlockintouchError.message("\(file.lastPathComponent) isn't a Bedrock world (no level.dat).")
        }
        let worlds = root.appendingPathComponent("minecraftWorlds", isDirectory: true)
        try FileManager.default.createDirectory(at: worlds, withIntermediateDirectories: true)
        let stem = Files.safeName(file.deletingPathExtension().lastPathComponent, fallback: "World")
        // never overwrite a world
        let target = Files.unused(stem, in: worlds)
        try Zip.extract(members, under: prefix, from: archive, to: target) { _ in }
        let levelName = (try? String(contentsOf: target.appendingPathComponent("levelname.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return levelName?.isEmpty == false ? levelName! : stem
    }

    // MARK: Packs

    private struct Manifest {
        var name: String
        var uuid: String
        var folder: String
    }

    private static func manifest(_ data: Data, template: Bool) -> Manifest? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) as? [String: Any],
              let header = object["header"] as? [String: Any] else { return nil }
        let types = ((object["modules"] as? [[String: Any]]) ?? []).compactMap { ($0["type"] as? String)?.lowercased() }
        let folder: String
        if template || types.contains("world_template") {
            folder = "world_templates"
        } else if types.contains("skin_pack") {
            folder = "skin_packs"
        } else if types.contains(where: { ["data", "script", "javascript", "client_data"].contains($0) }) {
            folder = "behavior_packs"
        } else {
            folder = "resource_packs"
        }
        let name = (header["name"] as? String).map(stripFormatting) ?? "Pack"
        return Manifest(name: name, uuid: header["uuid"] as? String ?? UUID().uuidString, folder: folder)
    }

    /// "§aMy Pack" → "My Pack"
    private static func stripFormatting(_ text: String) -> String {
        var out = ""
        var skip = false
        for character in text {
            if skip { skip = false; continue }
            if character == "§" { skip = true; continue }
            out.append(character)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The folders ("" or "a/") holding a manifest.json, outermost only.
    private static func packRoots(_ members: [Zip.Member]) -> [String] {
        let roots = members.compactMap { member -> String? in
            let parts = member.path.split(separator: "/")
            guard parts.last == "manifest.json", parts.count <= 4 else { return nil }
            return parts.dropLast().map { $0 + "/" }.joined()
        }.sorted { $0.count < $1.count }
        var chosen: [String] = []
        for root in roots where !chosen.contains(where: { root.hasPrefix($0) }) {
            chosen.append(root)
        }
        return chosen
    }

    private static func installPacks(_ file: URL, root: URL, template: Bool) throws -> [String] {
        let archive = try Zip.open(file)
        let members = Zip.files(archive)
        let roots = packRoots(members)
        guard !roots.isEmpty else {
            throw BlockintouchError.message("\(file.lastPathComponent) has no manifest.json, so it isn't a Bedrock pack.")
        }
        var added: [String] = []
        for prefix in roots {
            guard let member = members.first(where: { $0.path == prefix + "manifest.json" }),
                  member.entry.uncompressedSize < 1 << 20 else { continue }
            var data = Data()
            _ = try archive.extract(member.entry) { data.append($0) }
            guard let manifest = manifest(data, template: template) else { continue }
            let folder = root.appendingPathComponent(manifest.folder, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // the same pack again (same uuid) replaces the older copy
            let target = folder.appendingPathComponent(Files.safeName(manifest.name, fallback: "Pack") + " "
                                                       + String(manifest.uuid.prefix(8)), isDirectory: true)
            try? FileManager.default.removeItem(at: target)
            try Zip.extract(members, under: prefix, from: archive, to: target) { _ in }
            added.append(manifest.name)
        }
        if added.isEmpty {
            throw BlockintouchError.message("\(file.lastPathComponent)'s manifest.json couldn't be read.")
        }
        return added
    }

    // MARK: Add-ons: packs and worlds in one file

    private static func installAddon(_ file: URL, root: URL, container: URL) throws -> [String] {
        let archive = try Zip.open(file)
        let members = Zip.files(archive)
        var added: [String] = []
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appendingPathComponent("addon-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: scratch) }

        // packs and worlds zipped inside
        for member in members where extensions.contains((member.path as NSString).pathExtension.lowercased()) {
            let inner = scratch.appendingPathComponent(Files.safeName((member.path as NSString).lastPathComponent))
            _ = try archive.extract(member.entry, to: inner)
            if (inner.pathExtension.lowercased()) != "mcaddon" { added += (try? install(inner, into: container)) ?? [] }
        }
        // packs as plain folders
        let loose = members.filter { !extensions.contains(($0.path as NSString).pathExtension.lowercased()) }
        if !packRoots(loose).isEmpty {
            added += (try? installPacks(file, root: root, template: false)) ?? []
        }
        if added.isEmpty {
            throw BlockintouchError.message("\(file.lastPathComponent) has no packs or worlds in it.")
        }
        return added
    }

    /// Worlds and packs in an installation's container, for the Content page.
    static func items(in container: URL) -> [URL] {
        let root = comMojang(in: container)
        return contentFolders.flatMap { name -> [URL] in
            let folder = root.appendingPathComponent(name, isDirectory: true)
            return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                  options: .skipsHiddenFiles)) ?? [])
                .filter { Files.isDirectory($0) }
        }
    }
}
