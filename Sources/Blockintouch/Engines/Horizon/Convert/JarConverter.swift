// Makes what Horizon can load out of a jar's data: a content mod (.hmod) with the blocks, items,
// recipes, loot and tags, a resource pack for changes to vanilla's own assets, and a data pack for
// changes to vanilla's data. Java code is never run or carried over.

import Foundation
import ZIPFoundation

/// What exists besides the jar being converted.
struct JarKnown: Sendable {
    /// Vanilla's item ids from the Horizon resources; nil takes any `minecraft:` id.
    var vanillaItems: Set<String>?
    /// Blocks and items of the other mods converted with it or before it.
    var items: Set<String> = []
    /// Those mods' ids.
    var mods: Set<String> = []
}

/// What a jar will declare, worked out before anything is written.
struct JarPlan {
    let jar: JarArchive
    let inspection: JarInspection
    var modID: String
    var namespaces: Set<String>
    var blocks: [JarBlock] = []
    var items: [JarItem] = []
    var names: [String: String] = [:]
    /// Blocks and items that only code draws or makes.
    var codeOnlyThings = 0
    var tooOld = false

    var ids: Set<String> { Set(blocks.map(\.id) + items.map(\.id)) }
}

struct JarOutput {
    var mod: URL?
    var resourcePack: URL?
    var dataPack: URL?
    var converted: [String] = []
    var notConverted: [String] = []
}

enum JarConverter {
    private static let reserved: Set<String> = ["minecraft", "c", "horizon", "forge", "neoforge", "fabric", "realms"]
    /// Data a mod for an older Minecraft can still bring: the rest changed shape and could stop a world.
    private static let oldKinds: Set<String> = ["recipe", "loot_table", "tags", "advancement", "function", "predicate", "item_modifier"]
    private static let maxTotal = 500 << 20

    static func modID(_ raw: String) -> String {
        var id = String(raw.lowercased().map { "abcdefghijklmnopqrstuvwxyz0123456789_".contains($0) ? $0 : "_" }.prefix(60))
        if id.isEmpty || reserved.contains(id) || !JarData.validPath(id) { id = "mod_" + id }
        return id
    }

    /// Horizon takes semantic versions only.
    static func version(_ raw: String) -> String {
        let core = raw.drop { $0 == "v" }.prefix { $0.isNumber && $0.isASCII || $0 == "." }
        var parts = core.split(separator: ".").prefix(3).compactMap { Int($0) }
        if parts.isEmpty { return "1.0.0" }
        while parts.count < 3 { parts.append(0) }
        return parts.map(String.init).joined(separator: ".")
    }

    // MARK: - Plan

    static func plan(_ jar: JarArchive, _ inspection: JarInspection) -> JarPlan {
        var assets: Set<String> = []
        var owned: Set<String> = []
        var data: Set<String> = []
        for path in jar.paths {
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count > 2, parts[0] == "assets" || parts[0] == "data" else { continue }
            let namespace = parts[1]
            guard !reserved.contains(namespace), namespace.count <= 64, JarData.validPath(namespace),
                  !namespace.hasPrefix(".") else { continue }
            if parts[0] == "data" {
                data.insert(namespace)
            } else {
                assets.insert(namespace)
                if ["blockstates", "items", "lang"].contains(parts[2]) || parts.count > 3 && parts[2] == "models" && parts[3] == "item" {
                    owned.insert(namespace)
                }
            }
        }
        let meta = inspection.metadata
        for namespace in [meta.id, modID(meta.id)] where assets.contains(namespace) || data.contains(namespace) {
            owned.insert(namespace)
        }
        // Data alone (a data pack shipped as a mod): all of it is the mod's.
        if owned.isEmpty { owned = data }
        var plan = JarPlan(jar: jar, inspection: inspection, modID: modID(meta.id), namespaces: owned)
        let minor = meta.minecraft.map { $0.split(separator: ".").compactMap { Int($0) } } ?? []
        plan.tooOld = minor.first == 1 && minor.count > 1 && minor[1] < 14 || meta.loaders.isEmpty && jar.has("mcmod.info")
        if plan.tooOld { return plan }

        var reader = JarBlockReader(jar: jar, namespaces: owned)
        plan.names = reader.names
        reader.results = recipeResults(jar)
        plan.blocks = reader.blocks()
        plan.items = reader.items(blocks: plan.blocks)
        plan.codeOnlyThings = reader.drawnByCode + reader.needsCode
        return plan
    }

    private static func recipeResults(_ jar: JarArchive) -> Set<String> {
        var found: Set<String> = []
        for path in jar.paths where path.hasPrefix("data/") && path.hasSuffix(".json") {
            let parts = path.split(separator: "/")
            guard parts.count > 3, parts[2] == "recipe" || parts[2] == "recipes",
                  let recipe = jar.object(path).flatMap(JarData.recipe),
                  let id = (recipe["result"] as? [String: Any])?["id"] as? String else { continue }
            found.insert(id)
        }
        return found
    }

    // MARK: - Write

    private enum Source {
        case copy(String)
        case data(Data)
        static func json(_ object: Any) -> Source { .data(JarJSON.write(object)) }
    }

    private struct Counts {
        var recipes = 0, lootTables = 0, advancements = 0, functions = 0, tags = 0, worldgen = 0, other = 0
        var badRecipes = 0, badLoot = 0, olderData = 0, compat = 0, badFiles = 0, overrides = 0
    }

    /// Writes the plan's mod and packs into `folder`.
    static func write(_ plan: JarPlan, known: JarKnown, into folder: URL) throws -> JarOutput {
        let jar = plan.jar
        let meta = plan.inspection.metadata
        let old = meta.isOld
        // Some blocks (a wall torch, a crop) have no item of their own.
        let blockIDs = Set(plan.blocks.map(\.id)).union(known.items)
        let mine = Set(plan.blocks.filter(\.item).map(\.id) + plan.items.map(\.id)).union(known.items)
        let vanilla = known.vanillaItems
        func exists(_ id: String) -> Bool {
            let id = JarData.full(id)
            if id.hasPrefix("minecraft:") { return vanilla?.contains(id) ?? true }
            return mine.contains(id)
        }
        func blockExists(_ id: String) -> Bool { blockIDs.contains(JarData.full(id)) || JarData.full(id).hasPrefix("minecraft:") }
        func isVanilla(_ id: String) -> Bool { id.hasPrefix("minecraft:") && exists(id) }

        var count = Counts()
        var mod: [String: Source] = [:]
        var pack: [String: Source] = [:] // the data pack's
        var tags: [String: [Any]] = [:]
        var packTags: [String: [Any]] = [:]
        var worthwhile = false

        // Data
        for path in jar.paths where path.hasPrefix("data/") {
            var parts = path.split(separator: "/").map(String.init)
            guard parts.count > 3 else { continue }
            var namespace = parts[1]
            let rest = JarData.renamedFolders(Array(parts.dropFirst(2)))
            if namespace == "forge" && rest.first == "tags" { namespace = "c" }
            parts = ["data", namespace] + rest
            let target = parts.joined(separator: "/")
            guard JarData.validPath(target) else { count.badFiles += 1; continue }
            let kind = rest[0]
            let owned = plan.namespaces.contains(namespace)
            let shared = (namespace == "minecraft" || namespace == "c") && kind == "tags"
            let override = namespace == "minecraft" && kind != "tags"
            guard owned || shared || override else { count.compat += 1; continue }
            if kind == "horizon" { continue }
            if kind == "tags" {
                if old && rest.count > 1 && rest[1] == "worldgen" { count.olderData += 1; continue }
                guard let json = jar.object(path), rest.count > 2 else { count.badFiles += 1; continue }
                let registry = rest[1]
                let values = JarData.tagValues(json, 
                                               known: registry == "block" ? blockExists : registry == "item" ? exists : nil)
                if !values.isEmpty { tags[target, default: []] += values }
                continue
            }
            if old && !oldKinds.contains(kind) { count.olderData += 1; continue }
            // Old loot and advancements for vanilla's ids could stop a world from loading.
            if override && old && kind != "recipe" && kind != "function" { count.olderData += 1; continue }

            var source = Source.copy(path)
            switch kind {
            case "recipe":
                // Recipe books' unlocking and types Horizon doesn't have are a mod's code.
                guard let recipe = jar.object(path).flatMap(JarData.recipe),
                      JarData.items(inRecipe: recipe).allSatisfy(override ? isVanilla : exists)
                else { count.badRecipes += 1; continue }
                source = .json(recipe)
            case "loot_table":
                guard var table = jar.object(path) else { count.badLoot += 1; continue }
                if old { table = JarData.lootTable(table) }
                guard JarData.items(inLoot: table).allSatisfy(override ? isVanilla : exists) else { count.badLoot += 1; continue }
                source = .json(table)
            case "advancement":
                if rest.count > 1 && rest[1] == "recipes" { continue }
                guard var json = jar.object(path) else { count.badFiles += 1; continue }
                let criteria = json["criteria"] as? [String: Any] ?? [:]
                let custom = criteria.values.contains {
                    !JarData.full(($0 as? [String: Any])?["trigger"] as? String ?? "").hasPrefix("minecraft:")
                }
                if var display = json["display"] as? [String: Any], var icon = display["icon"] as? [String: Any],
                   let id = icon["id"] as? String ?? icon["item"] as? String {
                    icon["item"] = nil
                    icon["nbt"] = nil
                    icon["id"] = JarData.item(id)
                    display["icon"] = icon
                    json["display"] = display
                    if !exists(id) { continue }
                }
                if custom { continue }
                source = .json(json)
            case "predicate", "item_modifier":
                if old, let json = jar.object(path) {
                    source = .json(kind == "predicate" ? JarData.condition(json) : JarData.modifier(json))
                }
            default:
                break
            }
            if override {
                pack[target] = source
                count.overrides += 1
                continue
            }
            mod[target] = source
            worthwhile = true
            switch kind {
            case "recipe": count.recipes += 1
            case "loot_table": count.lootTables += 1
            case "advancement": count.advancements += 1
            case "function": count.functions += 1
            case "worldgen", "dimension", "dimension_type", "structure": count.worldgen += 1
            default: count.other += 1
            }
        }

        // Blocks and items
        var lang: [String: [String: String]] = [:]
        var creative: [String] = []
        let declares = !plan.blocks.isEmpty || !plan.items.isEmpty
        if declares { worthwhile = true }
        for block in plan.blocks {
            let (namespace, name) = JarData.split(block.id)
            var json: [String: Any] = ["template": block.template]
            var properties: [String: Any] = [:]
            if let light = block.light { properties["light"] = light }
            if let occludes = block.occludes { properties["occludes"] = occludes }
            if !properties.isEmpty { json["properties"] = properties }
            if !block.properties.isEmpty {
                json["state_properties"] = block.properties.mapValues { values -> [String: Any] in
                    values == ["false", "true"] ? ["type": "boolean"] : ["type": "enum", "values": values]
                }
            }
            if !block.item { json["item"] = false }
            if let wall = block.wallBlock { json["wall_block"] = wall }
            mod["data/\(namespace)/horizon/block/\(name).json"] = .json(json)
            if let model = block.plainModel {
                mod["assets/\(namespace)/blockstates/\(name).json"] = .json(["variants": ["": ["model": model]]])
            }
            if block.item {
                creative.append(block.id)
                if !jar.has("assets/\(namespace)/items/\(name).json") {
                    let flat = jar.has("assets/\(namespace)/models/item/\(name).json")
                    mod["assets/\(namespace)/items/\(name).json"] =
                        .json(["model": ["type": "minecraft:model", "model": flat ? "\(namespace):item/\(name)" : block.model]])
                }
            }
            if plan.names["block.\(namespace).\(name)"] == nil {
                lang[namespace, default: [:]]["block.\(namespace).\(name)"] = JarBlockReader.title(name)
            }
            // What it drops: the mod's table when it could be used, else itself.
            let table = "data/\(namespace)/loot_table/blocks/\(name).json"
            let primary = plan.blocks.first { $0.wallBlock == block.id }?.id
            if mod[table] == nil, block.item || primary != nil {
                mod[table] = .json(JarData.dropsItself(block.id, item: primary ?? block.id, template: block.template))
            }
        }
        for item in plan.items {
            let (namespace, name) = JarData.split(item.id)
            mod["data/\(namespace)/horizon/item/\(name).json"] = .json(["template": item.template])
            if let model = item.definition {
                mod["assets/\(namespace)/items/\(name).json"] = .json(["model": ["type": "minecraft:model", "model": model]])
            }
            if let texture = item.texture {
                mod["assets/\(namespace)/models/item/\(name).json"] =
                    .json(["parent": "minecraft:item/generated", "textures": ["layer0": texture]])
            }
            if plan.names["item.\(namespace).\(name)"] == nil {
                lang[namespace, default: [:]]["item.\(namespace).\(name)"] = JarBlockReader.title(name)
            }
            creative.append(item.id)
        }

        // Tags vanilla needs for the blocks to be mined and to connect.
        func add(_ id: String, to tag: String) {
            tags["data/minecraft/tags/block/\(tag).json", default: []].append(id)
        }
        let mined = Set(tags.filter { $0.key.contains("/tags/block/mineable/") }.values.flatMap { $0.compactMap { $0 as? String } })
        for block in plan.blocks {
            if let tool = block.tool, !mined.contains(block.id) { add(block.id, to: "mineable/" + tool) }
            for tag in block.tags { add(block.id, to: tag) }
        }
        for (path, values) in tags {
            var seen: Set<String> = []
            let unique = values.filter { seen.insert(($0 as? String) ?? (($0 as? [String: Any])?["id"] as? String ?? "")).inserted }
            let json = Source.json(["values": unique])
            mod[path] = json
            count.tags += 1
            // Common tags alone add nothing a player would see.
            if !path.hasPrefix("data/c/") { worthwhile = true }
            let parts = path.split(separator: "/")
            if parts[1] == "minecraft" {
                let plain = unique.filter { isVanilla(($0 as? String) ?? (($0 as? [String: Any])?["id"] as? String ?? "")) }
                if !plain.isEmpty { packTags[path] = plain }
            }
        }

        // Assets
        let vanillaAssets = jar.paths.contains { $0.hasPrefix("assets/minecraft/") && !$0.hasPrefix("assets/minecraft/atlases/") }
        let hasMod = worthwhile && !plan.tooOld
        var resources: [String: Source] = [:]
        var textures = 0, models = 0, sounds = 0, languages = 0
        for path in jar.paths where path.hasPrefix("assets/") {
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count > 2 else { continue }
            let namespace = parts[1]
            let flatItem = namespace == "minecraft" && parts.count == 4 && parts[2] == "items"
            let atlas = namespace == "minecraft" && parts[2] == "atlases"
            let inMod = hasMod && (plan.namespaces.contains(namespace) || atlas || flatItem)
            guard inMod || vanillaAssets && namespace != "horizon" else { continue }
            // Shaders of a mod's own are for its code.
            if inMod && parts[2] == "shaders" { continue }
            guard JarData.validPath(path) else { count.badFiles += 1; continue }
            if inMod {
                if mod[path] == nil { mod[path] = .copy(path) }
            } else {
                resources[path] = .copy(path)
            }
            if path.hasSuffix(".png") && parts[2] == "textures" { textures += 1 }
            if path.hasSuffix(".json") && parts[2] == "models" { models += 1 }
            if path.hasSuffix(".ogg") { sounds += 1 }
            if parts[2] == "lang" && parts.last == "en_us.json" { languages += 1 }
        }

        var output = JarOutput()
        if hasMod {
            for (namespace, added) in lang {
                let path = "assets/\(namespace)/lang/en_us.json"
                var merged = jar.object(path) ?? [:]
                for (key, value) in added { merged[key] = value }
                mod[path] = .json(merged)
            }
            if !creative.isEmpty {
                mod["data/\(plan.modID)/horizon/creative_tab/all.json"] =
                    .json(["title": clean(meta.name), "icon": creative[0], "items": creative])
            }
            let url = folder.appendingPathComponent(plan.modID + ".hmod")
            var files = mod
            files["horizon-mod.toml"] = .data(Data(manifest(plan, known: known).utf8))
            count.badFiles += try zip(files, from: jar, to: url)
            output.mod = url
        }
        if !resources.isEmpty {
            resources["pack.mcmeta"] = .data(mcmeta(meta.name, format: HorizonFormats.resourcePackFormat))
            let url = folder.appendingPathComponent(plan.modID + "-jar.zip")
            count.badFiles += try zip(resources, from: jar, to: url)
            output.resourcePack = url
        }
        if count.overrides > 0 && !plan.tooOld {
            // Alongside real vanilla changes go the vanilla tag changes, when no mod carries them.
            if !hasMod { for (path, values) in packTags { pack[path] = .json(["values": values]) } }
            pack["pack.mcmeta"] = .data(mcmeta(meta.name, format: HorizonFormats.dataPackFormat))
            let data = folder.appendingPathComponent("data", isDirectory: true)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            let url = data.appendingPathComponent(plan.modID + "-jar.zip")
            count.badFiles += try zip(pack, from: jar, to: url)
            output.dataPack = url
        }
        report(plan, count, hasMod: hasMod, assets: (textures, models, sounds, languages), into: &output)
        return output
    }

    private static func report(_ plan: JarPlan, _ count: Counts, hasMod: Bool,
                               assets: (textures: Int, models: Int, sounds: Int, languages: Int), into output: inout JarOutput) {
        func n(_ value: Int, _ one: String) -> String { "\(value) \(one)\(value == 1 ? "" : "s")" }
        let any = output.mod != nil || output.resourcePack != nil || output.dataPack != nil
        if any {
            if assets.textures > 0 { output.converted.append("textures") }
            if assets.models > 0 { output.converted.append("models") }
            if assets.sounds > 0 { output.converted.append("sounds") }
            if assets.languages > 0 { output.converted.append("names") }
        }
        if hasMod {
            if !plan.blocks.isEmpty { output.converted.append(n(plan.blocks.count, "block") + " (basic: no custom behaviour)") }
            if !plan.items.isEmpty { output.converted.append(n(plan.items.count, "item") + " (basic: no custom behaviour)") }
            if count.recipes > 0 { output.converted.append(n(count.recipes, "recipe")) }
            if count.lootTables > 0 { output.converted.append(n(count.lootTables, "loot table")) }
            if count.tags > 0 { output.converted.append("tags") }
            if count.advancements > 0 { output.converted.append(n(count.advancements, "advancement")) }
            if count.functions > 0 { output.converted.append(n(count.functions, "function")) }
            if count.worldgen > 0 { output.converted.append("world generation") }
        }
        if output.dataPack != nil { output.converted.append("vanilla changes (data pack)") }

        if plan.inspection.hasCode {
            let features = plan.inspection.codeFeatures
            output.notConverted.append("code features (" + (features.isEmpty ? "custom behaviour" : features.joined(separator: ", ")) + ")")
        }
        if plan.codeOnlyThings > 0 { output.notConverted.append(n(plan.codeOnlyThings, "block or item") + " made by code") }
        if count.badRecipes > 0 { output.notConverted.append(n(count.badRecipes, "recipe") + " that need code or other mods") }
        if count.badLoot > 0 { output.notConverted.append(n(count.badLoot, "loot table") + " that can’t be used") }
        if count.olderData > 0 { output.notConverted.append("world generation and other data from an older Minecraft") }
        if count.compat > 0 { output.notConverted.append("extras for other mods or loaders") }
        if count.badFiles > 0 { output.notConverted.append(n(count.badFiles, "unreadable file")) }
        if plan.tooOld { output.notConverted.append("content made for a Minecraft too old to convert") }
    }

    private static func clean(_ text: String) -> String {
        String(text.map { $0 == "\"" || $0 == "\\" ? "'" : $0.isNewline || $0 == "\t" ? " " : $0 }
            .filter { !$0.unicodeScalars.contains { $0.value < 32 } }.prefix(200))
    }

    private static func manifest(_ plan: JarPlan, known: JarKnown) -> String {
        let meta = plan.inspection.metadata
        var lines = [
            "id = \"\(plan.modID)\"",
            "name = \"\(clean(meta.name))\"",
            "version = \"\(version(meta.version))\"",
            "description = \"Converted from a Java mod. Basic: no custom behaviour.\"",
        ]
        let authors = meta.authors.map(clean).filter { !$0.isEmpty }.prefix(8)
        if !authors.isEmpty { lines.append("authors = [" + authors.map { "\"\($0)\"" }.joined(separator: ", ") + "]") }
        lines += ["api = \"\(HorizonFormats.modAPI)\"", "side = \"both\"", "capabilities = [\"registries\"]"]
        let extra = plan.namespaces.filter { $0 != plan.modID }.sorted()
        if !extra.isEmpty { lines.append("namespaces = [" + extra.map { "\"\($0)\"" }.joined(separator: ", ") + "]") }
        // Loaded after what it builds on, without requiring it.
        let after = Set(meta.depends.map(modID)).intersection(known.mods).subtracting([plan.modID])
        if !after.isEmpty {
            lines += ["", "[dependencies]"] + after.sorted().map { "\($0) = { version = \"*\", optional = true }" }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func mcmeta(_ name: String, format: Int) -> Data {
        JarJSON.write(["pack": ["description": clean(name) + " (from .jar)", "pack_format": format,
                                "min_format": format, "max_format": format]])
    }

    /// Writes one file at a time. Returns how many were left out: too big, or programs.
    private static func zip(_ files: [String: Source], from jar: JarArchive, to url: URL) throws -> Int {
        try? FileManager.default.removeItem(at: url)
        let archive = try Archive(url: url, accessMode: .create)
        var left = 0
        var total = 0
        let programs: Set<String> = ["wasm", "exe", "dll", "so", "dylib", "class", "jar", "com", "bat", "cmd", "ps1"]
        let magic: [[UInt8]] = [[0, 0x61, 0x73, 0x6d], [0x7f, 0x45, 0x4c, 0x46], [0xfe, 0xed, 0xfa, 0xce], [0xce, 0xfa, 0xed, 0xfe],
                                [0xfe, 0xed, 0xfa, 0xcf], [0xcf, 0xfa, 0xed, 0xfe], [0xca, 0xfe, 0xba, 0xbe], [0xbe, 0xba, 0xfe, 0xca]]
        for path in files.keys.sorted() {
            try autoreleasepool {
                let data: Data
                switch files[path]! {
                case .data(let made): data = made
                case .copy(let from):
                    guard let read = jar.data(from) else { left += 1; return }
                    data = read
                }
                let start = Array(data.prefix(4))
                if programs.contains((path as NSString).pathExtension) || magic.contains(start) || start.starts(with: [0x23, 0x21])
                    || start.starts(with: [0x4d, 0x5a]) || total + data.count > maxTotal {
                    left += 1
                    return
                }
                total += data.count
                let packed = ["png", "ogg"].contains((path as NSString).pathExtension)
                try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count),
                                     compressionMethod: packed ? .none : .deflate) { position, size in
                    data.subdata(in: Int(position)..<Int(position) + size)
                }
            }
        }
        return left
    }
}
