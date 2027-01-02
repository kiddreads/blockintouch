// A modpack becomes a new installation: fetch the pack, ask which engine when both can play it,
// fill a hidden folder, and only when all of it is there make the installation. A failed or
// cancelled install leaves nothing behind.

import Foundation

@MainActor
enum PackInstaller {
    enum Source {
        /// A project from Browse, narrowed to a Minecraft version and loader when given.
        case online(ContentHit, gameVersion: String?, loader: String?)
        /// A copy of the player's file, in the temporary folder; removed when done.
        case file(URL)
    }

    static let jobID = "modpack"
    static var busy: Bool { ContentJobs.shared.contains(jobID) }

    private static var instances: URL { AppPaths.documents.appendingPathComponent("Instances", isDirectory: true) }
    private static let stagingPrefix = ".pack-"

    /// Folders of installs that iOS ended halfway. At app start, when nothing is installing.
    static func removeLeftovers() {
        guard !busy else { return }
        let folder = instances
        Task.detached(priority: .utility) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasPrefix(stagingPrefix) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    static func install(_ source: Source, model: LauncherModel) {
        guard !busy else {
            model.inbox.post(.info, "One moment", "Another modpack is still installing.")
            if case .file(let url) = source { try? FileManager.default.removeItem(at: url) }
            return
        }
        let name = if case .online(let hit, _, _) = source { hit.title } else { "modpack" }
        model.setAwake(true)
        ContentJobs.shared.start(jobID, title: "Installing " + name) { report in
            defer { if model.launch == nil { model.setAwake(false) } }
            var pack: URL?
            do {
                let file: URL
                switch source {
                case .file(let url): file = url
                case .online(let hit, let gameVersion, let loader):
                    file = try await download(hit, gameVersion: gameVersion, loader: loader, report: report)
                }
                pack = file
                let plan = try await Task.detached(priority: .userInitiated) { try PackBuilder.read(file) }.value
                if !plan.curseFiles.isEmpty { _ = try CurseForgeKey.client() }
                let engines = await engines(for: plan, model: model)
                if engines.count > 1 {
                    pack = nil // kept until the player chooses
                    choose(engines, for: plan, pack: file, model: model)
                    return
                }
                try await build(plan, pack: file, engine: engines.first ?? .geode, model: model, report: report)
            } catch {
                model.contentFailed("Couldn’t install the modpack", error,
                                    hint: "Download each from its page, put it in Blockintouch’s Import folder, then install the pack again.")
            }
            if let pack { try? FileManager.default.removeItem(at: pack) }
        }
    }

    private static func download(_ hit: ContentHit, gameVersion: String?, loader: String?,
                                 report: ContentJobs.Report) async throws -> URL {
        let title = "Installing " + hit.title
        report(TaskProgress(title: title, detail: "Finding the pack"))
        let release: ContentRelease?
        if hit.source == .curseforge {
            release = ContentRules.best(try await CurseForgeKey.client().files(hit.projectID, gameVersion: gameVersion,
                                                                              loader: loader))
        } else {
            release = ContentRules.best(try await Modrinth.versions(hit.projectID, loaders: ContentRules.modLoaders(loader),
                                                                    gameVersions: gameVersion.map { [$0] } ?? []))
        }
        guard let release else {
            throw BlockintouchError.message("\(hit.title) has no version for " + (gameVersion.map { "Minecraft " + $0 } ?? "this app") + ".")
        }
        guard release.url != nil else { throw ContentBlocked(files: [.init(name: hit.title, page: hit.pageURL)]) }
        report(TaskProgress(title: title, detail: "Downloading the pack · " + LauncherFormat.bytes(release.size)))
        return try await ContentWeb.download(release)
    }

    private static func engines(for plan: PackPlan, model: LauncherModel) async -> [EngineKind] {
        if model.catalog.versions.isEmpty { await model.catalog.refresh() }
        let classic = model.catalog.versions.contains { $0.id == JavaCatalog.newestClassic }
            ? model.catalog.classicVersions.map(\.id) : []
        return ContentRules.packEngines(minecraft: plan.minecraft, loader: plan.loader,
                                        newestClassic: JavaCatalog.newestClassic, classic: classic,
                                        geodeAvailable: EmbeddedGeode.included, classicAvailable: EmbeddedJava.active)
    }

    private static func choose(_ engines: [EngineKind], for plan: PackPlan, pack: URL, model: LauncherModel) {
        let loader = plan.loader.map { " with " + GeodeLoaders.title($0) } ?? ""
        var actions = engines.reversed().map { engine in
            LauncherAlert.Action(title: "Use " + engine.title) { [weak model] in
                guard let model else { return }
                resume(plan, pack: pack, engine: engine, model: model)
            }
        }
        actions.append(.init(title: "Cancel") { try? FileManager.default.removeItem(at: pack) })
        model.alert = LauncherAlert(title: "Which engine should play it?",
                                    message: "\(plan.name) is for Minecraft \(plan.minecraft)\(loader). Geode and Classic Java can both play it; you can change this later.",
                                    symbol: "square.stack.3d.up.fill", actions: actions)
    }

    private static func resume(_ plan: PackPlan, pack: URL, engine: EngineKind, model: LauncherModel) {
        guard !busy, Files.exists(pack) else {
            model.inbox.post(.info, "Install it again", "That modpack is no longer waiting.")
            return
        }
        model.setAwake(true)
        ContentJobs.shared.start(jobID, title: "Installing " + plan.name) { report in
            defer {
                try? FileManager.default.removeItem(at: pack)
                if model.launch == nil { model.setAwake(false) }
            }
            do {
                try await build(plan, pack: pack, engine: engine, model: model, report: report)
            } catch {
                model.contentFailed("Couldn’t install the modpack", error,
                                    hint: "Download each from its page, put it in Blockintouch’s Import folder, then install the pack again.")
            }
        }
    }

    private static func build(_ plan: PackPlan, pack: URL, engine: EngineKind, model: LauncherModel,
                              report: @escaping ContentJobs.Report) async throws {
        let id = UUID()
        let staging = instances.appendingPathComponent(stagingPrefix + id.uuidString, isDirectory: true)
        var profile = GameProfile(id: id, name: unusedName(plan.name, model: model), engine: engine, version: plan.minecraft)
        profile.loader = plan.loader
        profile.icon = LauncherArt.grassBlock
        if plan.loader != nil { profile.options["loaderVersion"] = plan.loaderVersion }
        let curse = plan.curseFiles.isEmpty ? nil : try CurseForgeKey.client()
        let found = [AppPaths.inbox]
        let destination = AppPaths.instance(profile)
        let work = Task.detached(priority: .userInitiated) { () -> [String] in
            var moved = false
            defer { if !moved { try? FileManager.default.removeItem(at: staging) } }
            let notes = try await PackBuilder.build(plan, pack: pack, into: staging, curse: curse, found: found, progress: report)
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: staging, to: destination)
            moved = true
            return notes
        }
        let notes = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        model.save(profile, isNew: true)
        JavaContentInstaller.shared.changed()
        if !notes.isEmpty { model.inbox.post(.warning, profile.name, notes.joined(separator: " ")) }
    }

    private static func unusedName(_ name: String, model: LauncherModel) -> String {
        let base = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        let clean = base.isEmpty ? "Modpack" : base
        let taken = Set(model.profiles.map(\.name))
        var candidate = clean
        var number = 2
        while taken.contains(candidate) {
            candidate = "\(clean) \(number)"
            number += 1
        }
        return candidate
    }
}
