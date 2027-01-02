// Converts one or several .jar files into a Horizon installation and says what came of each.

import Foundation

struct JarReport: Identifiable, Sendable {
    enum Kind: Sendable { case full, partial, codeOnly, nothing, library, failed }
    var id = UUID()
    var fileName: String
    var name: String
    var version = ""
    /// Blockintouch's own copy, kept to offer it to Classic Java.
    var jar: URL?
    var modID = ""
    var loaders: [JarLoader] = []
    var minecraft: String?
    var depends: [String] = []
    var kind: Kind = .failed
    var converted: [String] = []
    var notConverted: [String] = []
    var notes: [String] = []

    var verdict: String {
        switch kind {
        case .full: "Full content"
        case .partial: "Partial"
        case .codeOnly: "Can’t convert: everything is code"
        case .nothing: "Nothing Horizon can use"
        case .library: "Library for other mods. Horizon doesn’t need it."
        case .failed: "Couldn’t convert"
        }
    }

    /// The loader Classic Java installs by itself for this jar.
    var classicLoader: JarLoader? { loaders.first { $0 == .fabric || $0 == .quilt } }

    /// The loader to play this jar unchanged with: Geode installs all four.
    func loader(for engine: EngineKind) -> JarLoader? { engine == .geode ? loaders.first : classicLoader }

    var needsFabricAPI: Bool { depends.contains("fabric-api") || depends.contains("fabric") }

    /// What goes into the Java installation with this jar: itself, and the batch's libraries and needs for the same loader.
    func classicJars(in batch: [JarReport], for engine: EngineKind) -> [URL] {
        guard let loader = loader(for: engine) else { return [] }
        let needed = batch.filter { other in
            other.id != id && (other.kind == .library || depends.contains(other.modID))
                && (other.loaders.contains(loader) || loader == .quilt && other.loaders.contains(.fabric))
                && (other.minecraft == nil || other.minecraft == minecraft || other.kind == .library)
        }
        return ([self] + needed).compactMap(\.jar)
    }
}

struct JarBatch: Identifiable, Sendable {
    var id = UUID()
    var reports: [JarReport]
}

enum JarImport {
    /// Item ids from the installation's prepared Horizon resources, to check recipes against.
    static func vanillaItems(resources: URL) -> Set<String>? {
        guard let data = try? Data(contentsOf: resources.appendingPathComponent("items.json")),
              let items = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], !items.isEmpty else { return nil }
        return Set(items.keys)
    }

    /// Call off the main thread. `work` is a folder of its own; the jars stay there for Classic Java.
    static func run(_ urls: [URL], content: HorizonContent, world: String?, vanillaItems: Set<String>?, work: URL,
                    progress: (String, Double) -> Void) -> JarBatch {
        var reports: [JarReport] = []
        var plans: [(index: Int, plan: JarPlan)] = []
        for (number, url) in urls.enumerated() {
            let fileName = url.lastPathComponent
            progress(fileName, Double(number) / Double(urls.count * 2))
            var report = JarReport(fileName: fileName, name: url.deletingPathExtension().lastPathComponent)
            do {
                let folder = work.appendingPathComponent("in-\(number)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // Fabric only loads files that end in .jar, so a long name keeps its ending.
                let copy = folder.appendingPathComponent(Files.safeName(url.deletingPathExtension().lastPathComponent) + ".jar")
                try Files.reading(url) { source in
                    // The jar and what is made of it.
                    try Files.requireSpace(Files.size(source) * 3)
                    try FileManager.default.copyItem(at: source, to: copy)
                }
                report.jar = copy
                let jar = try JarArchive(copy)
                let inspection = JarInspector.inspect(jar)
                let meta = inspection.metadata
                report.name = meta.name
                report.version = meta.version
                report.loaders = meta.loaders
                report.minecraft = meta.minecraft
                report.depends = meta.depends
                report.modID = meta.id
                let plan = JarConverter.plan(jar, inspection)
                if JarInspector.isLibrary(meta.id) && plan.blocks.isEmpty && plan.items.isEmpty {
                    report.kind = .library
                } else {
                    plans.append((reports.count, plan))
                }
            } catch {
                report.notes.append(error.localizedDescription)
            }
            reports.append(report)
        }

        let installed = installedContent(content)
        var known = JarKnown(vanillaItems: vanillaItems)
        known.items = plans.reduce(into: installed.items) { $0.formUnion($1.plan.ids) }
        known.mods = plans.reduce(into: installed.mods) { $0.insert($1.plan.modID) }

        for (number, entry) in plans.enumerated() {
            let (index, plan) = entry
            progress(reports[index].fileName, 0.5 + Double(number) / Double(plans.count * 2))
            do {
                let folder = work.appendingPathComponent("out-\(number)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let output = try JarConverter.write(plan, known: known, into: folder)
                reports[index].converted = output.converted
                reports[index].notConverted = output.notConverted
                if output.converted.isEmpty {
                    reports[index].kind = plan.inspection.hasCode ? .codeOnly : .nothing
                } else {
                    reports[index].kind = output.notConverted.isEmpty ? .full : .partial
                }
                reports[index].notes += try install(output, modID: plan.modID, into: content, world: world)
            } catch {
                reports[index].kind = .failed
                reports[index].notes.append(error.localizedDescription)
            }
        }

        // What it says it needs and nothing here provides.
        for index in reports.indices where reports[index].kind == .full || reports[index].kind == .partial {
            let missing = reports[index].depends.filter {
                !JarInspector.isLibrary($0) && !known.mods.contains(JarConverter.modID($0))
            }
            if !missing.isEmpty { reports[index].notes.append("Needs " + missing.joined(separator: ", ") + ": convert that too.") }
        }
        progress("", 1)
        return JarBatch(reports: reports)
    }

    private static func installedContent(_ content: HorizonContent) -> (mods: Set<String>, items: Set<String>) {
        var mods: Set<String> = []
        var items: Set<String> = []
        for item in content.items(.mod) {
            guard let manifest = item.manifest else { continue }
            mods.insert(manifest.id)
            for path in HorizonFormats.paths(in: item.url) {
                let parts = path.split(separator: "/").map(String.init)
                if parts.count == 5, parts[0] == "data", parts[2] == "horizon", parts[3] == "block" || parts[3] == "item",
                   parts[4].hasSuffix(".json") {
                    items.insert(parts[1] + ":" + parts[4].dropLast(5))
                }
            }
        }
        return (mods, items)
    }

    /// The world data packs go into when none was picked: the one played last.
    private static func latestWorld(_ content: HorizonContent) -> String? {
        let saves = content.instance.appendingPathComponent("saves", isDirectory: true)
        return content.worlds().max {
            Files.modified(saves.appendingPathComponent($0).appendingPathComponent("level.dat"))
                < Files.modified(saves.appendingPathComponent($1).appendingPathComponent("level.dat"))
        }
    }

    private static func install(_ output: JarOutput, modID: String, into content: HorizonContent, world: String?) throws -> [String] {
        var notes: [String] = []
        if let mod = output.mod {
            // A mod that came from Horizon's registry is a real port: better than this.
            let online = content.items(.mod).contains { $0.manifest?.id == modID && $0.record != nil }
            if online {
                return ["The Horizon mod “\(modID)” is already installed, so it was kept."]
            }
            let placed = try content.place(mod, as: modID + ".hmod", kind: .mod, world: nil, move: true)
            if let note = content.turnOn(placed) { notes.append(note) }
        }
        if let pack = output.resourcePack {
            let placed = try content.place(pack, as: pack.lastPathComponent, kind: .resourcePack, world: nil, move: true)
            if let note = content.turnOn(placed) { notes.append(note) }
        }
        if let pack = output.dataPack {
            if let world = world ?? latestWorld(content) {
                try content.place(pack, as: pack.lastPathComponent, kind: .dataPack, world: world, move: true)
                notes.append("Its vanilla changes are in the world “\(world)”.")
            } else {
                notes.append("Its vanilla changes need a world. Make one, then convert again.")
            }
        }
        return notes
    }
}
