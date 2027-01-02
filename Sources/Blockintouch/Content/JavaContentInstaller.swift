// Installs and updates a Java installation's mods, packs and worlds from Modrinth and CurseForge.
// Everything a mod needs is found and downloaded before any of it goes into the game folder.

import Combine
import Foundation

@MainActor
final class JavaContentInstaller: ObservableObject {
    static let shared = JavaContentInstaller()

    struct Target: Sendable {
        var instance: URL
        var minecraft: String
        var loader: String?
        var content: JavaContent { JavaContent(instance: instance) }
        var modLoaders: [String] { ContentRules.modLoaders(loader) }
    }

    /// Newer versions found, by item path.
    @Published private(set) var updates: [String: ContentRelease] = [:]
    /// Which Modrinth version installed files are, by item path, found by checksum.
    @Published private(set) var known: [String: ContentRelease] = [:]
    /// Bumped when files change, so the page looks again.
    @Published private(set) var revision = 0

    func changed() { revision += 1 }

    private static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

    static func key(_ target: Target, _ kind: ContentKind, _ world: String?, _ source: ContentSource, _ projectID: String) -> String {
        [target.instance.lastPathComponent, kind.rawValue, world ?? "", source.rawValue, projectID].joined(separator: "|")
    }

    // MARK: Finding

    private func versions(_ source: ContentSource, _ projectID: String, kind: ContentKind,
                          target: Target) async throws -> [ContentRelease] {
        switch source {
        case .modrinth:
            let loaders = Modrinth.versionLoaders(kind, mods: target.modLoaders)
            return try await Modrinth.versions(projectID, loaders: loaders, gameVersions: [target.minecraft])
        case .curseforge:
            return try await CurseForgeKey.client().files(projectID, gameVersion: target.minecraft,
                                                          loader: kind == .mod ? target.loader : nil)
        case .horizon:
            return []
        }
    }

    private struct Wanted {
        var release: ContentRelease
        var title: String
    }

    /// `release` and what it needs, needed things first.
    private func resolve(_ source: ContentSource, _ release: ContentRelease, title: String, kind: ContentKind,
                         target: Target, installed: [ContentItem], visited: inout Set<String>,
                         notes: inout [String]) async throws -> (new: [Wanted], switchOn: [ContentItem]) {
        var new: [Wanted] = []
        var switchOn: [ContentItem] = []
        var needs = release.needs
        for versionID in release.needVersions {
            if let needed = try await Modrinth.version(versionID) { needs.append(needed.projectID) }
        }
        for projectID in needs {
            guard visited.insert(projectID).inserted, visited.count <= 48 else { continue }
            if let have = installed.first(where: {
                   Self.project(of: $0, source, identified: known.mapValues(\.projectID)) == projectID
               }),
               known[have.id]?.gameVersions.contains(target.minecraft) != false {
                if !have.enabled && !have.waiting { switchOn.append(have) }
                continue
            }
            let name = await self.name(source, projectID)
            guard let needed = ContentRules.best(try await versions(source, projectID, kind: kind, target: target)) else {
                if kind != .mod {
                    notes.append("It also asks for \(name), which has no version for Minecraft \(target.minecraft).")
                    continue
                }
                let loader = target.loader.map { " with " + GeodeLoaders.title($0) } ?? ""
                throw BlockintouchError.message("\(title) needs \(name), which has no version for Minecraft \(target.minecraft)\(loader).")
            }
            let more = try await resolve(source, needed, title: name, kind: kind, target: target, installed: installed,
                                         visited: &visited, notes: &notes)
            new += more.new + [Wanted(release: needed, title: name)]
            switchOn += more.switchOn
        }
        return (new, switchOn)
    }

    private func name(_ source: ContentSource, _ projectID: String) async -> String {
        switch source {
        case .modrinth:
            return (try? await Modrinth.projects([projectID]).first?.title) ?? "another mod"
        case .curseforge:
            guard let id = Int(projectID), let client = try? CurseForgeKey.client() else { return "another mod" }
            return (try? await client.mods([id])[id]?.name) ?? "another mod"
        case .horizon:
            return projectID
        }
    }

    private nonisolated static func project(of item: ContentItem, _ source: ContentSource,
                                            identified: [String: String]) -> String? {
        if let record = item.record, record.source == source { return record.projectID }
        return source == .modrinth ? identified[item.id] : nil
    }

    // MARK: Installing

    /// Installs the newest version for this installation (or `release`) with what it needs.
    /// Returns something to tell the player, or nil.
    func install(_ source: ContentSource, projectID: String, title: String, kind: ContentKind, world: String?,
                 target: Target, release: ContentRelease? = nil, page: URL? = nil,
                 report: @escaping ContentJobs.Report) async throws -> String? {
        defer { revision += 1 }
        if kind == .world { return try await installWorld(projectID: projectID, title: title, target: target, page: page, report: report) }
        let heading = "Installing " + title
        report(TaskProgress(title: heading, detail: "Finding the version for Minecraft \(target.minecraft)"))

        let content = target.content
        let installed = await Task.detached(priority: .userInitiated) { content.items(kind, world: world) }.value
        await identify(installed)

        var found = release
        if found == nil { found = ContentRules.best(try await versions(source, projectID, kind: kind, target: target)) }
        guard let first = found else {
            let loader = kind == .mod ? target.loader.map { " with " + GeodeLoaders.title($0) } ?? "" : ""
            throw BlockintouchError.message("\(title) has no version for Minecraft \(target.minecraft)\(loader).")
        }
        var visited: Set<String> = [projectID]
        var notes: [String] = []
        let needed = try await resolve(source, first, title: title, kind: kind, target: target, installed: installed,
                                       visited: &visited, notes: &notes)
        let wanted = needed.new + [Wanted(release: first, title: title)]

        let blocked = wanted.filter { $0.release.url == nil }
        if !blocked.isEmpty {
            let client = try? CurseForgeKey.client()
            let mods = (try? await client?.mods(blocked.compactMap { Int($0.release.projectID) })) ?? [:]
            throw ContentBlocked(files: blocked.map { item in
                ContentBlocked.File(name: item.title, page: CurseForge.page(of: mods[Int(item.release.projectID) ?? 0],
                                                                            fileID: item.release.versionID) ?? page)
            })
        }

        // everything arrives, checked, before anything goes in
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("content-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        var downloads: [ContentWeb.Download] = []
        for (index, item) in wanted.enumerated() {
            guard let url = item.release.url, ContentWeb.allowedDownload(url) else {
                throw BlockintouchError.message("This download points somewhere unexpected, so it was skipped.")
            }
            downloads.append(ContentWeb.Download(name: item.release.fileName, urls: [url],
                                                 target: staging.appendingPathComponent("\(index)"), size: item.release.size,
                                                 checksum: item.release.checksum, hash: item.release.hash))
        }
        let total = downloads.reduce(Int64(0)) { $0 + $1.size }
        try Files.requireSpace(total)
        let count = downloads.count
        report(TaskProgress(title: heading, detail: count == 1 ? Self.bytes(total) : "\(count) files", fraction: 0))
        try await ContentWeb.fetch(downloads) { files, bytes in
            report(TaskProgress(title: heading, detail: "\(files) of \(count) files",
                                fraction: total > 0 ? min(1, Double(bytes) / Double(total)) : nil))
        }
        try Task.checkCancellation()

        let targets = downloads.map(\.target)
        let identified = known.mapValues(\.projectID)
        try await Task.detached(priority: .userInitiated) {
            for (index, item) in wanted.enumerated() {
                let projectID = item.release.projectID
                let current = content.items(kind, world: world)
                let ids = kind == .mod ? Set(ModJar.read(targets[index]).ids) : []
                let old = current.filter { have in
                    !have.waiting && (Self.project(of: have, source, identified: identified) == projectID
                                      || !ids.isDisjoint(with: have.modIDs))
                }
                // an update keeps a mod that was off off; something asked for or needed is turned on
                let enabled = release != nil && index == wanted.count - 1 && !old.isEmpty ? old.contains(where: \.enabled) : true
                let placed = try content.place(targets[index], as: item.release.fileName, kind: kind, world: world,
                                               enabled: enabled, replacing: old)
                content.remember(ContentRecord(kind: kind, world: world, fileName: JavaContent.fileName(placed), source: source,
                                               projectID: projectID, title: item.title, versionID: item.release.versionID,
                                               version: item.release.version, published: item.release.published))
            }
            for item in needed.switchOn { try? content.setEnabled(item, true) }
        }.value
        updates = updates.filter { Files.exists(URL(fileURLWithPath: $0.key)) }
        if !needed.new.isEmpty { notes.insert("Also added: " + needed.new.map(\.title).joined(separator: ", ") + ".", at: 0) }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    private func installWorld(projectID: String, title: String, target: Target, page: URL?,
                              report: @escaping ContentJobs.Report) async throws -> String? {
        let heading = "Installing " + title
        report(TaskProgress(title: heading, detail: "Finding the world"))
        let client = try CurseForgeKey.client()
        // Worlds open in later Minecraft, so any file made for this version or an earlier one does.
        let files = try await client.files(projectID, gameVersion: nil, loader: nil)
        guard let game = MinecraftVersion(target.minecraft) else {
            throw BlockintouchError.message("Worlds can’t be matched to Minecraft \(target.minecraft).")
        }
        let fitting = files.filter { file in
            file.gameVersions.isEmpty || file.gameVersions.contains { MinecraftVersion($0).map { $0 <= game } == true }
        }
        guard let release = ContentRules.best(fitting) else {
            throw BlockintouchError.message("\(title) is only made for newer Minecraft than \(target.minecraft).")
        }
        guard release.url != nil else {
            let id = Int(projectID) ?? 0
            let mod = try? await client.mods([id])[id]
            throw ContentBlocked(files: [ContentBlocked.File(name: title,
                                                             page: CurseForge.page(of: mod, fileID: release.versionID) ?? page)])
        }
        report(TaskProgress(title: heading, detail: Self.bytes(release.size)))
        let file = try await ContentWeb.download(release)
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()
        report(TaskProgress(title: heading, detail: "Unpacking"))
        let content = target.content
        let folder = try await Task.detached(priority: .userInitiated) { try content.installWorld(file, name: title) }.value
        return "It is in your worlds as \(folder)."
    }

    // MARK: Updates

    private nonisolated static func hashes(_ items: [ContentItem]) async -> [String: String] {
        await Task.detached(priority: .utility) {
            var found: [String: String] = [:]
            for item in items where !Files.isDirectory(item.url) {
                if let sha1 = try? ContentWeb.checksum(item.url, .sha1) { found[item.id] = sha1 }
            }
            return found
        }.value
    }

    /// Finds installed files on Modrinth by checksum, so files the player added count too.
    @discardableResult
    private func identify(_ items: [ContentItem]) async -> [String: String] {
        let hashes = await Self.hashes(items.filter { $0.kind != .world })
        guard let found = try? await Modrinth.files(sha1: Array(hashes.values)) else { return hashes }
        await ModListings.shared.remember(found)
        var all = known
        for (path, sha1) in hashes { all[path] = found[sha1] }
        known = all
        return hashes
    }

    /// Asks Modrinth about every mod and the jars inside, for the page's warnings.
    func lookUpMods(_ target: Target) async {
        let content = target.content
        let hashes = await Task.detached(priority: .utility) {
            ModCheck.jars(in: content.folder(.mod)).flatMap(\.all).map(\.sha1)
        }.value
        _ = await ModListings.shared.lookUp(hashes)
    }

    /// Quietly does nothing when offline.
    func checkUpdates(_ kind: ContentKind, world: String?, target: Target) async {
        guard kind != .world, kind != .modpack else { return }
        let content = target.content
        let items = await Task.detached(priority: .utility) { content.items(kind, world: world) }.value
        let hashes = await identify(items)
        let loaders = Modrinth.versionLoaders(kind, mods: target.modLoaders)
        let candidates = (try? await Modrinth.updates(sha1: Array(hashes.values), loaders: loaders,
                                                      gameVersions: [target.minecraft])) ?? [:]
        let client = try? CurseForgeKey.client()
        // mods that don't fit what they say they need, read off the main thread
        let (minecraft, loader) = (target.minecraft, target.loader ?? "")
        let misfits = kind != .mod ? [] : await Task.detached(priority: .utility) {
            Set(ModCheck.report(items.map { ModJar.read($0.url) }, minecraft: minecraft, loader: loader).problems.map(\.fileName))
        }.value
        var all = updates
        for item in items where !item.waiting {
            var newer: ContentRelease?
            // for a mod that doesn't fit, an older upload that does is the one wanted
            let misfit = misfits.contains(item.url.lastPathComponent)
            if let record = item.record, record.source == .curseforge {
                guard let client,
                      let latest = ContentRules.best((try? await client.files(record.projectID, gameVersion: target.minecraft,
                                                                              loader: kind == .mod ? target.loader : nil)) ?? []),
                      ContentRules.offersUpdate(installed: nil, installedID: record.versionID,
                                                published: misfit ? nil : record.published,
                                                candidate: latest, minecraft: target.minecraft, loaders: []) else {
                    all[item.id] = nil
                    continue
                }
                newer = latest
            } else if let sha1 = hashes[item.id], let candidate = candidates[sha1], let installed = known[item.id],
                      ContentRules.offersUpdate(installed: installed, installedID: installed.versionID, published: nil,
                                                candidate: candidate, minecraft: target.minecraft,
                                                loaders: kind == .mod ? target.modLoaders : []) {
                newer = candidate
            }
            all[item.id] = newer
        }
        updates = all
    }

    // MARK: Mods that don't fit

    /// A build of the same project made for this installation, to put in a mod's place.
    struct Fix: Sendable {
        var fileName: String
        var name: String
        var source: ContentSource
        var projectID: String
        var release: ContentRelease
    }

    /// The installation's enabled mods that need something else, and what can replace them.
    func modsThatDontFit(_ target: Target, releases: [String]) async -> (report: ModReport, fixes: [Fix]) {
        guard let loader = target.loader, !target.modLoaders.isEmpty else { return (ModReport(), []) }
        let content = target.content
        let (jars, records) = await Task.detached(priority: .userInitiated) {
            (ModCheck.jars(in: content.folder(.mod)), content.records().filter { $0.kind == .mod })
        }.value
        guard !jars.isEmpty else { return (ModReport(), []) }
        let listings = await ModListings.shared.lookUp(jars.flatMap(\.all).map(\.sha1))
        let minecraft = target.minecraft
        let report = ModCheck.report(jars, minecraft: minecraft, loader: loader, releases: releases, listings: listings)
        guard !report.problems.isEmpty else { return (report, []) }

        let loaders = target.modLoaders
        let projects: [(ModProblem, ContentSource, String, String)] = report.problems.compactMap { problem in
            if let sha1 = jars.first(where: { $0.fileName == problem.fileName })?.sha1, let listing = listings[sha1] {
                return (problem, .modrinth, listing.projectID, listing.versionID)
            }
            return records.first { $0.fileName == problem.fileName }
                .map { (problem, $0.source, $0.projectID, $0.versionID) }
        }
        let client = try? CurseForgeKey.client()
        let fixes = await withTaskGroup(of: Fix?.self) { group in
            for (problem, source, projectID, have) in projects {
                group.addTask {
                    var versions: [ContentRelease] = []
                    if source == .modrinth {
                        versions = (try? await Modrinth.versions(projectID, loaders: loaders, gameVersions: [minecraft])) ?? []
                    } else if source == .curseforge, let client {
                        versions = (try? await client.files(projectID, gameVersion: minecraft, loader: loader)) ?? []
                    }
                    guard let release = ContentRules.best(versions), release.versionID != have else { return nil }
                    return Fix(fileName: problem.fileName, name: problem.name, source: source, projectID: projectID, release: release)
                }
            }
            var fixes: [Fix] = []
            for await fix in group {
                if let fix { fixes.append(fix) }
            }
            return fixes.sorted { $0.name < $1.name }
        }
        return (report, fixes)
    }

    func source(of item: ContentItem) -> (source: ContentSource, projectID: String)? {
        if let record = item.record { return (record.source, record.projectID) }
        return known[item.id].map { (.modrinth, $0.projectID) }
    }

    func update(_ item: ContentItem, target: Target, report: @escaping ContentJobs.Report) async throws -> String? {
        guard let release = updates[item.id], let from = source(of: item) else { return nil }
        let note = try await install(from.source, projectID: from.projectID, title: item.name, kind: item.kind,
                                     world: item.world, target: target, release: release, report: report)
        updates[item.id] = nil
        return note
    }

    // MARK: Quick install

    struct QuickMod: Identifiable, Sendable {
        var id: String { slug }
        var slug: String
        var name: String
        var modID: String
    }

    static let quickMods = [
        QuickMod(slug: "fabric-api", name: "Fabric API", modID: "fabric-api"),
        QuickMod(slug: "sodium", name: "Sodium", modID: "sodium"),
        QuickMod(slug: "lithium", name: "Lithium", modID: "lithium"),
        QuickMod(slug: "iris", name: "Iris", modID: "iris"),
        QuickMod(slug: "modmenu", name: "Mod Menu", modID: "modmenu"),
        QuickMod(slug: "simple-voice-chat", name: "Simple Voice Chat", modID: "voicechat"),
    ]
    static let performancePack = ["fabric-api", "sodium", "lithium", "iris"]

    private var availability: [String: [String: ContentRelease]] = [:]

    /// The quick mods that have a build for this Minecraft and loader, by slug.
    func quickBuilds(_ target: Target) async throws -> [String: ContentRelease] {
        let loaders = target.modLoaders
        guard !loaders.isEmpty else { return [:] }
        let key = target.minecraft + "|" + loaders.joined(separator: ",")
        if let cached = availability[key] { return cached }
        let minecraft = target.minecraft
        let found = try await withThrowingTaskGroup(of: (String, ContentRelease?).self) { group in
            for mod in Self.quickMods {
                group.addTask {
                    let versions = try await Modrinth.versions(mod.slug, loaders: loaders, gameVersions: [minecraft])
                    return (mod.slug, ContentRules.best(versions))
                }
            }
            var found: [String: ContentRelease] = [:]
            for try await (slug, release) in group { found[slug] = release }
            return found
        }
        availability[key] = found
        return found
    }
}
