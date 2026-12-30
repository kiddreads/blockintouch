// Blocks and items Horizon can declare from a jar's blockstates, models and names. A mod's code says
// how they behave, and that can't be read, so each one copies the vanilla block or item it looks like.

import Foundation

struct JarBlock: Sendable {
    var id: String
    var template: String
    /// State properties the template doesn't have, with their values, default first.
    var properties: [String: [String]] = [:]
    /// Written instead of the jar's blockstate when its states can't be kept.
    var plainModel: String?
    var item = true
    /// The model its item shows when the jar has no item definition.
    var model: String
    var light: Int?
    var occludes: Bool?
    var wallBlock: String?
    /// "pickaxe" or "axe": the tool that mines it, when the mod doesn't say.
    var tool: String?
    /// Fence, wall and fence gate tags, which vanilla needs to connect them.
    var tags: [String] = []
}

struct JarItem: Sendable {
    var id: String
    var template: String
    /// `items/<name>.json` to write when the jar has none.
    var definition: String?
    /// `models/item/<name>.json` to write from a texture alone.
    var texture: String?
}

struct JarBlockReader {
    let jar: JarArchive
    let namespaces: Set<String>
    var names: [String: String] = [:]
    /// Item ids some recipe makes.
    var results: Set<String> = []
    private(set) var drawnByCode = 0
    private(set) var needsCode = 0

    init(jar: JarArchive, namespaces: Set<String>) {
        self.jar = jar
        self.namespaces = namespaces
        for namespace in namespaces {
            for (key, value) in jar.object("assets/\(namespace)/lang/en_us.json") ?? [:] {
                if let value = value as? String { names[key] = value }
            }
        }
    }

    // MARK: - Blocks

    private struct Template {
        var id: String
        var properties: [String: Set<String>] = [:]
        var tool: String?
        var tags: [String] = []
    }

    private static let flags: Set<String> = ["true", "false"]
    private static let sides: Set<String> = ["north", "south", "east", "west"]
    private static let heights: Set<String> = ["none", "low", "tall"]

    private static func template(for name: String) -> Template? {
        let wood = ["oak", "spruce", "birch", "jungle", "acacia", "cherry", "mangrove", "bamboo", "crimson", "warped",
                    "wood", "plank", "palm", "willow", "maple", "fir", "pine", "redwood"].contains { name.contains($0) }
        func ends(_ suffix: String) -> Bool { name.hasSuffix("_" + suffix) }
        func t(_ id: String, _ properties: [String: Set<String>] = [:], _ tool: String? = nil, _ tags: [String] = []) -> Template {
            Template(id: "minecraft:" + id, properties: properties, tool: tool, tags: tags)
        }
        let tool = wood ? "axe" : "pickaxe"
        if ends("stairs") {
            return t(wood ? "oak_stairs" : "stone_stairs",
                     ["facing": sides, "half": ["top", "bottom"], "waterlogged": flags,
                      "shape": ["straight", "inner_left", "inner_right", "outer_left", "outer_right"]], tool)
        }
        if ends("slab") { return t(wood ? "oak_slab" : "stone_slab", ["type": ["top", "bottom", "double"], "waterlogged": flags], tool) }
        if ends("fence_gate") {
            return t("oak_fence_gate", ["facing": sides, "open": flags, "powered": flags, "in_wall": flags], "axe", ["fence_gates"])
        }
        if ends("fence") {
            return t("oak_fence", ["north": flags, "south": flags, "east": flags, "west": flags, "waterlogged": flags],
                     tool, [wood ? "wooden_fences" : "fences"])
        }
        if ends("trapdoor") {
            return t("oak_trapdoor", ["facing": sides, "half": ["top", "bottom"], "open": flags, "powered": flags,
                                      "waterlogged": flags], tool)
        }
        if ends("door") {
            return t("oak_door", ["facing": sides, "half": ["upper", "lower"], "hinge": ["left", "right"], "open": flags,
                                  "powered": flags], tool)
        }
        if ends("button") {
            return t(wood ? "oak_button" : "stone_button",
                     ["face": ["floor", "wall", "ceiling"], "facing": sides, "powered": flags])
        }
        if ends("pressure_plate") { return t(wood ? "oak_pressure_plate" : "stone_pressure_plate", ["powered": flags], tool) }
        if ends("pane") {
            return t("glass_pane", ["north": flags, "south": flags, "east": flags, "west": flags, "waterlogged": flags])
        }
        if ends("wall_torch") { return t("wall_torch", ["facing": sides]) }
        if ends("torch") { return t("torch") }
        if ends("wall") {
            return t("cobblestone_wall", ["up": flags, "north": heights, "south": heights, "east": heights, "west": heights,
                                          "waterlogged": flags], "pickaxe", ["walls"])
        }
        if ends("log") || ends("wood") || ends("stem") || ends("hyphae") { return t("oak_log", ["axis": ["x", "y", "z"]], "axe") }
        if ends("pillar") { return t("quartz_pillar", ["axis": ["x", "y", "z"]], "pickaxe") }
        if ends("leaves") {
            return t("oak_leaves", ["distance": ["1", "2", "3", "4", "5", "6", "7"], "persistent": flags, "waterlogged": flags])
        }
        if ends("carpet") { return t("white_carpet") }
        if ends("lantern") { return t("lantern", ["hanging": flags, "waterlogged": flags], "pickaxe") }
        return nil
    }

    /// The vanilla full block whose sound and mining it most likely shares.
    private static func material(_ name: String) -> Template {
        func has(_ words: [String]) -> Bool { words.contains { name.contains($0) } }
        func t(_ id: String, _ tool: String?) -> Template { Template(id: "minecraft:" + id, tool: tool) }
        if has(["glass"]) { return t("glass", nil) }
        if has(["wool", "cloth", "plush"]) { return t("white_wool", nil) }
        if has(["planks", "wood", "crate", "bookshelf", "log", "barrel", "table", "shelf", "chair"]) { return t("oak_planks", "axe") }
        if has(["dirt", "mud", "soil"]) { return t("dirt", nil) }
        if name.hasSuffix("_ore") { return t("iron_ore", "pickaxe") }
        if has(["iron", "steel", "copper", "silver", "bronze", "brass", "metal", "gold", "_block", "block_of"])
            && !has(["stone", "brick"]) { return t("iron_block", "pickaxe") }
        return t("stone", "pickaxe")
    }

    /// Property values each block's blockstate asks for, in the order first seen.
    private static func states(_ blockstate: [String: Any]) -> [String: [String]] {
        var found: [String: [String]] = [:]
        func add(_ key: String, _ value: String) {
            if !(found[key] ?? []).contains(value) { found[key, default: []].append(value) }
        }
        for key in (blockstate["variants"] as? [String: Any] ?? [:]).keys.sorted() where key != "normal" {
            for pair in key.split(separator: ",") {
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2 { add(parts[0], parts[1]) }
            }
        }
        func when(_ value: Any?) {
            for (key, value) in (value as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
                if key == "OR" || key == "AND" {
                    (value as? [Any] ?? []).forEach(when)
                } else {
                    let text = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() ? String($0.boolValue) : $0.stringValue }
                        ?? value as? String ?? ""
                    for one in text.split(separator: "|") { add(key, String(one.drop { $0 == "!" })) }
                }
            }
        }
        for part in blockstate["multipart"] as? [[String: Any]] ?? [] { when(part["when"]) }
        return found
    }

    private static func model(_ value: Any?) -> String? {
        (value as? [String: Any] ?? (value as? [Any])?.first as? [String: Any])?["model"] as? String
    }

    /// The model that shows the block at rest.
    private static func primaryModel(_ blockstate: [String: Any]) -> String? {
        if let variants = blockstate["variants"] as? [String: Any], !variants.isEmpty {
            let usual = ["facing=north", "half=bottom", "half=lower", "type=bottom", "axis=y", "open=false", "lit=false", "age=0"]
            let key = variants.keys.sorted().max { a, b in
                usual.filter { a.contains($0) }.count < usual.filter { b.contains($0) }.count
            }
            let best = variants[""] != nil ? "" : key ?? ""
            return model(variants[best])
        }
        return (blockstate["multipart"] as? [[String: Any]])?.compactMap { model($0["apply"]) }.first
    }

    private enum Shape { case cube, partial, cross, crop, code }

    private func modelPath(_ id: String) -> String {
        let (namespace, path) = JarData.split(id)
        return "assets/\(namespace)/models/\(path).json"
    }

    /// Follows the model's parents to see what it is drawn as.
    private func shape(of id: String) -> Shape {
        var id = id
        for _ in 0..<12 {
            let (namespace, path) = JarData.split(id)
            if namespace == "minecraft" && !jar.has(modelPath(id)) {
                if ["block/cross", "block/tinted_cross"].contains(path) { return .cross }
                if path == "block/crop" { return .crop }
                let full = ["block/cube", "block/leaves", "block/block"].contains(path) || path.hasPrefix("block/cube_")
                    && !path.contains("inner") || path.hasPrefix("block/orientable") || path.hasPrefix("block/template_glazed")
                return full && path != "block/block" ? .cube : .partial
            }
            guard let json = jar.object(modelPath(id)) else { return namespaces.contains(namespace) ? .code : .partial }
            if let elements = json["elements"] as? [[String: Any]] {
                let from = elements.first?["from"] as? [Double], to = elements.first?["to"] as? [Double]
                return from == [0, 0, 0] && to == [16, 16, 16] ? .cube : .partial
            }
            guard let parent = json["parent"] as? String else { return json["loader"] != nil ? .code : .partial }
            id = parent
        }
        return .partial
    }

    private func hasItem(_ namespace: String, _ name: String) -> Bool {
        jar.has("assets/\(namespace)/items/\(name).json") || jar.has("assets/\(namespace)/models/item/\(name).json")
    }

    private static func plain(_ values: [String: [String]]) -> Bool {
        let ok: (String) -> Bool = { !$0.isEmpty && $0.allSatisfy { "abcdefghijklmnopqrstuvwxyz0123456789_".contains($0) } }
        return values.allSatisfy { ok($0.key) && $0.value.allSatisfy(ok) }
            && values.values.reduce(1) { min($0 * $1.count, 1 << 20) } <= 64
    }

    mutating func blocks() -> [JarBlock] {
        var found: [JarBlock] = []
        for path in jar.paths {
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count >= 4, parts[0] == "assets", parts[2] == "blockstates", namespaces.contains(parts[1]),
                  path.hasSuffix(".json") else { continue }
            let namespace = parts[1]
            let name = String(parts.dropFirst(3).joined(separator: "/").dropLast(5))
            guard !name.contains("/"), JarData.validPath(path), let blockstate = jar.object(path) else { continue }
            guard let primary = Self.primaryModel(blockstate) else { needsCode += 1; continue }
            let shape = shape(of: primary)
            if shape == .code { drawnByCode += 1; continue }

            var values = Self.states(blockstate)
            values["waterlogged"] = nil
            var block = JarBlock(id: namespace + ":" + name, template: "minecraft:stone", model: primary)
            var chosen: Template?
            if let special = Self.template(for: name),
               values.allSatisfy({ key, list in special.properties[key].map { Set(list).isSubset(of: $0) } ?? true }) {
                chosen = special
            } else if shape == .cross {
                chosen = Template(id: "minecraft:poppy")
            } else if shape == .crop && Set(values["age"] ?? []).isSubset(of: ["0", "1", "2", "3", "4", "5", "6", "7"]) {
                chosen = Template(id: "minecraft:wheat", properties: ["age": ["0", "1", "2", "3", "4", "5", "6", "7"]])
            } else if Set(values.keys) == ["axis"] && Set(values["axis"] ?? []).isSubset(of: ["x", "y", "z"]) {
                chosen = Template(id: "minecraft:oak_log", properties: ["axis": ["x", "y", "z"]], tool: "axe")
            } else if let facing = values["facing"], Set(facing).isSubset(of: Self.sides) {
                chosen = Template(id: "minecraft:magenta_glazed_terracotta", properties: ["facing": Self.sides], tool: "pickaxe")
            }
            let template = chosen ?? Self.material(name)
            var extra = values.filter { template.properties[$0.key] == nil }
            for (key, list) in extra where Set(list).isSubset(of: Self.flags) { extra[key] = ["false", "true"] }
            for (key, list) in extra where list.first != "false" {
                extra[key] = list.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
            }
            if Self.plain(extra) {
                block.properties = extra
            } else {
                block.plainModel = primary
            }
            block.template = template.id
            block.tool = template.tool
            block.tags = template.tags
            // A shape that isn't a full cube must not hide the faces around it.
            let plainCube = ["minecraft:stone", "minecraft:iron_block", "minecraft:iron_ore", "minecraft:oak_planks",
                             "minecraft:white_wool", "minecraft:dirt", "minecraft:magenta_glazed_terracotta",
                             "minecraft:oak_log"].contains(template.id)
            if plainCube && shape != .cube { block.occludes = false }
            if (name.contains("lamp") || name.contains("glow")) && values["lit"] == nil { block.light = 15 }
            block.item = hasItem(namespace, name) || results.contains(block.id)
                || !name.hasSuffix("wall_torch") && !name.hasPrefix("potted_") && names["block.\(namespace).\(name)"] != nil
                && !jar.paths.contains { $0.hasPrefix("assets/\(namespace)/models/item/") || $0.hasPrefix("assets/\(namespace)/items/") }
            if ["minecraft:wall_torch", "minecraft:wheat"].contains(block.template) { block.item = false }
            found.append(block)
        }
        // A torch places its wall form.
        for index in found.indices where found[index].template == "minecraft:torch" && found[index].item {
            let (namespace, name) = JarData.split(found[index].id)
            let wall = namespace + ":" + name.dropLast("torch".count) + "wall_torch"
            if found.contains(where: { $0.id == wall && !$0.item && $0.template == "minecraft:wall_torch" }) {
                found[index].wallBlock = wall
            }
        }
        return found
    }

    // MARK: - Items

    private static func itemTemplate(_ name: String) -> String {
        for kind in ["sword", "pickaxe", "axe", "shovel", "hoe", "helmet", "chestplate", "leggings", "boots"]
        where name.hasSuffix("_" + kind) {
            return "minecraft:iron_" + kind
        }
        return "minecraft:stick"
    }

    /// Items that aren't a block's own.
    mutating func items(blocks: [JarBlock]) -> [JarItem] {
        let taken = Set(blocks.map(\.id))
        var found: [JarItem] = []
        for namespace in namespaces.sorted() {
            var defined: Set<String> = []
            var modelled: Set<String> = []
            var textured: Set<String> = []
            for path in jar.paths {
                func leaf(_ prefix: String, _ suffix: String) -> String? {
                    guard path.hasPrefix(prefix), path.hasSuffix(suffix) else { return nil }
                    let name = String(path.dropFirst(prefix.count).dropLast(suffix.count))
                    return name.contains("/") || !JarData.validPath(path) ? nil : name
                }
                if let name = leaf("assets/\(namespace)/items/", ".json") { defined.insert(name) }
                if let name = leaf("assets/\(namespace)/models/item/", ".json") { modelled.insert(name) }
                if let name = leaf("assets/\(namespace)/textures/item/", ".png") { textured.insert(name) }
            }
            // Models another item model switches to (a bow's pulling frames) aren't items.
            var frames: Set<String> = []
            for name in modelled {
                for override in jar.object("assets/\(namespace)/models/item/\(name).json")?["overrides"] as? [[String: Any]] ?? [] {
                    if let model = override["model"] as? String { frames.insert(JarData.split(model).path) }
                }
            }
            let prefix = "item.\(namespace)."
            let named = Set(names.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
            let made = Set(results.filter { $0.hasPrefix(namespace + ":") }.map { JarData.split($0).path })
            var candidates = defined.union(modelled).union(named.intersection(textured))
            if !named.isEmpty { candidates = candidates.filter { named.contains($0) || made.contains($0) || defined.contains($0) } }
            for name in candidates.sorted() {
                let id = namespace + ":" + name
                if taken.contains(id) || frames.contains("item/" + name) || !JarData.validPath("data/\(namespace)/\(name)") { continue }
                // A spawn egg needs its mob, a bucket its fluid: both are code.
                if name.hasSuffix("_spawn_egg") || name.hasSuffix("_bucket") { needsCode += 1; continue }
                var item = JarItem(id: id, template: Self.itemTemplate(name))
                if !defined.contains(name) {
                    if modelled.contains(name) {
                        item.definition = "\(namespace):item/\(name)"
                    } else if textured.contains(name) {
                        item.definition = "\(namespace):item/\(name)"
                        item.texture = "\(namespace):item/\(name)"
                    } else {
                        continue
                    }
                }
                found.append(item)
            }
        }
        return found
    }

    /// "ruby_block" → "Ruby Block".
    static func title(_ name: String) -> String {
        name.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}
