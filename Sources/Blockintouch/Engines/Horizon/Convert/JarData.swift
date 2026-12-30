// A jar's data files brought to 26.4's formats: folder names, recipes, loot tables and tags as mods
// for 1.20 and 1.21 wrote them. What can't be expressed comes back as nil and is reported.

import Foundation

enum JarData {
    static func split(_ id: String) -> (namespace: String, path: String) {
        guard let colon = id.firstIndex(of: ":") else { return ("minecraft", id) }
        return (String(id[..<colon]), String(id[id.index(after: colon)...]))
    }

    static func full(_ id: String) -> String {
        let (namespace, path) = split(id)
        return namespace + ":" + path
    }

    private static let devices: Set<String> = ["con", "prn", "aux", "nul"]

    /// The names Horizon takes in a mod: lower case, digits, `_`, `.`, `-`.
    static func validPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.utf8.count <= 255, !part.hasSuffix("."),
                  part.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 46 || $0 == 45 })
            else { return false }
            let stem = String(part.prefix { $0 != "." })
            return !devices.contains(stem)
                && !(stem.count == 4 && (stem.hasPrefix("com") || stem.hasPrefix("lpt")) && stem.last != "0" && stem.last?.isNumber == true)
        }
    }

    /// 1.21 made the data folders singular.
    static func renamedFolders(_ rest: [String]) -> [String] {
        var parts = rest
        let folders = ["recipes": "recipe", "loot_tables": "loot_table", "advancements": "advancement",
                       "structures": "structure", "functions": "function", "item_modifiers": "item_modifier",
                       "predicates": "predicate"]
        let tags = ["blocks": "block", "items": "item", "fluids": "fluid", "entity_types": "entity_type",
                    "game_events": "game_event", "functions": "function"]
        if let first = parts.first, let new = folders[first] { parts[0] = new }
        if parts.first == "tags", parts.count > 1, let new = tags[parts[1]] { parts[1] = new }
        return parts
    }

    static func item(_ id: String) -> String {
        let renamed = ["minecraft:grass": "minecraft:short_grass", "minecraft:chain": "minecraft:iron_chain",
                       "minecraft:scute": "minecraft:turtle_scute"]
        let id = full(id)
        return renamed[id] ?? id
    }

    /// Forge's common tags are the "c" tags now.
    private static func tag(_ reference: String) -> String {
        let id = full(reference)
        return id.hasPrefix("forge:") ? "c:" + split(id).path : id
    }

    // MARK: - Recipes

    /// Nil when the recipe needs a mod's own machine or ingredient kind.
    static func recipe(_ old: [String: Any]) -> [String: Any]? {
        guard let type = (old["type"] as? String).map(full), type.hasPrefix("minecraft:") else { return nil }
        if type.hasPrefix("minecraft:crafting_special_") { return old }
        var recipe = old
        for key in ["ingredient", "base", "addition", "template", "input", "material", "source"] {
            guard let value = recipe[key] else { continue }
            guard let new = ingredient(value) else { return nil }
            recipe[key] = new
        }
        if let list = recipe["ingredients"] as? [Any] {
            let new = list.compactMap(ingredient)
            guard new.count == list.count else { return nil }
            recipe["ingredients"] = new
        }
        if let keys = recipe["key"] as? [String: Any] {
            var new: [String: Any] = [:]
            for (letter, value) in keys {
                guard let one = ingredient(value) else { return nil }
                new[letter] = one
            }
            recipe["key"] = new
        }
        if let value = recipe["result"] {
            var result: [String: Any]
            if let id = value as? String {
                result = ["id": item(id)]
            } else if var object = value as? [String: Any], let id = object["id"] as? String ?? object["item"] as? String {
                object["item"] = nil
                object["data"] = nil
                object["nbt"] = nil
                object["id"] = item(id)
                result = object
            } else {
                return nil
            }
            if let count = recipe.removeValue(forKey: "count") { result["count"] = count }
            recipe["result"] = result
        }
        return recipe
    }

    private static func ingredient(_ value: Any) -> Any? {
        if let id = value as? String { return id.hasPrefix("#") ? "#" + tag(String(id.dropFirst())) : item(id) }
        if let list = value as? [Any] {
            let new = list.compactMap { ingredient($0) as? String }
            guard new.count == list.count, !new.isEmpty else { return nil }
            if new.count == 1 { return new[0] }
            // A list holds items only.
            return new.contains { $0.hasPrefix("#") } ? nil : new
        }
        guard let object = value as? [String: Any], object["type"] == nil, object["fabric:type"] == nil,
              object["neoforge:ingredient_type"] == nil, object["components"] == nil, object["nbt"] == nil else { return nil }
        if let id = object["item"] as? String { return item(id) }
        if let name = object["tag"] as? String { return "#" + tag(name) }
        return nil
    }

    /// The item ids (not tags) a recipe asks for and makes.
    static func items(inRecipe recipe: [String: Any]) -> [String] {
        var found: [String] = []
        func add(_ value: Any?) {
            if let id = value as? String, !id.hasPrefix("#") { found.append(full(id)) }
            if let list = value as? [Any] { list.forEach(add) }
        }
        for key in ["ingredient", "ingredients", "base", "addition", "template", "input", "material", "source"] { add(recipe[key]) }
        (recipe["key"] as? [String: Any])?.values.forEach(add)
        add((recipe["result"] as? [String: Any])?["id"])
        return found
    }

    // MARK: - Loot

    /// 26.x names every type "type", one "condition" and "modifier" where there were lists.
    static func lootTable(_ table: [String: Any]) -> [String: Any] {
        var table = holder(table)
        if let pools = table["pools"] as? [[String: Any]] {
            table["pools"] = pools.map { pool -> [String: Any] in
                var pool = holder(pool)
                if let entries = pool["entries"] as? [[String: Any]] { pool["entries"] = entries.map(entry) }
                return pool
            }
        }
        return table
    }

    private static func entry(_ old: [String: Any]) -> [String: Any] {
        var new = holder(old)
        if let id = new["name"] as? String, full(new["type"] as? String ?? "") == "minecraft:item" { new["name"] = item(id) }
        if let children = new["children"] as? [[String: Any]] { new["children"] = children.map(entry) }
        return new
    }

    /// A table, pool, entry or function with its old `conditions` and `functions` lists.
    private static func holder(_ old: [String: Any]) -> [String: Any] {
        var new = old
        if let list = new.removeValue(forKey: "conditions") as? [[String: Any]] {
            let terms = list.map(condition)
            if terms.count == 1 {
                new["condition"] = terms[0]
            } else if !terms.isEmpty {
                new["condition"] = ["type": "minecraft:all_of", "terms": terms]
            }
        }
        if let list = new.removeValue(forKey: "functions") as? [[String: Any]], !list.isEmpty {
            new["modifier"] = list.map(modifier)
        }
        return new
    }

    static func modifier(_ old: [String: Any]) -> [String: Any] {
        var new = holder(old)
        if new["type"] == nil, let type = new.removeValue(forKey: "function") as? String { new["type"] = type }
        return new
    }

    static func condition(_ old: [String: Any]) -> [String: Any] {
        var new = old
        if new["type"] == nil, let type = new.removeValue(forKey: "condition") as? String { new["type"] = type }
        if let terms = new["terms"] as? [[String: Any]] { new["terms"] = terms.map(condition) }
        if let term = new["term"] as? [String: Any] { new["term"] = condition(term) }
        if full(new["type"] as? String ?? "") == "minecraft:match_tool", var predicate = new["predicate"] as? [String: Any] {
            if let enchantments = predicate.removeValue(forKey: "enchantments") as? [[String: Any]] {
                let list = enchantments.map { old -> [String: Any] in
                    var one = old
                    if let id = one.removeValue(forKey: "enchantment") { one["enchantments"] = id }
                    return one
                }
                predicate["predicates"] = ["minecraft:enchantments": list]
            }
            if let name = predicate.removeValue(forKey: "tag") as? String { predicate["items"] = "#" + tag(name) }
            new["predicate"] = predicate
        }
        return new
    }

    /// The item ids a loot table hands out by name.
    static func items(inLoot table: [String: Any]) -> [String] {
        var found: [String] = []
        func walk(_ entry: [String: Any]) {
            if full(entry["type"] as? String ?? "") == "minecraft:item", let id = entry["name"] as? String { found.append(full(id)) }
            (entry["children"] as? [[String: Any]] ?? []).forEach(walk)
        }
        for pool in table["pools"] as? [[String: Any]] ?? [] { (pool["entries"] as? [[String: Any]] ?? []).forEach(walk) }
        return found
    }

    /// What a block drops when the mod's own table can't be used: itself, as vanilla's blocks do.
    static func dropsItself(_ block: String, item: String, template: String) -> [String: Any] {
        func stateIs(_ name: String, _ value: String) -> [String: Any] {
            ["type": "minecraft:match_block", "blocks": block, "state": [name: value]]
        }
        var entry: [String: Any] = ["type": "minecraft:item", "name": item]
        var condition: [String: Any] = ["type": "minecraft:survives_explosion"]
        if template.hasSuffix("_slab") {
            entry["modifier"] = [["type": "minecraft:set_count", "count": 2, "condition": stateIs("type", "double")]]
        }
        if template.hasSuffix(":oak_door") { condition = stateIs("half", "lower") }
        return ["type": "minecraft:block", "pools": [["rolls": 1, "entries": [entry], "condition": condition]]]
    }

    // MARK: - Tags

    /// Values with their new names; `known` drops blocks and items that don't exist.
    static func tagValues(_ json: [String: Any], known: ((String) -> Bool)?) -> [Any] {
        (json["values"] as? [Any] ?? []).compactMap { value -> Any? in
            let object = value as? [String: Any]
            guard let text = value as? String ?? object?["id"] as? String else { return nil }
            let new: String
            if text.hasPrefix("#") {
                new = "#" + tag(String(text.dropFirst()))
            } else {
                new = item(text)
                if let known, !known(new) { return nil }
            }
            guard var object else { return new }
            object["id"] = new
            return object
        }
    }
}
