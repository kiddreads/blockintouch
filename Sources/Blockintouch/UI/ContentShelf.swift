// One installation's content, whatever runs it: what it offers, what is in it, and how to change
// it. Horizon keeps its own registry, formats and installer; Classic Java and Geode share theirs.

import SwiftUI

struct ShelfListing {
    var worlds: [String] = []
    /// The world data packs are shown for.
    var world: String?
    var items: [ContentItem] = []
    /// ContentHit ids of what is installed.
    var installed: Set<String> = []
}

enum HitState: Equatable {
    case available, installed, busy
    /// Something else has to finish first.
    case waiting
}

@MainActor
protocol ContentShelf {
    var profile: GameProfile { get }
    var kinds: [ContentKind] { get }
    /// File extensions Add File and the Import folder take ("" also matches folders).
    var extensions: [String] { get }
    func sources(_ kind: ContentKind) -> [ContentSource]
    func sorts(_ source: ContentSource) -> [ContentSort]
    func hint(_ kind: ContentKind) -> String
    func list(_ kind: ContentKind, world: String) async -> ShelfListing
    func categories(_ source: ContentSource, _ kind: ContentKind) async -> [ContentCategory]
    func search(_ source: ContentSource, _ kind: ContentKind, query: String, sort: ContentSort, category: String?,
                offset: Int) async throws -> (hits: [ContentHit], total: Int)
    func state(of hit: ContentHit, _ kind: ContentKind, _ listing: ShelfListing) -> HitState
    func install(_ hit: ContentHit, _ kind: ContentKind, world: String?, model: LauncherModel)
    func checkUpdates(_ kind: ContentKind, world: String?) async
    func hasUpdate(_ item: ContentItem) -> Bool
    func updateTitle(_ item: ContentItem) -> String
    func isBusy(_ item: ContentItem) -> Bool
    func update(_ item: ContentItem, model: LauncherModel)
    func canToggle(_ item: ContentItem) -> Bool
    func setEnabled(_ item: ContentItem, _ enabled: Bool, model: LauncherModel)
    func delete(_ item: ContentItem, model: LauncherModel)
    func detail(_ item: ContentItem) -> String
    func notes(_ item: ContentItem) -> [String]
    func addRequest(_ kind: ContentKind, world: String?, model: LauncherModel) -> LauncherImport
}

extension LauncherModel {
    func fail(_ title: String, error: Error) {
        alert = LauncherAlert(title: title, message: error.localizedDescription, actions: [.init(title: "OK")])
    }
}

// MARK: - Horizon

@MainActor
struct HorizonShelf: ContentShelf {
    let profile: GameProfile
    private var content: HorizonContent { HorizonContent(instance: AppPaths.instance(profile)) }
    private var installer: ContentInstaller { .shared }

    var kinds: [ContentKind] { ContentRules.kinds(engine: .horizon, loader: nil) }
    var extensions: [String] { ["zip", "jar", "hmod", "hshader"] }

    func sources(_ kind: ContentKind) -> [ContentSource] { ContentRules.sources(engine: .horizon, kind: kind) }

    // Horizon's registry gives no dates
    func sorts(_ source: ContentSource) -> [ContentSort] { source == .horizon ? [.relevance, .downloads] : ContentSort.allCases }

    func hint(_ kind: ContentKind) -> String {
        switch kind {
        case .mod: "Horizon’s own mods (.hmod) add blocks and items. A Java .jar is converted: its blocks, items, recipes and textures, not its code. Rust and WebAssembly mods and modpacks can’t run on iPad."
        case .resourcePack: "The last pack you turn on goes on top. Changes show the next time you play."
        case .shaderPack: "Shader packs made for Horizon, one at a time. It also has built-in ones under Video Settings."
        case .dataPack: "Recipes, loot, tags, functions and worldgen work as in Java. A pack made for another Minecraft version may stop a world from loading."
        case .modpack, .world: ""
        }
    }

    func list(_ kind: ContentKind, world: String) async -> ShelfListing {
        let content = content
        return await Task.detached(priority: .userInitiated) {
            var listing = ShelfListing()
            listing.worlds = content.worlds()
            listing.world = kind == .dataPack ? (listing.worlds.contains(world) ? world : listing.worlds.first) : nil
            listing.items = content.items(kind, world: listing.world)
            for record in content.records() where record.kind == kind && record.world == listing.world {
                listing.installed.insert(record.source.rawValue + ":" + record.projectID)
            }
            // a mod added from Files counts for the registry's of the same id
            if kind == .mod {
                for id in listing.items.compactMap(\.manifest?.id) { listing.installed.insert("horizon:" + id) }
            }
            return listing
        }.value
    }

    func categories(_ source: ContentSource, _ kind: ContentKind) async -> [ContentCategory] {
        switch source {
        case .modrinth: return (try? await Modrinth.categories(kind)) ?? []
        case .horizon: return (try? await HorizonRegistry.shared.load().categories(kind)) ?? []
        case .curseforge: return []
        }
    }

    func search(_ source: ContentSource, _ kind: ContentKind, query: String, sort: ContentSort, category: String?,
                offset: Int) async throws -> (hits: [ContentHit], total: Int) {
        switch source {
        case .modrinth:
            let filter = ContentFilter(gameVersions: HorizonVersions.accepted, category: category, sort: sort)
            return try await Modrinth.search(kind, query: query, filter: filter, offset: offset)
        case .horizon:
            let hits = try await HorizonRegistry.shared.load().search(kind, query: query, category: category)
            return (hits, hits.count)
        case .curseforge:
            return ([], 0)
        }
    }

    private func key(_ hit: ContentHit, _ kind: ContentKind, _ world: String?) -> String {
        ContentInstaller.key(hit, content, world)
    }

    func state(of hit: ContentHit, _ kind: ContentKind, _ listing: ShelfListing) -> HitState {
        if listing.installed.contains(hit.id) { return .installed }
        return installer.busy.contains(key(hit, kind, listing.world)) ? .busy : .available
    }

    func install(_ hit: ContentHit, _ kind: ContentKind, world: String?, model: LauncherModel) {
        let content = content
        let name = profile.name
        Task {
            do {
                let note = try await installer.install(hit, kind: kind, world: world, into: content)
                model.inbox.post(note == nil ? .success : .warning, "Installed " + hit.title, note ?? name)
            } catch {
                model.fail("Couldn’t install " + hit.title, error: error)
            }
        }
    }

    func checkUpdates(_ kind: ContentKind, world: String?) async {
        guard kind != .dataPack || world != nil else { return }
        let content = content
        let found = await Task.detached { content.items(kind, world: world) }.value
        await installer.checkUpdates(found, in: content)
    }

    func hasUpdate(_ item: ContentItem) -> Bool { installer.updates[item.id] != nil }
    func updateTitle(_ item: ContentItem) -> String { "Update" }
    func isBusy(_ item: ContentItem) -> Bool { installer.busy.contains(item.id) }

    func update(_ item: ContentItem, model: LauncherModel) {
        let content = content
        Task {
            do {
                let note = try await installer.update(item, in: content)
                model.inbox.post(note == nil ? .success : .warning, "Updated " + item.name, note ?? "")
            } catch {
                model.fail("Couldn’t update " + item.name, error: error)
            }
        }
    }

    func canToggle(_ item: ContentItem) -> Bool { item.blocked == nil }

    func setEnabled(_ item: ContentItem, _ enabled: Bool, model: LauncherModel) {
        do {
            if let note = try content.setEnabled(item, enabled) { model.inbox.post(.info, item.name, note) }
        } catch {
            model.fail(enabled ? "Couldn’t turn it on" : "Couldn’t turn it off", error: error)
        }
        installer.changed()
    }

    func delete(_ item: ContentItem, model: LauncherModel) {
        let content = content
        model.alert = LauncherAlert(title: "Delete " + item.name + "?",
                                    message: "It is removed from this installation.",
                                    symbol: "trash.fill", actions: [
            .init(title: "Delete", destructive: true) {
                do { try content.delete(item) } catch { model.fail("Couldn’t delete it", error: error) }
                ContentInstaller.shared.changed()
            },
            .init(title: "Cancel"),
        ])
    }

    func detail(_ item: ContentItem) -> String {
        [item.version, LauncherFormat.bytes(item.bytes), item.record?.source.title ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func notes(_ item: ContentItem) -> [String] {
        [installer.takenDown[item.id].map { "Taken down: " + $0 }, item.blocked ?? item.warning].compactMap { $0 }
    }

    func addRequest(_ kind: ContentKind, world: String?, model: LauncherModel) -> LauncherImport {
        let content = content
        return .mods(profile, world: world) { url in
            // Coordinated, so a file still in iCloud is downloaded first.
            let added = try await Task.detached(priority: .userInitiated) {
                try Files.reading(url) { try content.importFile($0, world: world) }
            }.value
            model.inbox.post(added.note == nil ? .success : .warning, "Added " + added.item.name,
                             added.note ?? added.item.kind.singular)
            ContentInstaller.shared.changed()
        }
    }
}

// MARK: - Classic Java and Geode

@MainActor
struct JavaShelf: ContentShelf {
    let profile: GameProfile
    private var installer: JavaContentInstaller { .shared }
    var target: JavaContentInstaller.Target {
        JavaContentInstaller.Target(instance: AppPaths.instance(profile), minecraft: profile.version, loader: profile.loader)
    }

    var kinds: [ContentKind] { ContentRules.kinds(engine: profile.engine, loader: profile.loader) }
    var hasModLoader: Bool { !ContentRules.modLoaders(profile.loader).isEmpty }
    var extensions: [String] { (hasModLoader ? ["jar"] : []) + ["zip", "mrpack", ""] }
    private var loaderName: String { profile.loader.map(GeodeLoaders.title) ?? "" }

    func sources(_ kind: ContentKind) -> [ContentSource] { ContentRules.sources(engine: profile.engine, kind: kind) }
    func sorts(_ source: ContentSource) -> [ContentSort] { ContentSort.allCases }

    func hint(_ kind: ContentKind) -> String {
        switch kind {
        case .mod: "Mods for Minecraft \(profile.version) with \(loaderName). What a mod needs is installed with it."
        case .modpack: "A modpack makes a new installation with its own mods, loader and settings."
        case .resourcePack: "Choose them in the game under Options → Resource Packs. Off hides a pack from the game."
        case .shaderPack:
            hasModLoader || profile.loader != nil
                ? "Shader packs need Iris or OptiFine. Choose them in the game’s video settings."
                : "Shader packs need OptiFine, or Iris with a Fabric loader."
        case .dataPack: "Data packs belong to one world. Off takes a pack out of that world."
        case .world: "Worlds from CurseForge, or a world zip from Files. Nothing you have is overwritten."
        }
    }

    func list(_ kind: ContentKind, world: String) async -> ShelfListing {
        let content = target.content
        let (minecraft, loader) = (profile.version, profile.loader ?? "")
        var listing = await Task.detached(priority: .userInitiated) {
            var listing = ShelfListing()
            listing.worlds = content.worlds()
            listing.world = kind == .dataPack ? (listing.worlds.contains(world) ? world : listing.worlds.first) : nil
            listing.items = content.items(kind, world: listing.world)
            return listing
        }.value
        if kind == .mod && !loader.isEmpty {
            // what is already known only: the update check does the asking
            let jars = await Task.detached(priority: .userInitiated) { ModCheck.jars(in: content.folder(.mod)) }.value
            let listings = await ModListings.shared.cached(jars.flatMap(\.all).map(\.sha1))
            let report = ModCheck.report(jars, minecraft: minecraft, loader: loader, listings: listings)
            for index in listing.items.indices where listing.items[index].enabled {
                let file = listing.items[index].url.lastPathComponent
                if let problem = report.problems.first(where: { $0.fileName == file }) {
                    listing.items[index].warning = "Doesn’t fit this installation: " + problem.reason + "."
                }
            }
        }
        for item in listing.items {
            if let from = installer.source(of: item) { listing.installed.insert(from.source.rawValue + ":" + from.projectID) }
        }
        return listing
    }

    func categories(_ source: ContentSource, _ kind: ContentKind) async -> [ContentCategory] {
        switch source {
        case .modrinth: return (try? await Modrinth.categories(kind)) ?? []
        case .curseforge: return (try? await CurseForgeKey.client().categories(kind)) ?? []
        case .horizon: return []
        }
    }

    func search(_ source: ContentSource, _ kind: ContentKind, query: String, sort: ContentSort, category: String?,
                offset: Int) async throws -> (hits: [ContentHit], total: Int) {
        switch source {
        case .modrinth:
            let filter = ContentFilter(gameVersions: [profile.version],
                                       loaders: kind == .mod ? target.modLoaders : [], category: category, sort: sort)
            return try await Modrinth.search(kind, query: query, filter: filter, offset: offset)
        case .curseforge:
            // worlds open in later Minecraft too; the version is matched when installing
            return try await CurseForgeKey.client().search(kind, query: query,
                                                           gameVersion: kind == .world ? nil : profile.version,
                                                           loader: profile.loader, category: category, sort: sort, offset: offset)
        case .horizon:
            return ([], 0)
        }
    }

    private func key(_ hit: ContentHit, _ kind: ContentKind, _ world: String?) -> String {
        JavaContentInstaller.key(target, kind, world, hit.source, hit.projectID)
    }

    func state(of hit: ContentHit, _ kind: ContentKind, _ listing: ShelfListing) -> HitState {
        if ContentJobs.shared.contains(key(hit, kind, listing.world)) { return .busy }
        if listing.installed.contains(hit.id) { return .installed }
        // a jar added by hand: its mod id is usually the project's name
        if kind == .mod && !hit.slug.isEmpty && listing.items.contains(where: { $0.modIDs.contains(hit.slug) }) { return .installed }
        return .available
    }

    func install(_ hit: ContentHit, _ kind: ContentKind, world: String?, model: LauncherModel) {
        confirmOpenGL([hit.slug], model: model) { _ in
            run(key(hit, kind, world), title: hit.title, model: model) { report in
                let note = try await installer.install(hit.source, projectID: hit.projectID, title: hit.title, kind: kind,
                                                       world: world, target: target, page: hit.pageURL, report: report)
                model.inbox.post(.success, "Installed " + hit.title, note ?? profile.name)
            }
        }
    }

    private func run(_ key: String, title: String, model: LauncherModel,
                     work: @escaping @MainActor (@escaping ContentJobs.Report) async throws -> Void) {
        ContentJobs.shared.start(key, title: "Installing " + title) { report in
            do {
                try await work(report)
                ChunkyHaptics.success()
            } catch {
                model.contentFailed("Couldn’t install " + title, error,
                                    hint: "Download it from its page in the browser, then add it with Add File.")
            }
            model.revision += 1
        }
    }

    /// Crystall Metal moves Sodium, Iris and their kind aside: said before they are installed.
    /// `proceed(true)` means without them.
    func confirmOpenGL(_ names: [String], model: LauncherModel, offerWithout: Bool = false,
                       proceed: @escaping @MainActor (Bool) -> Void) {
        let renderer = profile.options[GeodeRenderer.option]
        guard profile.engine == .geode, ContentRules.changesOpenGL(names),
              ContentRules.metalSetsModsAside(minecraft: profile.version, loader: profile.loader, renderer: renderer) else {
            return proceed(false)
        }
        let must = GeodeRenderer.metalOnly(profile.version)
        var actions: [LauncherAlert.Action] = []
        if offerWithout { actions.append(.init(title: "Install the others") { proceed(true) }) }
        actions.append(.init(title: "Install anyway") { proceed(false) })
        if !must {
            actions.append(.init(title: "Change renderer") { model.sheet = .editor(profile, profile.engine) })
        }
        actions.append(.init(title: "Cancel"))
        model.alert = LauncherAlert(
            title: "Crystall Metal sets these aside",
            message: "Geode draws this installation with Crystall Metal, which can’t run next to Sodium, Iris or mods that need them. "
                + "It moves them to mods/crystall-metal-off when you play."
                + (must ? " On iPhone and iPad only Crystall Metal can draw Minecraft \(profile.version)."
                        : " With another renderer, such as MobileGlues, they work."),
            symbol: "puzzlepiece.extension.fill", actions: actions)
    }

    /// The quick install row: one mod, or the performance pack.
    func installQuick(_ mods: [JavaContentInstaller.QuickMod], title: String, builds: [String: ContentRelease],
                      key: String, model: LauncherModel) {
        confirmOpenGL(mods.map(\.slug), model: model, offerWithout: mods.count > 1) { without in
            let chosen = without ? mods.filter { !ContentRules.changesOpenGL([$0.slug]) } : mods
            run(key, title: title, model: model) { report in
                var notes: [String] = []
                for mod in chosen {
                    guard let build = builds[mod.slug] else { continue }
                    let note = try await installer.install(.modrinth, projectID: build.projectID, title: mod.name, kind: .mod,
                                                           world: nil, target: target, release: nil, report: report)
                    if let note { notes.append(note) }
                }
                model.inbox.post(.success, "Installed " + title, notes.isEmpty ? profile.name : notes.joined(separator: " "))
            }
        }
    }

    func checkUpdates(_ kind: ContentKind, world: String?) async {
        guard kind != .dataPack || world != nil else { return }
        if kind == .mod { await installer.lookUpMods(target) }
        await installer.checkUpdates(kind, world: world, target: target)
    }

    func hasUpdate(_ item: ContentItem) -> Bool { installer.updates[item.id] != nil }
    func updateTitle(_ item: ContentItem) -> String {
        item.kind == .mod && item.warning != nil ? "Get the \(profile.version) version" : "Update"
    }
    func isBusy(_ item: ContentItem) -> Bool { ContentJobs.shared.contains("update|" + item.id) }

    func update(_ item: ContentItem, model: LauncherModel) {
        ContentJobs.shared.start("update|" + item.id, title: "Updating " + item.name) { report in
            do {
                let note = try await installer.update(item, target: target, report: report)
                model.inbox.post(.success, "Updated " + item.name, note ?? profile.name)
            } catch {
                model.contentFailed("Couldn’t update " + item.name, error,
                                    hint: "Download it from its page in the browser, then add it with Add File.")
            }
            model.revision += 1
        }
    }

    func canToggle(_ item: ContentItem) -> Bool { item.kind != .world && !item.waiting }

    func setEnabled(_ item: ContentItem, _ enabled: Bool, model: LauncherModel) {
        do {
            try target.content.setEnabled(item, enabled)
        } catch {
            model.fail(enabled ? "Couldn’t turn it on" : "Couldn’t turn it off", error: error)
        }
        installer.changed()
    }

    func delete(_ item: ContentItem, model: LauncherModel) {
        let content = target.content
        model.alert = LauncherAlert(
            title: "Delete " + item.name + "?",
            message: item.kind == .world ? "The world and everything built in it are gone for good."
                                         : "It is removed from this installation.",
            symbol: "trash.fill", actions: [
                .init(title: "Delete", destructive: true) {
                    Task {
                        do {
                            try await Task.detached { try content.delete(item) }.value
                        } catch {
                            model.fail("Couldn’t delete it", error: error)
                        }
                        JavaContentInstaller.shared.changed()
                    }
                },
                .init(title: "Cancel"),
            ])
    }

    func detail(_ item: ContentItem) -> String {
        [item.version, LauncherFormat.bytes(item.bytes), installer.source(of: item)?.source.title ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func notes(_ item: ContentItem) -> [String] {
        [item.waiting ? "Set aside while Crystall Metal draws. It comes back with another renderer." : nil, item.warning]
            .compactMap { $0 }
    }

    func addRequest(_ kind: ContentKind, world: String?, model: LauncherModel) -> LauncherImport {
        // .mods, so several files can be picked at once; only Horizon's jars are converted
        .mods(profile, world: world) { url in try await add(url, world: world, model: model) }
    }

    /// A file from Files: its kind is read from what is in it.
    private func add(_ url: URL, world: String?, model: LauncherModel) async throws {
        let target = target
        let hasModLoader = hasModLoader
        let (minecraft, loader) = (profile.version, profile.loader ?? "")
        let result = try await Task.detached(priority: .userInitiated) { () -> (String, String?)? in
            try Files.reading(url) { source -> (String, String?)? in
                let content = target.content
                let kind: ContentKind
                switch try JavaContent.classify(source) {
                case .modpack:
                    return nil
                case .world:
                    let folder = try content.installWorld(source, name: source.deletingPathExtension().lastPathComponent)
                    return (folder, nil)
                case .mod:
                    guard hasModLoader else {
                        throw BlockintouchError.message("Mods need a mod loader. Add one in this installation’s settings first.")
                    }
                    kind = .mod
                case .resourcePack: kind = .resourcePack
                case .shaderPack: kind = .shaderPack
                case .dataPack:
                    guard world != nil else {
                        throw BlockintouchError.message("That’s a data pack. Choose Data Packs and a world, then add it.")
                    }
                    kind = .dataPack
                }
                try Files.requireSpace(Files.size(source))
                let staging = FileManager.default.temporaryDirectory.appendingPathComponent("add-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: staging) }
                try FileManager.default.copyItem(at: source, to: staging)
                let name = Files.safeName(source.lastPathComponent)
                var warning: String?
                var replacing = content.items(kind, world: world).filter { !$0.waiting && JavaContent.fileName($0.url) == name }
                if kind == .mod {
                    var jar = ModJar.read(staging, deep: true)
                    jar.fileName = name
                    let ids = Set(jar.ids)
                    replacing += content.items(.mod).filter { !$0.waiting && !ids.isDisjoint(with: $0.modIDs) && JavaContent.fileName($0.url) != name }
                    warning = ModCheck.report([jar], minecraft: minecraft, loader: loader).problems.first?.reason
                }
                try content.place(staging, as: name, kind: kind, world: kind == .dataPack ? world : nil, enabled: true,
                                  replacing: replacing)
                return (name, warning.map { "It \($0)." })
            }
        }.value
        guard let result else {
            try await model.importPack(url)
            return
        }
        model.inbox.post(result.1 == nil ? .success : .warning, "Added " + result.0, result.1 ?? profile.name)
        installer.changed()
    }
}
