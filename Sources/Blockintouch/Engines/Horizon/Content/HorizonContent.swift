// Mods and packs in one Horizon profile's game folder (AppPaths.instance), where Horizon finds them:
//   horizon-mods/<id>.hmod        content mods, on with `mod.<id>:true` in horizon-mods.txt
//   resourcepacks/                on when options.txt `resourcePacks` lists "file/<name>"
//   shaderpacks/                  one at a time, `pickedShaderPack` in horizon-graphics.txt
//   saves/<world>/datapacks/      on when there; switched off ones wait in datapacks-disabled/
// What came from Modrinth or Horizon's registry is noted in blockintouch-content.json, for updates.

import Foundation
import ZIPFoundation

enum ContentKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case mod, resourcePack, shaderPack, dataPack
    var id: String { rawValue }

    var title: String {
        switch self {
        case .mod: "Mods"
        case .resourcePack: "Resource Packs"
        case .shaderPack: "Shader Packs"
        case .dataPack: "Data Packs"
        }
    }

    var singular: String {
        switch self {
        case .mod: "Mod"
        case .resourcePack: "Resource pack"
        case .shaderPack: "Shader pack"
        case .dataPack: "Data pack"
        }
    }

    var symbol: String {
        switch self {
        case .mod: "hammer.fill"
        case .resourcePack: "paintpalette.fill"
        case .shaderPack: "sparkles"
        case .dataPack: "shippingbox.fill"
        }
    }
}

enum ContentSource: String, Codable, Sendable {
    case modrinth, horizon
    var title: String { self == .modrinth ? "Modrinth" : "Horizon" }
}

/// Something installed from online.
struct ContentRecord: Codable, Sendable {
    var kind: ContentKind
    /// The data pack's world.
    var world: String?
    var fileName: String
    var source: ContentSource
    var projectID: String
    var title: String
    var versionID: String
    var version: String
}

struct ContentItem: Identifiable, Sendable {
    var id: String { url.path }
    var url: URL
    var kind: ContentKind
    var world: String?
    var name: String
    var version = ""
    var bytes: Int64 = 0
    var enabled = false
    /// Why Horizon can't load it; it can't be turned on.
    var blocked: String?
    /// Worth knowing, but it can be turned on.
    var warning: String?
    var record: ContentRecord?
    var manifest: HorizonFormats.ModManifest?
}

/// All file work: call it off the main thread for anything bigger than a switch.
struct HorizonContent: Sendable {
    let instance: URL

    private var recordsFile: URL { instance.appendingPathComponent("blockintouch-content.json") }

    func folder(_ kind: ContentKind, world: String? = nil, disabled: Bool = false) -> URL {
        switch kind {
        case .mod: instance.appendingPathComponent("horizon-mods", isDirectory: true)
        case .resourcePack: instance.appendingPathComponent("resourcepacks", isDirectory: true)
        case .shaderPack: instance.appendingPathComponent("shaderpacks", isDirectory: true)
        case .dataPack:
            instance.appendingPathComponent("saves", isDirectory: true)
                .appendingPathComponent(world ?? "", isDirectory: true)
                .appendingPathComponent(disabled ? "datapacks-disabled" : "datapacks", isDirectory: true)
        }
    }

    func worlds() -> [String] {
        let saves = instance.appendingPathComponent("saves", isDirectory: true)
        return Self.contents(saves).filter { Files.exists($0.appendingPathComponent("level.dat")) }
            .map(\.lastPathComponent).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func contents(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                      options: .skipsHiddenFiles)) ?? []
    }

    // MARK: - Records

    private struct Stored: Codable {
        var schemaVersion = 1
        var items: [ContentRecord]
    }

    func records() -> [ContentRecord] {
        guard let data = try? Data(contentsOf: recordsFile) else { return [] }
        return (try? JSONDecoder().decode(Stored.self, from: data))?.items ?? []
    }

    private func save(_ records: [ContentRecord]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(Stored(items: records)).write(to: recordsFile, options: .atomic)
    }

    private static func same(_ a: ContentRecord, _ kind: ContentKind, _ world: String?, _ fileName: String) -> Bool {
        a.kind == kind && a.world == world && a.fileName == fileName
    }

    func forget(_ kind: ContentKind, world: String?, fileName: String) {
        var all = records()
        all.removeAll { Self.same($0, kind, world, fileName) }
        save(all)
    }

    func remember(_ record: ContentRecord) {
        var all = records()
        all.removeAll { Self.same($0, record.kind, record.world, record.fileName) }
        all.append(record)
        save(all)
    }

    // MARK: - Listing

    func items(_ kind: ContentKind, world: String? = nil) -> [ContentItem] {
        if kind == .dataPack && world == nil { return [] }
        let records = records()
        let on = enabledNames(kind)
        var found: [ContentItem] = []
        for disabled in kind == .dataPack ? [false, true] : [false] {
            for url in Self.contents(folder(kind, world: world, disabled: disabled)) where Self.belongs(url, to: kind) {
                var item = ContentItem(url: url, kind: kind, world: world, name: Self.displayName(url))
                item.bytes = Files.size(url)
                item.record = records.first { Self.same($0, kind, world, url.lastPathComponent) }
                if let record = item.record {
                    item.name = record.title
                    item.version = record.version
                }
                switch kind {
                case .mod:
                    if let manifest = HorizonFormats.manifest(of: url) {
                        item.manifest = manifest
                        item.name = manifest.name
                        item.version = manifest.version
                        item.blocked = manifest.blocked
                        item.enabled = on.contains(manifest.id)
                    } else {
                        item.blocked = "It has no readable horizon-mod.toml."
                    }
                case .resourcePack:
                    item.enabled = on.contains("file/" + url.lastPathComponent)
                    if HorizonFormats.supports(url, format: HorizonFormats.resourcePackFormat) == false {
                        item.warning = "Made for another Minecraft version. Some of it may look wrong."
                    }
                case .shaderPack:
                    item.enabled = on.contains(HorizonFormats.shaderKey(url))
                case .dataPack:
                    item.enabled = !disabled
                    item.warning = Self.dataPackWarning(url)
                }
                found.append(item)
            }
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func belongs(_ url: URL, to kind: ContentKind) -> Bool {
        let ext = url.pathExtension.lowercased()
        let directory = Files.isDirectory(url)
        switch kind {
        case .mod: return ext == "hmod" || directory && Files.exists(url.appendingPathComponent("horizon-mod.toml"))
        case .resourcePack, .dataPack: return ext == "zip" || directory && Files.exists(url.appendingPathComponent("pack.mcmeta"))
        case .shaderPack: return ["zip", "hshader"].contains(ext) || directory
        }
    }

    private static func displayName(_ url: URL) -> String {
        Files.isDirectory(url) ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
    }

    /// Horizon runs a data pack's functions, function tags, predicates and item modifiers only.
    static func dataPackSupport(_ pack: URL) -> (runs: Bool, skips: Bool) {
        var runs = false
        var skips = false
        for path in HorizonFormats.paths(in: pack) {
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count > 3, parts[0] == "data" else { continue }
            if ["function", "predicate", "item_modifier"].contains(parts[2]) || parts[2] == "tags" && parts[3] == "function" {
                runs = true
            } else if ["recipe", "loot_table", "advancement", "worldgen", "dimension"].contains(parts[2]) {
                skips = true
            }
        }
        return (runs, skips)
    }

    static func dataPackWarning(_ pack: URL) -> String? {
        let support = dataPackSupport(pack)
        if !support.runs {
            return "Horizon runs data pack functions and predicates, not recipes, loot or worldgen yet. This pack has nothing it can run."
        }
        return support.skips ? "Only partly works: its recipes, loot, advancements and worldgen don’t run on Horizon yet." : nil
    }

    /// Mod ids, "file/…" pack ids or the shader key that are turned on.
    private func enabledNames(_ kind: ContentKind) -> Set<String> {
        switch kind {
        case .mod:
            guard let file = try? KeyValueFile(modsFile) else { return [] }
            return Set(Self.contents(folder(.mod)).compactMap { HorizonFormats.manifest(of: $0)?.id }
                .filter { file["mod." + $0]?.trimmingCharacters(in: .whitespaces) == "true" })
        case .resourcePack: return Set((try? KeyValueFile(optionsFile))?.list("resourcePacks") ?? [])
        case .shaderPack:
            let picked = (try? KeyValueFile(graphicsFile))?["pickedShaderPack"]?.trimmingCharacters(in: .whitespaces) ?? ""
            return picked.isEmpty ? [] : [picked]
        case .dataPack: return []
        }
    }

    private var modsFile: URL { instance.appendingPathComponent("horizon-mods.txt") }
    private var optionsFile: URL { instance.appendingPathComponent("options.txt") }
    private var graphicsFile: URL { instance.appendingPathComponent("horizon-graphics.txt") }

    // MARK: - On and off

    /// Turns one item on or off. Returns a note when something else had to change with it.
    @discardableResult
    func setEnabled(_ item: ContentItem, _ enabled: Bool) throws -> String? {
        if enabled, let blocked = item.blocked { throw BlockintouchError.message(blocked) }
        switch item.kind {
        case .mod: return try setMod(item, enabled)
        case .resourcePack:
            var file = try KeyValueFile(optionsFile)
            let id = "file/" + item.url.lastPathComponent
            var selected = file.list("resourcePacks") ?? ["vanilla"]
            var incompatible = file.list("incompatibleResourcePacks") ?? []
            selected.removeAll { $0 == id }
            incompatible.removeAll { $0 == id }
            if enabled {
                selected.append(id) // last is on top
                // Horizon, like vanilla, drops an older pack that isn't also listed here.
                if HorizonFormats.supports(item.url, format: HorizonFormats.resourcePackFormat) == false { incompatible.append(id) }
            }
            file.setList("resourcePacks", selected)
            file.setList("incompatibleResourcePacks", incompatible)
            try file.write()
        case .shaderPack:
            var file = try KeyValueFile(graphicsFile)
            // Without this line Horizon takes the file for an old one and migrates it.
            if file.isNew { file["settingsVersion"] = "1" }
            file["pickedShaderPack"] = enabled ? HorizonFormats.shaderKey(item.url) : ""
            try file.write()
        case .dataPack:
            let target = folder(.dataPack, world: item.world, disabled: !enabled)
            if Files.isSame(item.url.deletingLastPathComponent(), target) { return nil }
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let destination = target.appendingPathComponent(item.url.lastPathComponent)
            if Files.exists(destination) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.moveItem(at: item.url, to: destination)
        }
        return nil
    }

    /// Horizon refuses to start with a mod whose needs are off, or with two mods sharing a namespace,
    /// so neither is ever written.
    private func setMod(_ item: ContentItem, _ enabled: Bool) throws -> String? {
        guard let manifest = item.manifest else { throw BlockintouchError.message("This isn't a readable Horizon mod.") }
        var file = try KeyValueFile(modsFile)
        let installed = items(.mod)
        var changed: [String] = []
        if enabled {
            var wanted = [item]
            var queue = [manifest]
            while let next = queue.popLast() {
                for need in next.requires where !wanted.contains(where: { $0.manifest?.id == need }) {
                    guard let found = installed.first(where: { $0.manifest?.id == need }), let other = found.manifest else {
                        throw BlockintouchError.message("\(next.name) needs the mod “\(need)”. Install it first.")
                    }
                    if let blocked = other.blocked { throw BlockintouchError.message("\(next.name) needs \(other.name). \(blocked)") }
                    wanted.append(found)
                    queue.append(other)
                }
            }
            for one in wanted {
                guard let new = one.manifest else { continue }
                if let clash = installed.first(where: { other in
                    other.enabled && other.manifest?.id != new.id
                        && !(other.manifest?.namespaces ?? []).filter(new.namespaces.contains).isEmpty
                }) {
                    throw BlockintouchError.message("\(new.name) and \(clash.name) change the same content. Turn \(clash.name) off first.")
                }
                file["mod." + new.id] = "true"
                if new.id != manifest.id && !one.enabled { changed.append(new.name) }
            }
        } else {
            var off = [manifest.id]
            var index = 0
            while index < off.count {
                for other in installed where other.enabled && other.manifest?.requires.contains(off[index]) == true {
                    if let id = other.manifest?.id, !off.contains(id) {
                        off.append(id)
                        changed.append(other.name)
                    }
                }
                index += 1
            }
            for id in off { file["mod." + id] = "false" }
        }
        try file.write()
        if changed.isEmpty { return nil }
        return (enabled ? "Also turned on: " : "Also turned off: ") + changed.joined(separator: ", ")
    }

    func delete(_ item: ContentItem) throws {
        if item.enabled {
            if item.kind == .mod && item.manifest != nil { _ = try setEnabled(item, false) }
            else if item.kind == .resourcePack || item.kind == .shaderPack { _ = try setEnabled(item, false) }
        }
        try FileManager.default.removeItem(at: item.url)
        forget(item.kind, world: item.world, fileName: item.url.lastPathComponent)
    }

    // MARK: - Putting files in

    /// Moves or copies `source` (already checked) in as `fileName`, keeping whether it was on.
    /// `replacing` is the version being updated.
    @discardableResult
    func place(_ source: URL, as fileName: String, kind: ContentKind, world: String?, move: Bool,
               replacing: ContentItem? = nil) throws -> ContentItem {
        let manager = FileManager.default
        var directory = folder(kind, world: world)
        if let replacing, kind == .dataPack { directory = replacing.url.deletingLastPathComponent() }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(fileName)
        var wasOn = replacing?.enabled
        // Another copy of the same mod would make Horizon refuse one of them.
        var stale = replacing.map { [$0] } ?? []
        if kind == .mod, let id = HorizonFormats.manifest(of: source)?.id {
            stale += items(.mod).filter { $0.manifest?.id == id && $0.url.lastPathComponent != replacing?.url.lastPathComponent }
        }
        if !Files.isSame(source, destination) {
            let staging = directory.appendingPathComponent(".import-\(UUID().uuidString)")
            defer { try? manager.removeItem(at: staging) }
            if move { try manager.moveItem(at: source, to: staging) } else { try manager.copyItem(at: source, to: staging) }
            if Files.exists(destination) { try manager.removeItem(at: destination) }
            try manager.moveItem(at: staging, to: destination)
        }
        for old in stale where old.url.lastPathComponent != fileName || !Files.isSame(old.url, destination) {
            wasOn = wasOn ?? old.enabled
            // A renamed pack has a new id in the option files; a mod keeps its id and its switch.
            if old.enabled && (kind == .resourcePack || kind == .shaderPack) { _ = try? setEnabled(old, false) }
            try? manager.removeItem(at: old.url)
            forget(kind, world: world, fileName: old.url.lastPathComponent)
        }
        var placed = ContentItem(url: destination, kind: kind, world: world, name: Self.displayName(destination))
        if kind == .mod { placed.manifest = HorizonFormats.manifest(of: destination) }
        if let manifest = placed.manifest {
            placed.name = manifest.name
            placed.blocked = manifest.blocked
        }
        // Again even under the same name: the new file may need (or no longer need) the older-pack entry.
        if wasOn == true && (kind == .resourcePack || kind == .shaderPack) {
            _ = try? setEnabled(placed, true)
        }
        placed.enabled = wasOn ?? false
        return placed
    }

    /// Turns something new on. What stands in the way comes back as the note; it stays off then.
    func turnOn(_ item: ContentItem) -> String? {
        do { return try setEnabled(item, true) } catch { return error.localizedDescription }
    }

    /// A file or folder from Files. Its kind is read from what is in it.
    func importFile(_ source: URL, world: String?) throws -> (item: ContentItem, note: String?) {
        let name = Files.safeName(source.lastPathComponent)
        let stem = Files.safeName(source.deletingPathExtension().lastPathComponent)
        let ext = source.pathExtension.lowercased()
        if ext == "jar" {
            throw BlockintouchError.message("Java .jar mods have to be ported to Horizon on a computer first. Horizon on iPad takes .hmod content mods.")
        }
        guard Files.isDirectory(source) || ["zip", "hmod", "hshader"].contains(ext) else {
            throw BlockintouchError.message("Pick a .hmod mod, or a resource, shader or data pack (.zip, .hshader or folder).")
        }
        let paths = Set(HorizonFormats.paths(in: source))
        guard !paths.isEmpty else { throw BlockintouchError.message("That file is empty or isn't a readable zip.") }
        try Files.requireSpace(Files.size(source))

        if paths.contains("horizon-mod.toml") {
            guard let manifest = HorizonFormats.manifest(of: source) else {
                throw BlockintouchError.message("Its horizon-mod.toml can't be read.")
            }
            if let blocked = manifest.blocked { throw BlockintouchError.message(blocked) }
            let placed = try place(source, as: manifest.id + ".hmod", kind: .mod, world: nil, move: false)
            return (placed, turnOn(placed))
        }
        if ext == "hmod" { throw BlockintouchError.message("That .hmod has no horizon-mod.toml.") }
        if paths.contains("horizon-shaders.toml") {
            // Horizon only reads a zipped pack of its own under .hshader.
            let fileName = Files.isDirectory(source) ? name : stem + ".hshader"
            return (try place(source, as: fileName, kind: .shaderPack, world: nil, move: false), nil)
        }
        if paths.contains("pack.mcmeta") {
            let data = paths.contains { $0.hasPrefix("data/") }
            if data && !paths.contains(where: { $0.hasPrefix("assets/") }) {
                guard let world else {
                    throw BlockintouchError.message("That's a data pack. Choose Data Packs and a world, then add it.")
                }
                let placed = try place(source, as: name, kind: .dataPack, world: world, move: false)
                return (placed, Self.dataPackWarning(placed.url))
            }
            let placed = try place(source, as: name, kind: .resourcePack, world: nil, move: false)
            return (placed, turnOn(placed))
        }
        if paths.contains(where: { $0.hasPrefix("shaders/") }) {
            return (try place(source, as: name, kind: .shaderPack, world: nil, move: false), nil)
        }
        if paths.contains(where: { $0.hasSuffix("/pack.mcmeta") || $0.hasSuffix("/horizon-mod.toml") }) {
            throw BlockintouchError.message("This pack is wrapped in an extra folder. Zip the files inside it instead.")
        }
        throw BlockintouchError.message("That isn't a Horizon mod, resource pack, shader pack or data pack.")
    }
}
