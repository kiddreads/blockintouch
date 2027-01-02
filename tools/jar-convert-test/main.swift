// Tests for "Convert .jar" (Engines/Horizon/Convert): small jars are made here, converted, and what comes
// out is held to the rules Horizon loads content mods by (horizon-mod-package). Run: tools/jar-convert-test/run.sh

import Foundation
import ZIPFoundation

var failures = 0
var checks = 0
func expect(_ condition: Bool, _ what: String, file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if !condition {
        failures += 1
        print("FAIL \(what) (line \(line))")
    }
}

let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jar-convert-test-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

func makeJar(_ name: String, _ files: [String: Any]) throws -> URL {
    let url = root.appendingPathComponent(name)
    let archive = try Archive(url: url, accessMode: .create)
    for (path, value) in files.sorted(by: { $0.key < $1.key }) {
        let data: Data
        if let text = value as? String { data = Data(text.utf8) }
        else if let raw = value as? Data { data = raw }
        else { data = try JSONSerialization.data(withJSONObject: value) }
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) {
            position, size in data.subdata(in: Int(position)..<Int(position) + size)
        }
    }
    return url
}

func json(_ archive: JarArchive, _ path: String) -> [String: Any] { archive.object(path) ?? [:] }

let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
let classFile = Data([0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 61])
let vanilla: Set<String> = ["minecraft:stick", "minecraft:stone", "minecraft:diamond", "minecraft:iron_ingot",
                            "minecraft:short_grass", "minecraft:red_dye"]

func cube(_ texture: String) -> [String: Any] { ["parent": "minecraft:block/cube_all", "textures": ["all": texture]] }
func single(_ model: String) -> [String: Any] { ["variants": ["": ["model": model]]] }

/// The vanilla states of the templates used, for the check that a blockstate only asks for states that exist.
let templateStates: [String: Set<String>] = [
    "stone_stairs": ["facing", "half", "shape", "waterlogged"], "oak_stairs": ["facing", "half", "shape", "waterlogged"],
    "stone_slab": ["type", "waterlogged"], "oak_slab": ["type", "waterlogged"], "iron_block": [], "stone": [],
    "oak_fence": ["north", "south", "east", "west", "waterlogged"], "poppy": [], "glass": [], "torch": [],
    "wall_torch": ["facing"], "oak_planks": [], "magenta_glazed_terracotta": ["facing"],
]

/// What `horizon-mod-package` refuses a content mod for.
func horizonRules(_ mod: URL, _ what: String) throws {
    guard let manifest = HorizonFormats.manifest(of: mod) else { return expect(false, "\(what): manifest reads") }
    expect(manifest.blocked == nil, "\(what): Horizon on iPad loads it")
    let zip = try JarArchive(mod)
    for path in zip.paths where path != "horizon-mod.toml" {
        let parts = path.split(separator: "/").map(String.init)
        expect(["assets", "data"].contains(parts[0]) && JarData.validPath(path), "\(what): plain path \(path)")
        let namespace = parts[1]
        let owned = manifest.namespaces.contains(namespace)
        let shared = parts[0] == "data" && ["minecraft", "c"].contains(namespace) && parts[2] == "tags"
        let vanillaAsset = parts[0] == "assets" && namespace == "minecraft" && ["atlases", "items"].contains(parts[2])
        expect(owned || shared || vanillaAsset, "\(what): owned namespace \(path)")
        if parts[0] == "data" && parts.count > 4 && parts[2] == "horizon" && parts[3] == "block" {
            let block = json(zip, path)
            expect(Set(block.keys).isSubset(of: ["template", "properties", "state_properties", "item", "wall_block"]),
                   "\(what): block keys \(path)")
            let template = JarData.split(block["template"] as? String ?? "").path
            let extra = Set((block["state_properties"] as? [String: Any] ?? [:]).keys)
            expect(templateStates[template] != nil, "\(what): known template \(template)")
            expect(extra.isDisjoint(with: templateStates[template] ?? []), "\(what): no state of the template redeclared \(path)")
        }
    }
}

// MARK: - A content mod for 1.21

let gems = try makeJar("ruby-gems-2.1+mc1.21.1.jar", [
    "fabric.mod.json": """
    { "schemaVersion": 1, "id": "ruby-gems", "version": "2.1+mc1.21.1", "name": "Ruby \\"Gems\\"",
      "authors": ["Ann", {"name": "Bo"}], // a comment
      "depends": { "fabricloader": ">=0.15", "minecraft": "~1.21", "fabric-api": "*" }, }
    """,
    "ruby-gems.mixins.json": ["package": "gems.mixin"],
    "gems/RubyGems.class": classFile,
    "gems/block/PressBlockEntity.class": classFile,
    "assets/ruby-gems/lang/en_us.json": [
        "block.ruby-gems.ruby_block": "Block of Ruby", "item.ruby-gems.ruby": "Ruby", "item.ruby-gems.ruby_sword": "Ruby Sword",
    ],
    "assets/ruby-gems/blockstates/ruby_block.json": single("ruby-gems:block/ruby_block"),
    "assets/ruby-gems/models/block/ruby_block.json": cube("ruby-gems:block/ruby_block"),
    "assets/ruby-gems/models/item/ruby_block.json": ["parent": "ruby-gems:block/ruby_block"],
    "assets/ruby-gems/textures/block/ruby_block.png": png,
    "assets/ruby-gems/textures/block/Bad Name.png": png,
    "assets/ruby-gems/blockstates/ruby_stairs.json": ["variants": [
        "facing=east,half=bottom,shape=straight": ["model": "ruby-gems:block/ruby_stairs"],
        "facing=north,half=top,shape=inner_left": ["model": "ruby-gems:block/ruby_stairs", "y": 90],
    ]],
    "assets/ruby-gems/models/block/ruby_stairs.json": ["parent": "minecraft:block/stairs"],
    "assets/ruby-gems/models/item/ruby_stairs.json": ["parent": "ruby-gems:block/ruby_stairs"],
    "assets/ruby-gems/blockstates/ruby_slab.json": ["variants": [
        "type=bottom": ["model": "ruby-gems:block/ruby_slab"], "type=double": ["model": "ruby-gems:block/ruby_block"],
    ]],
    "assets/ruby-gems/models/block/ruby_slab.json": ["parent": "minecraft:block/slab"],
    "assets/ruby-gems/models/item/ruby_slab.json": ["parent": "ruby-gems:block/ruby_slab"],
    "assets/ruby-gems/blockstates/press.json": ["variants": [
        "lit=false,facing=north": ["model": "ruby-gems:block/press"], "lit=true,facing=south": ["model": "ruby-gems:block/press"],
    ]],
    "assets/ruby-gems/models/block/press.json": cube("ruby-gems:block/ruby_block"),
    "assets/ruby-gems/models/item/press.json": ["parent": "ruby-gems:block/press"],
    "assets/ruby-gems/blockstates/ruby_flower.json": single("ruby-gems:block/ruby_flower"),
    "assets/ruby-gems/models/block/ruby_flower.json": ["parent": "minecraft:block/cross"],
    "assets/ruby-gems/models/item/ruby_flower.json": ["parent": "minecraft:item/generated"],
    // drawn by code: the model isn't in the jar
    "assets/ruby-gems/blockstates/pipe.json": single("ruby-gems:block/pipe"),
    "assets/ruby-gems/models/item/ruby.json": ["parent": "minecraft:item/generated", "textures": ["layer0": "ruby-gems:item/ruby"]],
    "assets/ruby-gems/models/item/ruby_sword.json": [
        "parent": "minecraft:item/handheld", "overrides": [["model": "ruby-gems:item/ruby_sword_glow"]],
    ],
    "assets/ruby-gems/models/item/ruby_sword_glow.json": ["parent": "minecraft:item/handheld"],
    "assets/ruby-gems/textures/item/ruby.png": png,
    "assets/ruby-gems/textures/entity/golem.png": png,
    "data/ruby-gems/recipes/ruby_block.json": [
        "type": "minecraft:crafting_shaped", "pattern": ["###", "###", "###"], "key": ["#": ["item": "ruby-gems:ruby"]],
        "result": ["item": "ruby-gems:ruby_block"],
    ],
    "data/ruby-gems/recipes/ruby_sword.json": [
        "type": "minecraft:crafting_shaped", "pattern": ["#", "#", "|"],
        "key": ["#": ["tag": "forge:gems/ruby"], "|": ["item": "minecraft:stick"]], "result": ["item": "ruby-gems:ruby_sword", "count": 1],
    ],
    "data/ruby-gems/recipes/ruby_smelting.json": [
        "type": "minecraft:smelting", "ingredient": ["item": "minecraft:stone"], "result": "ruby-gems:ruby", "experience": 1.0,
    ],
    "data/ruby-gems/recipes/pressing.json": ["type": "ruby-gems:pressing", "ingredient": ["item": "ruby-gems:ruby"]],
    "data/ruby-gems/recipes/from_other_mod.json": [
        "type": "minecraft:crafting_shapeless", "ingredients": [["item": "create:brass"]], "result": ["item": "ruby-gems:ruby"],
    ],
    "data/create/recipes/compat.json": [
        "type": "minecraft:crafting_shapeless", "ingredients": [["item": "minecraft:stick"]], "result": ["item": "create:x"],
    ],
    "data/ruby-gems/loot_tables/blocks/ruby_block.json": [
        "type": "minecraft:block",
        "pools": [["rolls": 1, "conditions": [["condition": "minecraft:survives_explosion"]], "entries": [[
            "type": "minecraft:alternatives", "children": [
                ["type": "minecraft:item", "name": "ruby-gems:ruby_block", "conditions": [["condition": "minecraft:match_tool",
                    "predicate": ["enchantments": [["enchantment": "minecraft:silk_touch", "levels": ["min": 1]]]]]]],
                ["type": "minecraft:item", "name": "ruby-gems:ruby",
                 "functions": [["function": "minecraft:set_count", "count": 9]]],
            ],
        ]]]],
    ],
    "data/ruby-gems/tags/items/gems.json": ["values": ["ruby-gems:ruby", "create:brass", "#forge:gems"]],
    "data/minecraft/tags/blocks/mineable/pickaxe.json": ["replace": true, "values": ["ruby-gems:ruby_block", "create:x"]],
    "data/forge/tags/items/gems/ruby.json": ["values": ["ruby-gems:ruby"]],
    "data/c/tags/items/gems/ruby.json": ["values": ["ruby-gems:ruby"]],
    "data/ruby-gems/worldgen/configured_feature/ore.json": ["type": "minecraft:ore"],
])

let gemsJar = try JarArchive(gems)
let gemsInfo = JarInspector.inspect(gemsJar)
expect(gemsInfo.metadata.id == "ruby-gems", "fabric id")
expect(gemsInfo.metadata.name == "Ruby \"Gems\"", "name through comments and a trailing comma")
expect(gemsInfo.metadata.authors == ["Ann", "Bo"], "authors")
expect(gemsInfo.metadata.minecraft == "1.21.1", "the file name's patch of the range: \(gemsInfo.metadata.minecraft ?? "nil")")
expect(gemsInfo.metadata.depends == ["fabric-api"], "depends without the platform: \(gemsInfo.metadata.depends)")
expect(gemsInfo.metadata.loaders == [.fabric], "loader")
expect(gemsInfo.classes == 2, "classes")
expect(gemsInfo.codeFeatures == ["machines", "entities", "mixins"], "code features \(gemsInfo.codeFeatures)")

let work = root.appendingPathComponent("gems-out")
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
let plan = JarConverter.plan(gemsJar, gemsInfo)
let blocks = Dictionary(uniqueKeysWithValues: plan.blocks.map { (JarData.split($0.id).path, $0) })
expect(Set(blocks.keys) == ["ruby_block", "ruby_stairs", "ruby_slab", "press", "ruby_flower"], "blocks \(blocks.keys.sorted())")
expect(Set(plan.items.map(\.id)) == ["ruby-gems:ruby", "ruby-gems:ruby_sword"], "items \(plan.items.map(\.id))")
expect(plan.items.first { $0.id.hasSuffix("sword") }?.template == "minecraft:iron_sword", "a sword copies a sword")
expect(blocks["ruby_block"]?.template == "minecraft:iron_block", "material")
expect(blocks["ruby_stairs"]?.template == "minecraft:stone_stairs", "stairs keep their states")
expect(blocks["ruby_stairs"]?.properties.isEmpty == true, "stairs declare nothing")
expect(blocks["ruby_slab"]?.template == "minecraft:stone_slab", "slab")
expect(blocks["ruby_flower"]?.template == "minecraft:poppy", "cross")
expect(blocks["press"]?.template == "minecraft:magenta_glazed_terracotta", "facing")
expect(blocks["press"]?.properties == ["lit": ["false", "true"]], "extra state \(blocks["press"]?.properties ?? [:])")
expect(plan.codeOnlyThings == 1, "the block drawn by code is left out")

let output = try JarConverter.write(plan, known: JarKnown(vanillaItems: vanilla), into: work)
expect(output.mod?.lastPathComponent == "ruby_gems.hmod", "mod id")
expect(output.resourcePack == nil && output.dataPack == nil, "nothing vanilla changes")
if let url = output.mod {
    let mod = try JarArchive(url)
    expect(HorizonFormats.manifest(of: url)?.namespaces == ["ruby_gems", "ruby-gems"], "namespaces")
    expect(HorizonFormats.manifest(of: url)?.version == "2.1.0", "semver")
    expect(HorizonFormats.manifest(of: url)?.name == "Ruby 'Gems'", "name")
    let shaped = json(mod, "data/ruby-gems/recipe/ruby_block.json")
    expect((shaped["key"] as? [String: String]) == ["#": "ruby-gems:ruby"], "ingredients become ids")
    expect((shaped["result"] as? [String: String]) == ["id": "ruby-gems:ruby_block"], "result id")
    expect((json(mod, "data/ruby-gems/recipe/ruby_sword.json")["key"] as? [String: String])?["#"] == "#c:gems/ruby", "forge tag")
    expect(json(mod, "data/ruby-gems/recipe/ruby_smelting.json")["ingredient"] as? String == "minecraft:stone", "smelting")
    expect(!mod.has("data/ruby-gems/recipe/pressing.json"), "a mod's own recipe type is left out")
    expect(!mod.has("data/ruby-gems/recipe/from_other_mod.json"), "a recipe with a missing item is left out")
    expect(!mod.paths.contains { $0.contains("create") }, "compat data is left out")
    expect(!mod.paths.contains { $0.contains("worldgen") }, "old worldgen is left out")
    expect(!mod.paths.contains { $0.contains("Bad Name") }, "a name Horizon refuses")
    expect(!mod.paths.contains { $0.contains("forge") || $0.hasSuffix(".class") }, "no forge namespace, no classes")

    let loot = json(mod, "data/ruby-gems/loot_table/blocks/ruby_block.json")
    let pool = (loot["pools"] as? [[String: Any]])?.first ?? [:]
    expect((pool["condition"] as? [String: String]) == ["type": "minecraft:survives_explosion"], "pool condition")
    let children = ((pool["entries"] as? [[String: Any]])?.first?["children"] as? [[String: Any]]) ?? []
    let silk = children.first?["condition"] as? [String: Any]
    expect(silk?["type"] as? String == "minecraft:match_tool", "entry condition")
    expect((silk?["predicate"] as? [String: Any])?["predicates"] != nil, "silk touch predicate")
    expect(((children.last?["modifier"] as? [[String: Any]])?.first?["type"] as? String) == "minecraft:set_count", "modifier")
    expect(mod.has("data/ruby-gems/loot_table/blocks/ruby_slab.json"), "a block without a table drops itself")

    let tags = json(mod, "data/ruby-gems/tags/item/gems.json")["values"] as? [String]
    expect(tags == ["ruby-gems:ruby", "#c:gems"], "tag values \(tags ?? [])")
    let mineable = json(mod, "data/minecraft/tags/block/mineable/pickaxe.json")
    expect(mineable["replace"] == nil, "never replaces vanilla's tag")
    expect((mineable["values"] as? [String])?.contains("create:x") == false, "unknown block in a tag")
    expect((mineable["values"] as? [String])?.contains("ruby-gems:ruby_stairs") == true, "pickaxe for the stone ones")
    expect((json(mod, "data/c/tags/item/gems/ruby.json")["values"] as? [String]) == ["ruby-gems:ruby"], "forge and c merge")

    expect(mod.has("assets/ruby-gems/items/ruby_block.json") && mod.has("assets/ruby-gems/items/ruby.json"), "item definitions")
    let lang = json(mod, "assets/ruby-gems/lang/en_us.json")
    expect(lang["block.ruby-gems.ruby_block"] as? String == "Block of Ruby", "the jar's names stay")
    expect(lang["block.ruby-gems.ruby_slab"] as? String == "Ruby Slab", "missing names are filled in")
    let tab = json(mod, "data/ruby_gems/horizon/creative_tab/all.json")
    expect((tab["items"] as? [String])?.count == 7, "creative tab")
}
expect(output.converted.contains("5 blocks (basic: no custom behaviour)"), "report blocks \(output.converted)")
expect(output.converted.contains("3 recipes"), "report recipes \(output.converted)")
expect(output.notConverted.contains("code features (machines, entities, mixins)"), "report code \(output.notConverted)")
expect(output.notConverted.contains("2 recipes that need code or other mods"), "report bad recipes \(output.notConverted)")

// MARK: - Code only, a library, NeoForge, vanilla changes

let engine = try makeJar("minimap-1.0.jar", [
    "fabric.mod.json": ["schemaVersion": 1, "id": "minimap", "version": "1.0", "name": "Minimap", "depends": ["minecraft": "1.21.x"]],
    "minimap/Mixins.mixins.json": [:], "minimap.mixins.json": [:], "minimap/Map.class": classFile,
    "assets/minimap/lang/en_us.json": ["key.minimap.open": "Open map"], "assets/minimap/textures/gui/frame.png": png,
    "data/c/tags/items/maps.json": ["values": ["minimap:map"]],
])
let api = try makeJar("fabric-api-0.100.jar", [
    "fabric.mod.json": ["schemaVersion": 1, "id": "fabric-api", "version": "0.100.0", "name": "Fabric API"],
    "META-INF/jars/fabric-item-api.jar": Data([0x50, 0x4b]),
])
let neo = try makeJar("lamps-neoforge.jar", [
    "META-INF/neoforge.mods.toml": """
    modLoader="javafml"
    loaderVersion="[4,)"
    [[mods]]
    modId="lamps"
    version="${file.jarVersion}"
    displayName="Lamps"
    description='''
    Lights.
    '''
    [[dependencies.lamps]]
    modId="neoforge"
    type="required"
    versionRange="[21.1,)"
    [[dependencies.lamps]]
    modId="minecraft"
    type="required"
    versionRange="[1.21.1,1.22)"
    [[dependencies.lamps]]
    modId="ruby_gems"
    type="required"
    versionRange="[2,)"
    """,
    "META-INF/MANIFEST.MF": "Manifest-Version: 1.0\r\nImplementation-Version: 3.4.5\r\n",
    "assets/lamps/lang/en_us.json": ["block.lamps.ruby_lamp": "Ruby Lamp"],
    "assets/lamps/blockstates/ruby_lamp.json": single("lamps:block/ruby_lamp"),
    "assets/lamps/models/block/ruby_lamp.json": cube("lamps:block/ruby_lamp"),
    "assets/lamps/models/item/ruby_lamp.json": ["parent": "lamps:block/ruby_lamp"],
    "data/lamps/recipe/ruby_lamp.json": [
        "type": "minecraft:crafting_shapeless", "ingredients": ["ruby-gems:ruby", "minecraft:stick"], "result": ["id": "lamps:ruby_lamp"],
    ],
])
let neoMeta = JarInspector.metadata(try JarArchive(neo))
expect(neoMeta.loaders == [.neoforge] && neoMeta.id == "lamps" && neoMeta.version == "3.4.5", "neoforge \(neoMeta)")
expect(neoMeta.minecraft == "1.21.1" && neoMeta.depends == ["ruby_gems"], "neoforge range and depends \(neoMeta)")

let textures = try makeJar("dark-gui.jar", [
    "fabric.mod.json": ["schemaVersion": 1, "id": "darkgui", "version": "1", "name": "Dark GUI"],
    "assets/minecraft/textures/block/stone.png": png,
])
let tweaks = try makeJar("tweaks.jar", [
    "fabric.mod.json": ["schemaVersion": 1, "id": "tweaks", "version": "1.0.0", "name": "Tweaks", "depends": ["minecraft": ">=26.1"]],
    "data/minecraft/recipe/stick.json": [
        "type": "minecraft:crafting_shapeless", "ingredients": ["minecraft:stone"], "result": ["id": "minecraft:stick", "count": 4],
    ],
])

// MARK: - All together, into an installation

let instance = root.appendingPathComponent("instance")
try FileManager.default.createDirectory(at: instance.appendingPathComponent("saves/Home"), withIntermediateDirectories: true)
FileManager.default.createFile(atPath: instance.appendingPathComponent("saves/Home/level.dat").path, contents: Data([0]))
let content = HorizonContent(instance: instance)
let notAJar = root.appendingPathComponent("broken.jar")
try Data("nope".utf8).write(to: notAJar)

let batch = JarImport.run([neo, gems, engine, api, textures, tweaks, notAJar], content: content, world: nil,
                          vanillaItems: vanilla, work: root.appendingPathComponent("work")) { _, _ in }
let reports = Dictionary(uniqueKeysWithValues: batch.reports.map { ($0.fileName, $0) })
func report(_ url: URL) -> JarReport { reports[url.lastPathComponent]! }

expect(report(gems).kind == .partial, "gems partial \(report(gems).kind) \(report(gems).notes)")
expect(report(engine).kind == .codeOnly, "code only \(report(engine).kind) \(report(engine).converted)")
expect(report(engine).verdict == "Can’t convert: everything is code", "verdict")
expect(report(api).kind == .library, "library")
expect(report(textures).kind == .full, "textures only \(report(textures).kind) \(report(textures).notConverted)")
expect(report(tweaks).kind == .full, "data only \(report(tweaks).kind) \(report(tweaks).notConverted)")
expect(report(notAJar).kind == .failed, "not a zip")
expect(report(neo).kind == .full, "neo full \(report(neo).kind) \(report(neo).notConverted)")
// the recipe that needs the other jar's item stayed
expect(report(neo).converted.contains("1 recipe"), "batch items are known \(report(neo).converted)")
expect(report(neo).notes.isEmpty, "its dependency is in the batch \(report(neo).notes)")

let mods = content.items(.mod)
expect(Set(mods.compactMap { $0.manifest?.id }) == ["lamps", "ruby_gems"], "installed \(mods.map(\.name))")
expect(mods.allSatisfy(\.enabled), "and on \(mods.map(\.enabled))")
for item in mods { try horizonRules(item.url, item.name) }
expect(content.items(.resourcePack).map(\.enabled) == [true], "resource pack on")
expect(content.items(.dataPack, world: "Home").map { $0.url.lastPathComponent } == ["tweaks-jar.zip"], "data pack in the world")
expect(content.items(.dataPack, world: "Home").first?.warning == nil, "made for this version")
let lamps = try JarArchive(content.folder(.mod).appendingPathComponent("lamps.hmod"))
expect(lamps.text("horizon-mod.toml")?.contains("ruby_gems = { version = \"*\", optional = true }") == true, "load order")
expect(mods.first { $0.manifest?.id == "lamps" }?.manifest?.requires == [], "not required")

// What goes to Classic Java with a jar: itself, Fabric API and what it needs.
let classic = report(gems).classicJars(in: batch.reports, for: .amethyst).map(\.lastPathComponent)
expect(classic == [gems.lastPathComponent, api.lastPathComponent], "classic jars \(classic)")
expect(report(gems).loader(for: .amethyst) == .fabric && report(neo).loader(for: .amethyst) == .neoforge, "Classic Java loader")
expect(report(neo).loader(for: .geode) == .neoforge && report(gems).loader(for: .geode) == .fabric, "Geode loader")
expect(report(gems).needsFabricAPI, "needs Fabric API")

// Converting again replaces, and keeps one copy.
_ = JarImport.run([gems], content: content, world: nil, vanillaItems: vanilla,
                  work: root.appendingPathComponent("again")) { _, _ in }
expect(content.items(.mod).count == 2, "no second copy")

// MARK: - Small rules

expect(JarConverter.version("v1.02") == "1.2.0" && JarConverter.version("mc1.20-2") == "1.0.0", "versions")
expect(JarConverter.modID("My-Mod") == "my_mod" && JarConverter.modID("minecraft") == "mod_minecraft", "mod ids")
expect(JarInspector.minecraftVersion(["[1.20.1,1.21)"], fileName: "x") == "1.20.1", "forge range")
expect(JarInspector.minecraftVersion([">=1.21"], fileName: "x-1.5.0") == "1.21", "a mod version isn't a game version")
expect(JarInspector.minecraftVersion(["*"], fileName: "x") == nil, "any")

print("\(checks - failures) of \(checks) checks passed")
if failures > 0 { exit(1) }
