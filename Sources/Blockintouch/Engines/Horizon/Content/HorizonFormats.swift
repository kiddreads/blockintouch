// The files Horizon reads from a game folder, as far as Blockintouch needs them: mod and shader
// manifests (TOML), pack.mcmeta, and the option files that say what is turned on.
// Formats from horizon-rust/horizon: horizon-mod-package, horizon-client-render (packs, graphics).

import Foundation
import ZIPFoundation

enum HorizonFormats {
    /// Minecraft 26.4.1's pack formats (horizon-core/src/version.rs).
    static let resourcePackFormat = 104
    static let dataPackFormat = 129
    /// The content mod API Horizon loads.
    static let modAPI = "0.2"

    // MARK: - Reading one file of a pack, folder or zip

    /// `name` at the top of a folder or zip; nil when it isn't there.
    static func file(_ name: String, in pack: URL, limit: Int = 1 << 20) -> Data? {
        if Files.isDirectory(pack) {
            let url = pack.appendingPathComponent(name)
            guard Files.size(url) <= Int64(limit) else { return nil }
            return try? Data(contentsOf: url)
        }
        guard let archive = try? Zip.open(pack), let entry = archive[name],
              entry.uncompressedSize <= UInt64(limit) else { return nil }
        var data = Data()
        do {
            _ = try archive.extract(entry) { data.append($0) }
        } catch { return nil }
        return data
    }

    /// Every file path in a folder or zip, relative and "/"-separated.
    static func paths(in pack: URL) -> [String] {
        if Files.isDirectory(pack) {
            var found: [String] = []
            if let walker = FileManager.default.enumerator(atPath: pack.path) {
                while let path = walker.nextObject() as? String, found.count < 100_000 { found.append(path) }
            }
            return found
        }
        guard let archive = try? Zip.open(pack) else { return [] }
        return Zip.files(archive).map(\.path)
    }

    // MARK: - pack.mcmeta

    /// Whether the pack says it is made for `format`; nil when pack.mcmeta can't be read.
    static func supports(_ pack: URL, format: Int) -> Bool? {
        guard let data = file("pack.mcmeta", in: pack),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let meta = json["pack"] as? [String: Any] else { return nil }
        // 26.x: min_format and max_format, each a number or [major, minor].
        func major(_ value: Any?) -> Int? { (value as? Int) ?? (value as? [Int])?.first }
        if let low = major(meta["min_format"]), let high = major(meta["max_format"]) {
            return low <= format && format <= high
        }
        if let range = meta["supported_formats"] as? [Int], range.count == 2 { return range[0] <= format && format <= range[1] }
        if let range = meta["supported_formats"] as? [String: Int], let low = range["min_inclusive"], let high = range["max_inclusive"] {
            return low <= format && format <= high
        }
        return (meta["pack_format"] as? Int) == format
    }

    // MARK: - horizon-mod.toml

    struct ModManifest: Sendable {
        var id: String
        var name: String
        var version: String
        var api: String
        var namespaces: [String]
        /// Mods the game refuses to start without.
        var requires: [String]
        var hasNativeCode: Bool
        var hasWasmCode: Bool
        var needsJavaJar: Bool

        /// Why Horizon on iPad can't load it, or nil.
        var blocked: String? {
            if hasNativeCode { return "Native mods are Rust code built on a computer. iPad can’t load them." }
            if hasWasmCode { return "WebAssembly mods need compiling on the device, which iOS doesn’t allow here." }
            if needsJavaJar { return "This mod reads files from a Java mod jar, which isn’t supported here." }
            if api != HorizonFormats.modAPI { return "Made for mod API \(api); this Horizon reads \(HorizonFormats.modAPI)." }
            return nil
        }
    }

    static func manifest(of mod: URL) -> ModManifest? {
        guard let data = file("horizon-mod.toml", in: mod), let text = String(data: data, encoding: .utf8) else { return nil }
        return manifest(text)
    }

    static func manifest(_ text: String) -> ModManifest? {
        let toml = MiniTOML(text)
        guard let id = toml.string("", "id"), isModID(id) else { return nil }
        var requires: [String] = []
        for (table, key, value) in toml.entries where table == "dependencies" {
            if !value.replacingOccurrences(of: " ", with: "").contains("optional=true") { requires.append(key) }
        }
        for table in toml.tables where table.hasPrefix("dependencies.") {
            if toml.value(table, "optional") != "true" { requires.append(String(table.dropFirst("dependencies.".count))) }
        }
        func has(_ name: String) -> Bool {
            toml.tables.contains { $0 == name || $0.hasPrefix(name + ".") } || toml.value("", name) != nil
        }
        return ModManifest(id: id, name: toml.string("", "name") ?? id, version: toml.string("", "version") ?? "",
                           api: toml.string("", "api") ?? "", namespaces: [id] + toml.strings("", "namespaces"),
                           requires: requires.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) },
                           hasNativeCode: has("native"), hasWasmCode: has("wasm"), needsJavaJar: has("jar"))
    }

    static func isModID(_ id: String) -> Bool {
        (1...64).contains(id.count) && id.allSatisfy { "abcdefghijklmnopqrstuvwxyz0123456789_".contains($0) }
    }

    // MARK: - Shader packs

    /// What Horizon calls a shader pack in its settings: "horizon:<id>" for its own packs
    /// (a folder or .hshader with horizon-shaders.toml), else the file name.
    static func shaderKey(_ pack: URL) -> String {
        let isFolder = Files.isDirectory(pack)
        if isFolder || pack.pathExtension == "hshader",
           let data = file("horizon-shaders.toml", in: pack), let text = String(data: data, encoding: .utf8),
           let id = MiniTOML(text).string("", "id") {
            return "horizon:" + id
        }
        return pack.lastPathComponent
    }
}

/// Just enough TOML for manifests: tables, `key = value` lines, multi-line arrays and strings.
struct MiniTOML {
    private(set) var entries: [(table: String, key: String, value: String)] = []
    private(set) var tables: Set<String> = []

    init(_ text: String) {
        var table = ""
        var key: String?
        var value = ""
        var depth = 0
        var quote: String? // an open """ or '''
        for line in text.components(separatedBy: "\n") {
            if let open = quote {
                value += "\n" + line
                if line.contains(open) {
                    quote = nil
                    if let key { entries.append((table, key, value)) }
                    key = nil
                }
                continue
            }
            let code = Self.withoutComment(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if code.isEmpty { continue }
            if key == nil {
                if code.hasPrefix("[") {
                    table = code.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                    tables.insert(table)
                    continue
                }
                guard let equals = code.firstIndex(of: "=") else { continue }
                key = code[..<equals].trimmingCharacters(in: .whitespaces)
                value = code[code.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                for marker in ["\"\"\"", "'''"] where value.hasPrefix(marker) && !value.dropFirst(3).contains(marker) {
                    quote = marker
                }
                if quote != nil { continue }
            } else {
                value += " " + code
            }
            depth = Self.depth(value)
            if depth <= 0, let done = key {
                entries.append((table, done, value))
                key = nil
            }
        }
    }

    func value(_ table: String, _ key: String) -> String? {
        entries.first { $0.table == table && $0.key == key }?.value
    }

    func string(_ table: String, _ key: String) -> String? {
        value(table, key).map(Self.unquote)
    }

    func strings(_ table: String, _ key: String) -> [String] {
        guard let value = value(table, key), value.hasPrefix("["), value.hasSuffix("]") else { return [] }
        return value.dropFirst().dropLast().split(separator: ",")
            .map { Self.unquote($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first else { return value }
        return String(value.dropFirst().dropLast())
    }

    private static func withoutComment(_ line: String) -> String {
        var quote: Character?
        var escaped = false
        for index in line.indices {
            let character = line[index]
            if escaped { escaped = false; continue }
            if let open = quote {
                if character == "\\" && open == "\"" { escaped = true }
                else if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "#" {
                return String(line[..<index])
            }
        }
        return line
    }

    /// Brackets and braces still open.
    private static func depth(_ value: String) -> Int {
        var quote: Character?
        var depth = 0
        for character in value {
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "[" || character == "{" {
                depth += 1
            } else if character == "]" || character == "}" {
                depth -= 1
            }
        }
        return depth
    }
}

/// A `key:value` file (options.txt, horizon-mods.txt, horizon-graphics.txt): every other line stays.
struct KeyValueFile {
    let url: URL
    private var lines: [String] = []
    private(set) var isNew = true

    /// Throws when the file is there but can't be read, so it is never replaced by a blank one.
    init(_ url: URL) throws {
        self.url = url
        guard Files.exists(url) else { return }
        lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
        while lines.last?.isEmpty == true { lines.removeLast() }
        isNew = false
    }

    subscript(key: String) -> String? {
        get {
            lines.last { $0.hasPrefix(key + ":") }.map {
                String($0.dropFirst(key.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            }
        }
        set {
            let index = lines.firstIndex { $0.hasPrefix(key + ":") }
            lines.removeAll { $0.hasPrefix(key + ":") }
            guard let newValue else { return }
            lines.insert(key + ":" + newValue, at: min(index ?? lines.count, lines.count))
        }
    }

    /// A JSON string list such as options.txt's `resourcePacks`.
    func list(_ key: String) -> [String]? {
        self[key].flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) }
    }

    mutating func setList(_ key: String, _ items: [String]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(items) else { return }
        self[key] = String(decoding: data, as: UTF8.self)
    }

    func write() throws {
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
