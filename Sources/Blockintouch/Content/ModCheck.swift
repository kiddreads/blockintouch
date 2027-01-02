// Which jars in mods/ clearly need another Minecraft version or loader: from what they and the jars
// inside them say, and from what Modrinth lists them for.

import CryptoKit
import Foundation
import ZIPFoundation

/// One of a mod's requirements on Minecraft.
indirect enum ModRequirement: Sendable, Equatable {
    case any
    /// Fabric predicates, one of which must hold.
    case fabric([String])
    case maven(String)
    case all([ModRequirement])
    case oneOf([ModRequirement])

    /// Nil when it can't be told.
    func allows(_ version: MinecraftVersion) -> Bool? {
        switch self {
        case .any: return true
        case .fabric(let predicates): return VersionRange.fabric(predicates, contains: version)
        case .maven(let range): return VersionRange.maven(range, contains: version)
        case .all(let parts):
            let answers = parts.map { $0.allows(version) }
            if answers.contains(false) { return false }
            return answers.contains(nil) ? nil : true
        case .oneOf(let parts):
            let answers = parts.map { $0.allows(version) }
            if answers.isEmpty || answers.contains(true) { return true }
            return answers.contains(nil) ? nil : false
        }
    }

    /// For the player: "26.4", "1.20.1 or newer".
    var text: String {
        switch self {
        case .any: return "any version"
        case .fabric(let predicates): return predicates.map(Self.plain).joined(separator: " or ")
        case .maven(let range): return Self.plainMaven(range)
        case .all(let parts): return parts.map(\.text).joined(separator: " and ")
        case .oneOf(let parts): return parts.map(\.text).joined(separator: " or ")
        }
    }

    private static func plain(_ predicate: String) -> String {
        let terms = predicate.split(separator: " ").map(String.init)
        func bare(_ term: String) -> String {
            var text = String(term.drop { "<>=~^".contains($0) })
            while text.hasSuffix("-") { text.removeLast() }
            return text
        }
        if terms.count == 2, terms[0].hasPrefix(">="), terms[1].hasPrefix("<=") { return bare(terms[0]) + " to " + bare(terms[1]) }
        return terms.map { term in
            if term.hasPrefix(">=") { return bare(term) + " or newer" }
            if term.hasPrefix("<=") { return bare(term) + " or older" }
            if term.hasPrefix(">") { return "after " + bare(term) }
            if term.hasPrefix("<") { return "before " + bare(term) }
            return bare(term)
        }.joined(separator: ", ")
    }

    private static func plainMaven(_ range: String) -> String {
        let clean = range.filter { !$0.isWhitespace }
        let inside = clean.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false)
        guard clean.first == "[" || clean.first == "(", !clean.dropFirst().contains(where: { $0 == "[" || $0 == "(" }) else { return clean }
        if inside.count == 1 { return String(inside[0]) }
        guard inside.count == 2 else { return clean }
        let (low, high) = (String(inside[0]), String(inside[1]))
        if high.isEmpty { return low + " or newer" }
        if low.isEmpty { return clean.hasSuffix("]") ? high + " or older" : "before " + high }
        return clean.hasSuffix("]") ? low + " to " + high : low + " up to, not including, " + high
    }
}

struct ModDescriptor: Sendable {
    enum Family: String, Sendable {
        case fabric, quilt, forge, neoforge
        var title: String { self == .neoforge ? "NeoForge" : rawValue.capitalized }
    }
    var family: Family
    var ids: [String]
    var name: String
    var version: String
    var minecraft: ModRequirement = .any
}

struct ModJar: Sendable {
    var fileName: String
    var descriptors: [ModDescriptor]
    /// Of the whole file; only when read deeply.
    var sha1 = ""
    /// The jars inside, read only when deep.
    var nested: [ModJar] = []

    var ids: [String] { Array(Set(descriptors.flatMap(\.ids))) }
    var name: String? { descriptors.first { !$0.name.isEmpty }?.name }
    var version: String? { descriptors.first { !$0.version.isEmpty }?.version }
    /// This jar and every jar inside it.
    var all: [ModJar] { [self] + nested.flatMap(\.all) }

    /// Nothing readable is a jar we know nothing about, not an error.
    static func read(_ url: URL, deep: Bool = false) -> ModJar {
        var jar = ModJar(fileName: url.lastPathComponent, descriptors: [])
        guard let archive = try? Zip.open(url) else { return jar }
        var budget = 400
        jar.fill(from: archive, depth: deep ? 4 : 0, budget: &budget)
        if deep { jar.sha1 = (try? ContentWeb.checksum(url, .sha1)) ?? "" }
        return jar
    }

    /// `budget` bounds the jars opened, whatever a file claims to hold.
    private mutating func fill(from archive: Archive, depth: Int, budget: inout Int) {
        func data(_ name: String, limit: Int = 1 << 20) -> Data? {
            guard let entry = archive[name], entry.type == .file, entry.uncompressedSize <= limit else { return nil }
            var data = Data()
            do { _ = try archive.extract(entry) { data.append($0) } } catch { return nil }
            return data
        }
        descriptors = [
            data("fabric.mod.json").flatMap(ModDescriptor.fabric),
            data("quilt.mod.json").flatMap(ModDescriptor.quilt),
            data("META-INF/mods.toml").flatMap { ModDescriptor.toml(String(decoding: $0, as: UTF8.self), family: .forge) },
            data("META-INF/neoforge.mods.toml").flatMap { ModDescriptor.toml(String(decoding: $0, as: UTF8.self), family: .neoforge) },
        ].compactMap { $0 }
        guard depth > 0 else { return }
        // Fabric and Quilt keep them in META-INF/jars, Forge and NeoForge in META-INF/jarjar
        let inside = archive.map(\.path).filter {
            ($0.hasPrefix("META-INF/jars/") || $0.hasPrefix("META-INF/jarjar/")) && $0.lowercased().hasSuffix(".jar")
        }
        for path in inside {
            guard budget > 0, let bytes = data(path, limit: 64 << 20),
                  let child = try? Archive(data: bytes, accessMode: .read) else { continue }
            budget -= 1
            var jar = ModJar(fileName: (path as NSString).lastPathComponent, descriptors: [])
            jar.sha1 = Insecure.SHA1.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            jar.fill(from: child, depth: depth - 1, budget: &budget)
            nested.append(jar)
        }
    }
}

extension ModDescriptor {
    private static func object(_ data: Data) -> [String: Any]? {
        // Fabric reads leniently: comments and raw line breaks are common
        (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])) as? [String: Any]
    }

    static func fabric(_ data: Data) -> ModDescriptor? {
        guard let json = object(data), let id = json["id"] as? String else { return nil }
        var mod = ModDescriptor(family: .fabric, ids: [id] + (json["provides"] as? [String] ?? []),
                                name: json["name"] as? String ?? id, version: json["version"] as? String ?? "")
        if let wanted = (json["depends"] as? [String: Any])?["minecraft"] {
            if let one = wanted as? String { mod.minecraft = .fabric([one]) }
            else if let several = wanted as? [String] { mod.minecraft = .fabric(several) }
        }
        return mod
    }

    static func quilt(_ data: Data) -> ModDescriptor? {
        guard let loader = object(data)?["quilt_loader"] as? [String: Any], let id = loader["id"] as? String else { return nil }
        var mod = ModDescriptor(family: .quilt, ids: [id],
                                name: (loader["metadata"] as? [String: Any])?["name"] as? String ?? id,
                                version: loader["version"] as? String ?? "")
        let wanted = (loader["depends"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.filter {
            $0["id"] as? String == "minecraft" && $0["optional"] as? Bool != true
        }
        let parts = wanted.map { quiltRange($0["versions"]) }
        if !parts.isEmpty { mod.minecraft = .all(parts) }
        return mod
    }

    private static func quiltRange(_ value: Any?) -> ModRequirement {
        if let one = value as? String { return .fabric([one]) }
        if let several = value as? [Any] { return .oneOf(several.map(quiltRange)) }
        if let object = value as? [String: Any] {
            if let any = object["any"] as? [Any] { return .oneOf(any.map(quiltRange)) }
            if let all = object["all"] as? [Any] { return .all(all.map(quiltRange)) }
        }
        return .any
    }

    /// The tables of a mods.toml, as far as it needs reading.
    static func tables(_ text: String) -> [(name: String, values: [String: String])] {
        var tables: [(name: String, values: [String: String])] = [("", [:])]
        var closing: String?
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if let end = closing {
                if line.contains(end) { closing = nil }
                continue
            }
            if line.hasPrefix("[") {
                let name = line.drop { $0 == "[" }.prefix { $0 != "]" }
                tables.append((name.filter { $0 != "\"" && $0 != "'" && !$0.isWhitespace }, [:]))
                continue
            }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            line = String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
            var value = line
            if let end = ["\"\"\"", "'''"].first(where: { line.hasPrefix($0) }) {
                if !line.dropFirst(3).contains(end) { closing = end }
                continue
            } else if let quote = line.first, quote == "\"" || quote == "'" {
                value = String(line.dropFirst().prefix { $0 != quote })
            } else if let hash = line.firstIndex(of: "#") {
                value = line[..<hash].trimmingCharacters(in: .whitespaces)
            }
            tables[tables.count - 1].values[key] = value
        }
        return tables
    }

    static func toml(_ text: String, family: Family) -> ModDescriptor? {
        let tables = tables(text)
        let mods = tables.filter { $0.name == "mods" }
        guard let first = mods.first, let id = first.values["modId"] else { return nil }
        let ids = mods.compactMap { $0.values["modId"] }
        let version = first.values["version"] ?? ""
        var mod = ModDescriptor(family: family, ids: ids, name: first.values["displayName"] ?? id,
                                version: version.contains("${") ? "" : version)
        let wanted = tables.filter { table in
            guard table.name.hasPrefix("dependencies."), ids.contains(String(table.name.dropFirst("dependencies.".count))),
                  table.values["modId"] == "minecraft", table.values["side"]?.uppercased() != "SERVER" else { return false }
            // Forge says mandatory=true; NeoForge type="required", which is also what saying nothing means
            if let mandatory = table.values["mandatory"] { return mandatory == "true" }
            return (table.values["type"] ?? "required").lowercased() == "required"
        }
        let parts = wanted.compactMap { $0.values["versionRange"].map { ModRequirement.maven($0) } }
        if !parts.isEmpty { mod.minecraft = .all(parts) }
        return mod
    }
}

struct ModProblem: Identifiable, Sendable {
    var id: String { fileName }
    var fileName: String
    var name: String
    /// Nil when the trouble is the loader.
    var needsMinecraft: ModRequirement?
    var reason: String
}

struct ModReport: Sendable {
    var problems: [ModProblem] = []
    /// A Minecraft version most of the wrong-version mods agree on.
    var suggestion: String?
}

enum ModCheck {
    private struct Installation {
        var minecraft: String
        var game: MinecraftVersion?
        var loader: String
        /// The descriptors this loader reads, its own first.
        var families: [ModDescriptor.Family]
        /// The loader names a Modrinth file may be listed under.
        var listed: Set<String>

        init(minecraft: String, loader: String, connector: Bool) {
            self.minecraft = minecraft
            self.loader = loader
            game = MinecraftVersion(MinecraftVersion.normalized(minecraft))
            listed = Set(ContentRules.modLoaders(loader))
            switch loader {
            case "fabric": families = [.fabric]
            case "quilt": families = [.quilt, .fabric]
            case "forge": families = [.forge]
            default:
                // before 20.5, NeoForge read Forge's file
                let old = game.map { $0 < MinecraftVersion("1.20.5")! } ?? true
                families = old ? [.neoforge, .forge] : [.neoforge]
                if old { listed.insert("forge") }
            }
            // Sinytra Connector loads Fabric mods on Forge and NeoForge
            if connector && (loader == "forge" || loader == "neoforge") {
                families.append(.fabric)
                listed.insert("fabric")
            }
        }

        /// What the loader would read in `jar`.
        func descriptor(_ jar: ModJar) -> ModDescriptor? {
            families.lazy.compactMap { family in jar.descriptors.first { $0.family == family } }.first
        }

        func fits(_ descriptor: ModDescriptor) -> Bool {
            game.map { descriptor.minecraft.allows($0) != false } ?? true
        }
    }

    /// Only words a warning: a Minecraft version named like "+mc26.4.1" or "mc26.4-".
    static func nameHint(_ text: String) -> String? {
        guard let found = text.range(of: #"(?i)(?<![a-z])mc[-_ ]?\d+(\.\d+)+"#, options: .regularExpression),
              let digit = text[found].firstIndex(where: \.isNumber) else { return nil }
        return String(text[found][digit...])
    }

    /// Why Modrinth's listing says this file is for something else; nil when it fits.
    private static func listingTrouble(_ listing: ModListing, _ at: Installation) -> (reason: String, needs: ModRequirement?)? {
        if !listing.gameVersions.isEmpty && !listing.gameVersions.contains(at.minecraft) {
            let all = listing.gameVersions
            let named = all.count > 3 ? "\(all[0]) to \(all[all.count - 1])" : all.joined(separator: " and ")
            return ("Modrinth lists it for Minecraft \(named), not \(at.minecraft)", .fabric(listing.gameVersions))
        }
        let loaders = Set(listing.loaders).intersection(["fabric", "quilt", "forge", "neoforge"])
        if !loaders.isEmpty && loaders.isDisjoint(with: at.listed) {
            return ("Modrinth lists it for " + loaders.sorted().map { $0 == "neoforge" ? "NeoForge" : $0.capitalized }
                .joined(separator: " or "), nil)
        }
        return nil
    }

    /// `fitting` holds the mod ids some jar in the folder provides in a version that fits: a loader
    /// picks that copy, so another copy of it for another Minecraft does no harm.
    private static func problem(_ jar: ModJar, _ at: Installation, fitting: Set<String>,
                                listings: [String: ModListing]) -> ModProblem? {
        // Geode's own mods: it manages them
        guard !jar.fileName.lowercased().hasPrefix("crystall-") else { return nil }
        let name = jar.name ?? jar.fileName
        var trouble: (reason: String, needs: ModRequirement?)?

        if !jar.descriptors.isEmpty {
            if let mine = at.descriptor(jar) {
                if !at.fits(mine) { trouble = ("needs Minecraft " + mine.minecraft.text, mine.minecraft) }
            } else {
                trouble = ("made for " + jar.descriptors.map(\.family.title).joined(separator: " or "), nil)
            }
        }
        // the jars inside, for the loader in use only: universal jars carry others
        if trouble == nil {
            for inner in jar.nested.flatMap(\.all) {
                guard let mine = at.descriptor(inner), !at.fits(mine), fitting.isDisjoint(with: mine.ids) else { continue }
                trouble = ("includes \(mine.ids.first ?? inner.fileName), which needs Minecraft \(mine.minecraft.text)",
                           mine.minecraft)
                break
            }
        }
        let listing = listings[jar.sha1]
        if trouble == nil, let listing { trouble = listingTrouble(listing, at) }
        // a file its author lists for this version vouches for what it carries
        if trouble == nil && listing == nil {
            for inner in jar.nested.flatMap(\.all) {
                guard let listed = listings[inner.sha1], fitting.isDisjoint(with: inner.ids),
                      let found = listingTrouble(listed, at) else { continue }
                trouble = ("includes \(inner.name ?? inner.fileName): " + found.reason, found.needs)
                break
            }
        }
        guard var trouble else { return nil }
        if let hint = nameHint(jar.fileName) ?? jar.version.flatMap(nameHint),
           hint != at.minecraft, !trouble.reason.contains(hint) {
            trouble.reason += " (its name says Minecraft \(hint))"
        }
        return ModProblem(fileName: jar.fileName, name: name, needsMinecraft: trouble.needs, reason: trouble.reason)
    }

    static func hasConnector(_ jars: [ModJar]) -> Bool {
        jars.contains { jar in
            jar.ids.contains("connector") || jar.ids.contains("connectormod") || jar.fileName.lowercased().hasPrefix("connector-")
        }
    }

    /// `listings` is what Modrinth says, by SHA-1; empty when it couldn't be asked.
    static func report(_ jars: [ModJar], minecraft: String, loader: String, releases: [String] = [],
                       listings: [String: ModListing] = [:]) -> ModReport {
        guard !ContentRules.modLoaders(loader).isEmpty else { return ModReport() }
        let at = Installation(minecraft: minecraft, loader: loader, connector: hasConnector(jars))
        var fitting: Set<String> = []
        for jar in jars.flatMap(\.all) {
            if let mine = at.descriptor(jar), at.fits(mine) { fitting.formUnion(mine.ids) }
        }
        let problems = jars.compactMap { problem($0, at, fitting: fitting, listings: listings) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return ModReport(problems: problems,
                         suggestion: suggestion(problems.compactMap(\.needsMinecraft), current: minecraft, releases: releases))
    }

    /// The enabled jars of a mods folder, with what they carry.
    static func jars(in folder: URL) -> [ModJar] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                  options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "jar" }.map { ModJar.read($0, deep: true) }
    }

    /// The version more than half of `requirements` accept. `releases` are Mojang's, newest first.
    static func suggestion(_ requirements: [ModRequirement], current: String, releases: [String]) -> String? {
        guard !requirements.isEmpty else { return nil }
        var mentions: [String: Int] = [:]
        for requirement in requirements {
            let text = requirement.text
            let pattern = #"\d+(\.\d+)+"#
            var start = text.startIndex
            while let found = text.range(of: pattern, options: .regularExpression, range: start..<text.endIndex) {
                mentions[String(text[found]), default: 0] += 1
                start = found.upperBound
            }
        }
        var best: (version: String, parsed: MinecraftVersion, count: Int, named: Int)?
        for candidate in Set(releases + mentions.keys) where candidate != current {
            guard let parsed = MinecraftVersion(candidate) else { continue }
            // a version nobody released is only a bound in someone's range
            if !releases.isEmpty && !releases.contains(candidate) { continue }
            let count = requirements.filter { $0.allows(parsed) == true }.count
            let named = mentions[candidate] ?? 0
            if let best, (best.count, best.named, best.parsed) >= (count, named, parsed) { continue }
            best = (candidate, parsed, count, named)
        }
        guard let best, best.count * 2 > requirements.count else { return nil }
        return best.version
    }
}
