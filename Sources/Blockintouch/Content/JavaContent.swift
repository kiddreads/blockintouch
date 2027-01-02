// Mods and packs in a Java installation's game folder (AppPaths.instance), as Classic Java and Geode
// find them:
//   mods/*.jar                     off: *.jar.disabled
//   resourcepacks/, shaderpacks/   off: moved to <folder>-disabled/
//   saves/<world>/datapacks/       off: moved to datapacks-disabled/
//   saves/<world>/
// What came from Modrinth or CurseForge is noted in blockintouch-java-content.json, for updates.
// All file work: call it off the main thread.

import Foundation
import ZIPFoundation

struct JavaContent: Sendable {
    let instance: URL

    private var recordsFile: URL { instance.appendingPathComponent("blockintouch-java-content.json") }
    /// Where Geode moves mods Crystall Metal can't draw with.
    static let waitingFolder = "crystall-metal-off"
    static let disabledSuffix = ".disabled"

    func folder(_ kind: ContentKind, world: String? = nil, disabled: Bool = false) -> URL {
        func sub(_ name: String, _ base: URL) -> URL { base.appendingPathComponent(name, isDirectory: true) }
        switch kind {
        case .mod, .modpack: return sub("mods", instance)
        case .resourcePack: return sub(disabled ? "resourcepacks-disabled" : "resourcepacks", instance)
        case .shaderPack: return sub(disabled ? "shaderpacks-disabled" : "shaderpacks", instance)
        case .dataPack: return sub(disabled ? "datapacks-disabled" : "datapacks", sub(world ?? "", sub("saves", instance)))
        case .world: return sub("saves", instance)
        }
    }

    private static func contents(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                      options: .skipsHiddenFiles)) ?? []
    }

    func worlds() -> [String] {
        Self.contents(folder(.world)).filter { Files.exists($0.appendingPathComponent("level.dat")) }
            .map(\.lastPathComponent).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The name a file has when it is on.
    static func fileName(_ url: URL) -> String {
        let name = url.lastPathComponent
        return name.hasSuffix(disabledSuffix) ? String(name.dropLast(disabledSuffix.count)) : name
    }

    // MARK: Records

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

    func remember(_ record: ContentRecord) {
        var all = records()
        all.removeAll { $0.kind == record.kind && $0.world == record.world && $0.fileName == record.fileName }
        all.append(record)
        save(all)
    }

    func forget(_ kind: ContentKind, world: String?, fileName: String) {
        var all = records()
        all.removeAll { $0.kind == kind && $0.world == world && $0.fileName == fileName }
        save(all)
    }

    // MARK: Listing

    func items(_ kind: ContentKind, world: String? = nil) -> [ContentItem] {
        if kind == .dataPack && world == nil { return [] }
        let records = records()
        func item(_ url: URL, enabled: Bool, waiting: Bool = false) -> ContentItem {
            let fileName = Self.fileName(url)
            var item = ContentItem(url: url, kind: kind, world: world, name: (fileName as NSString).deletingPathExtension)
            if Files.isDirectory(url) { item.name = fileName }
            item.bytes = Files.size(url)
            item.enabled = enabled
            item.waiting = waiting
            item.record = records.first { $0.kind == kind && $0.world == world && $0.fileName == fileName }
            if kind == .mod {
                let jar = ModJar.read(url)
                item.modIDs = jar.ids
                item.name = jar.name ?? item.name
                item.version = jar.version ?? ""
            }
            if let record = item.record {
                item.name = record.title
                item.version = record.version
            }
            return item
        }
        var found: [ContentItem] = []
        switch kind {
        case .mod:
            for url in Self.contents(folder(.mod)) where !Files.isDirectory(url) {
                let name = url.lastPathComponent.lowercased()
                if name.hasSuffix(".jar") { found.append(item(url, enabled: true)) }
                else if name.hasSuffix(".jar" + Self.disabledSuffix) { found.append(item(url, enabled: false)) }
            }
            for url in Self.contents(folder(.mod).appendingPathComponent(Self.waitingFolder, isDirectory: true))
                where url.pathExtension.lowercased() == "jar" {
                found.append(item(url, enabled: false, waiting: true))
            }
        case .resourcePack, .shaderPack, .dataPack:
            for disabled in [false, true] {
                for url in Self.contents(folder(kind, world: world, disabled: disabled)) {
                    // Iris keeps a settings file beside each shader pack
                    guard url.pathExtension.lowercased() == "zip" || Files.isDirectory(url) else { continue }
                    found.append(item(url, enabled: !disabled))
                }
            }
        case .world:
            for url in Self.contents(folder(.world)) where Files.exists(url.appendingPathComponent("level.dat")) {
                found.append(item(url, enabled: true))
            }
        case .modpack:
            break
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Changes

    func setEnabled(_ item: ContentItem, _ enabled: Bool) throws {
        guard item.enabled != enabled, !item.waiting, item.kind != .world else { return }
        let name = Self.fileName(item.url)
        let directory: URL
        let target: String
        if item.kind == .mod {
            directory = folder(.mod)
            target = enabled ? name : name + Self.disabledSuffix
        } else {
            directory = folder(item.kind, world: item.world, disabled: !enabled)
            target = name
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(target)
        // never over another file
        guard !Files.exists(destination) else {
            throw BlockintouchError.message("There is already a file called \(target). Delete one of the two first.")
        }
        try FileManager.default.moveItem(at: item.url, to: destination)
    }

    func delete(_ item: ContentItem) throws {
        try FileManager.default.removeItem(at: item.url)
        forget(item.kind, world: item.world, fileName: Self.fileName(item.url))
    }

    /// Moves a checked file in as `fileName` and removes the copies it replaces.
    @discardableResult
    func place(_ source: URL, as fileName: String, kind: ContentKind, world: String?, enabled: Bool,
               replacing: [ContentItem] = []) throws -> URL {
        let manager = FileManager.default
        let directory = folder(kind, world: world, disabled: !enabled && kind != .mod)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = !enabled && kind == .mod ? fileName + Self.disabledSuffix : fileName
        var destination = directory.appendingPathComponent(name)
        // A file the player put there themselves stays; one being replaced goes.
        if Files.exists(destination) && !replacing.contains(where: { Files.isSame($0.url, destination) }) {
            let mine = kind == .mod || records().contains { $0.kind == kind && $0.world == world && $0.fileName == fileName }
            if !mine { destination = Files.unused(name, in: directory) }
        }
        let staging = directory.appendingPathComponent(".import-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: staging) }
        try manager.moveItem(at: source, to: staging)
        if Files.exists(destination) { try manager.removeItem(at: destination) }
        try manager.moveItem(at: staging, to: destination)
        for old in replacing where !Files.isSame(old.url, destination) {
            try? manager.removeItem(at: old.url)
            forget(kind, world: world, fileName: Self.fileName(old.url))
        }
        return destination
    }

    // MARK: Worlds

    /// Unzips a world into saves/, beside the ones that are there. Returns its folder name.
    @discardableResult
    func installWorld(_ zip: URL, name: String) throws -> String {
        let archive = try Zip.open(zip)
        for entry in archive where Zip.safePath(entry.path) == nil && !entry.path.isEmpty {
            throw BlockintouchError.message("That world wants to write outside its folder, so it wasn’t installed.")
        }
        let members = Zip.files(archive)
        let levels = members.filter { $0.path == "level.dat" || $0.path.hasSuffix("/level.dat") }
        guard let level = levels.first, levels.count == 1 else {
            throw BlockintouchError.message(levels.isEmpty ? "That zip has no world in it (no level.dat)."
                                                           : "That zip holds several worlds. Unzip it and add one at a time.")
        }
        let prefix = String(level.path.dropLast("level.dat".count))
        let folderName = prefix.split(separator: "/").last.map(String.init) ?? name
        let saves = folder(.world)
        try FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)
        let staging = saves.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try Zip.extract(members, under: prefix, from: archive, to: staging) { _ in }
        let target = Files.unused(Files.safeName(folderName, fallback: "World"), in: saves)
        try FileManager.default.moveItem(at: staging, to: target)
        return target.lastPathComponent
    }

    // MARK: Files from the player

    /// What a file from Files is, judged by what is in it.
    enum Dropped: Equatable {
        case mod, resourcePack, shaderPack, dataPack, world, modpack
    }

    static func classify(_ source: URL) throws -> Dropped {
        let ext = source.pathExtension.lowercased()
        if ext == "jar" { return .mod }
        if ext == "mrpack" { return .modpack }
        if ext == "hmod" || ext == "hshader" {
            throw BlockintouchError.message("That file is for Horizon. This installation takes Java mods and packs.")
        }
        guard Files.isDirectory(source) || ext == "zip" else {
            throw BlockintouchError.message("Pick a .jar mod, a pack (.zip or folder), a world or a modpack (.mrpack).")
        }
        let paths = Set(HorizonFormats.paths(in: source))
        if paths.contains(PackPlan.indexName) || paths.contains(PackPlan.manifestName) && ext == "zip" { return .modpack }
        if paths.contains("pack.mcmeta") {
            return paths.contains { $0.hasPrefix("data/") } && !paths.contains { $0.hasPrefix("assets/") } ? .dataPack : .resourcePack
        }
        if paths.contains(where: { $0.hasPrefix("shaders/") }) { return .shaderPack }
        if paths.contains(where: { $0 == "level.dat" || $0.hasSuffix("/level.dat") }) { return .world }
        throw BlockintouchError.message("That isn’t a mod, pack, world or modpack.")
    }
}
