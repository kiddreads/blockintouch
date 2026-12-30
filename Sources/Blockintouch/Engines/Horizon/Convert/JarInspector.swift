// What a Java mod .jar holds, read from its zip index and its loader's metadata. Nothing in it runs.

import Foundation
import ZIPFoundation

enum JarLoader: String, Sendable, CaseIterable {
    case fabric, quilt, neoforge, forge
    var title: String {
        switch self {
        case .fabric: "Fabric"
        case .quilt: "Quilt"
        case .neoforge: "NeoForge"
        case .forge: "Forge"
        }
    }
}

struct JarMetadata: Sendable {
    var id = ""
    var name = ""
    var version = ""
    var description = ""
    var authors: [String] = []
    /// Every loader the jar has metadata for, best first.
    var loaders: [JarLoader] = []
    /// The newest-enough Minecraft version it names, such as "1.21.1"; nil when it names none.
    var minecraft: String?
    /// Mods it needs (not the loader, Java or Minecraft).
    var depends: [String] = []

    /// Made before 26.1, when data and worldgen formats changed.
    var isOld: Bool {
        guard let minecraft else { return true }
        return (Int(minecraft.split(separator: ".").first ?? "") ?? 0) < 26
    }
}

/// An opened jar: its safe paths, and one file at a time.
struct JarArchive {
    let url: URL
    private let archive: Archive
    let entries: [String: Entry]
    /// Sorted, so everything made from a jar is the same every time.
    let paths: [String]

    static let maxFile: UInt64 = 16 << 20

    init(_ url: URL) throws {
        self.url = url
        archive = try Zip.open(url)
        var found: [String: Entry] = [:]
        for member in Zip.files(archive) { found[member.path] = member.entry }
        entries = found
        paths = found.keys.sorted()
    }

    func has(_ path: String) -> Bool { entries[path] != nil }

    /// Nil when missing, unreadable or over the size a mod file may have.
    func data(_ path: String) -> Data? {
        guard let entry = entries[path], entry.uncompressedSize <= Self.maxFile else { return nil }
        var data = Data()
        data.reserveCapacity(Int(entry.uncompressedSize))
        do {
            _ = try archive.extract(entry) { data.append($0) }
        } catch { return nil }
        return data
    }

    func text(_ path: String) -> String? { data(path).flatMap { String(data: $0, encoding: .utf8) } }

    /// Mod JSON as the game reads it: comments and trailing commas are let through.
    func json(_ path: String) -> Any? { data(path).flatMap(JarJSON.parse) }
    func object(_ path: String) -> [String: Any]? { json(path) as? [String: Any] }
}

enum JarJSON {
    static func parse(_ data: Data) -> Any? {
        (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
            ?? (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed, .json5Allowed]))
    }

    static func write(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes,
                                                                       .fragmentsAllowed])) ?? Data("{}".utf8)
    }
}

struct JarInspection: Sendable {
    var metadata: JarMetadata
    var classes = 0
    /// Parts that only work as Java code: "mixins", "machines", "entities", "screens".
    var codeFeatures: [String] = []
    var bundled = 0

    var hasCode: Bool { classes > 0 || !codeFeatures.isEmpty }
}

enum JarInspector {
    /// Libraries other mods are built on: all code, nothing to convert.
    private static let libraries: Set<String> = [
        "fabric", "fabric-api", "fabricloader", "quilted_fabric_api", "qsl", "quilt_loader", "quilt_base",
        "forge", "neoforge", "minecraft", "java", "fabric-language-kotlin", "kotlinforforge", "quilt_kotlin_libraries",
        "cloth-config", "cloth-config2", "cloth_config", "architectury", "architectury-api", "geckolib", "geckolib3",
        "playeranimator", "player-animator", "owo", "owo-lib", "curios", "trinkets", "cardinal-components",
        "cardinal-components-api", "balm", "puzzleslib", "forgeconfigapiport", "forgeconfigscreens",
        "yet_another_config_lib_v3", "yacl", "midnightlib", "resourcefullib", "resourcefulconfig", "libipn",
        "mixinextras", "modmenu", "bookshelf", "citadel", "moonlight",
    ]

    static func isLibrary(_ id: String) -> Bool {
        libraries.contains(id) || id.hasPrefix("fabric-") && id.hasSuffix("-v1") || id.hasPrefix("fabric_api")
    }

    /// Ids that name the game or its loader, not a mod to install.
    private static let platform: Set<String> = [
        "minecraft", "java", "fabricloader", "fabric-loader", "quilt_loader", "forge", "neoforge", "fml",
    ]

    static func inspect(_ jar: JarArchive) -> JarInspection {
        var result = JarInspection(metadata: metadata(jar))
        var mixins = false, blockEntities = false, screens = false, entities = false
        for path in jar.paths {
            if path.hasSuffix(".class") {
                result.classes += 1
                let name = path.split(separator: "/").last ?? ""
                if path.contains("/mixin/") || path.contains("/mixins/") { mixins = true }
                else if name.contains("BlockEntity") || name.contains("TileEntity") { blockEntities = true }
                else if name.hasSuffix("Screen.class") || name.hasSuffix("Menu.class") || name.hasSuffix("ContainerMenu.class") { screens = true }
                else if name.hasSuffix("Entity.class") || name.hasSuffix("Renderer.class") && path.contains("entity") { entities = true }
            } else if path.hasSuffix(".mixins.json") || path.hasSuffix("mixins.json") && !path.contains("/") {
                mixins = true
            } else if path.hasPrefix("assets/") {
                if path.contains("/textures/entity/") { entities = true }
                if path.contains("/textures/gui/") { screens = true }
            } else if path.hasPrefix("META-INF/jars/") || path.hasPrefix("META-INF/jarjar/"), path.hasSuffix(".jar") {
                result.bundled += 1
            }
        }
        for (found, name) in [(blockEntities, "machines"), (entities, "entities"), (screens, "screens"), (mixins, "mixins")] where found {
            result.codeFeatures.append(name)
        }
        return result
    }

    // MARK: - Metadata

    static func metadata(_ jar: JarArchive) -> JarMetadata {
        var meta = JarMetadata()
        var ranges: [String] = []
        // Read in order of preference; a jar for several loaders keeps the first one's details.
        func take(_ id: String, _ name: String, _ version: String, _ description: String, _ authors: [String],
                  _ loader: JarLoader, _ minecraft: [String], _ depends: [String]) {
            meta.loaders.append(loader)
            if !minecraft.isEmpty && ranges.isEmpty { ranges = minecraft }
            guard meta.id.isEmpty else { return }
            (meta.id, meta.name, meta.version, meta.description, meta.authors) = (id, name, version, description, authors)
            meta.depends = depends.filter { !platform.contains($0) }.sorted()
        }

        if let json = jar.object("fabric.mod.json") {
            let depends = json["depends"] as? [String: Any] ?? [:]
            take(json["id"] as? String ?? "", json["name"] as? String ?? "", json["version"] as? String ?? "",
                 json["description"] as? String ?? "", names(json["authors"]), .fabric,
                 strings(depends["minecraft"]), Array(depends.keys))
        }
        if let loader = jar.object("quilt.mod.json")?["quilt_loader"] as? [String: Any] {
            let info = loader["metadata"] as? [String: Any] ?? [:]
            var needs: [String] = []
            var minecraft: [String] = []
            for item in loader["depends"] as? [Any] ?? [] {
                if let id = item as? String { needs.append(id) }
                guard let object = item as? [String: Any], let id = object["id"] as? String else { continue }
                if id == "minecraft" { minecraft = strings(object["versions"] ?? object["version"]) }
                if object["optional"] as? Bool != true { needs.append(id) }
            }
            take(loader["id"] as? String ?? "", info["name"] as? String ?? "", loader["version"] as? String ?? "",
                 info["description"] as? String ?? "", Array((info["contributors"] as? [String: Any] ?? [:]).keys).sorted(),
                 .quilt, minecraft, needs)
        }
        for (path, loader) in [("META-INF/neoforge.mods.toml", JarLoader.neoforge), ("META-INF/mods.toml", .forge)] {
            guard let text = jar.text(path) else { continue }
            let blocks = tomlBlocks(text)
            guard let mod = blocks.first(where: { $0.header == "mods" })?.toml, let id = mod.string("", "modId") else { continue }
            var needs: [String] = []
            var minecraft: [String] = []
            for block in blocks where block.header == "dependencies." + id {
                guard let other = block.toml.string("", "modId") else { continue }
                if other == "minecraft", let range = block.toml.string("", "versionRange") { minecraft = [range] }
                let type = block.toml.string("", "type")?.lowercased()
                if block.toml.value("", "mandatory") == "true" || type == "required" { needs.append(other) }
            }
            var version = mod.string("", "version") ?? ""
            if version.contains("${") { version = manifestVersion(jar) ?? "" }
            take(id, mod.string("", "displayName") ?? "", version,
                 (mod.string("", "description") ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"' \n\r\t")),
                 [mod.string("", "authors")].compactMap { $0 }, loader, minecraft, needs)
        }
        let stem = jar.url.deletingPathExtension().lastPathComponent
        if meta.id.isEmpty { meta.id = stem }
        if meta.name.isEmpty { meta.name = meta.loaders.isEmpty ? stem : meta.id }
        if meta.version.contains("${") { meta.version = manifestVersion(jar) ?? "" }
        meta.minecraft = minecraftVersion(ranges, fileName: stem)
        return meta
    }

    private static func strings(_ value: Any?) -> [String] {
        if let one = value as? String { return [one] }
        if let many = value as? [Any] { return many.flatMap(strings) }
        if let object = value as? [String: Any] { return object.values.flatMap(strings) }
        return []
    }

    private static func names(_ value: Any?) -> [String] {
        (value as? [Any] ?? []).compactMap { $0 as? String ?? ($0 as? [String: Any])?["name"] as? String }
    }

    private static func manifestVersion(_ jar: JarArchive) -> String? {
        jar.text("META-INF/MANIFEST.MF")?.components(separatedBy: .newlines)
            .first { $0.hasPrefix("Implementation-Version:") }?
            .dropFirst("Implementation-Version:".count).trimmingCharacters(in: .whitespaces)
    }

    /// `[[mods]]`-style arrays of tables, each block parsed on its own.
    private static func tomlBlocks(_ text: String) -> [(header: String, toml: MiniTOML)] {
        var blocks: [(String, [String])] = [("", [])]
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[["), let end = trimmed.range(of: "]]") {
                let header = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<end.lowerBound]
                    .replacingOccurrences(of: "\"", with: "").trimmingCharacters(in: .whitespaces)
                blocks.append((header, []))
            } else {
                blocks[blocks.count - 1].1.append(line)
            }
        }
        return blocks.map { ($0.0, MiniTOML($0.1.joined(separator: "\n"))) }
    }

    // MARK: - Minecraft version

    /// A concrete version from a loader's range: the lowest it names, or the file name's when that is
    /// a later patch of the same release (`mod-1.0+mc1.21.1.jar`).
    static func minecraftVersion(_ ranges: [String], fileName: String) -> String? {
        let named = ranges.flatMap(versions)
        let lowest = named.min { order($0, $1) }
        let hint = versions(fileName).last { isGameVersion($0) }
        guard let lowest, isGameVersion(lowest) else { return nil }
        if let hint, release(hint) == release(lowest), !order(hint, lowest) { return hint }
        return lowest
    }

    private static func versions(_ text: String) -> [String] {
        var found: [String] = []
        var current = ""
        for character in text + " " {
            if character.isASCII && character.isNumber || character == "." && !current.isEmpty {
                current.append(character)
                continue
            }
            while current.hasSuffix(".") { current.removeLast() }
            if current.contains(".") {
                var parts = current.split(separator: ".").map(String.init)
                if parts.count == 3 && parts[2] == "0" { parts.removeLast() }
                found.append(parts.prefix(3).joined(separator: "."))
            }
            current = ""
        }
        return found
    }

    /// 1.14 to 1.21.x, or the year-numbered 26.x and later.
    private static func isGameVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return false }
        return parts[0] == 1 && (7...21).contains(parts[1]) || (26...40).contains(parts[0])
    }

    private static func release(_ version: String) -> String { version.split(separator: ".").prefix(2).joined(separator: ".") }

    private static func order(_ a: String, _ b: String) -> Bool { a.compare(b, options: .numeric) == .orderedAscending }
}
