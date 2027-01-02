// Java .jar mods: converted into a Horizon installation, or put unchanged into a Geode or Classic Java one.

import Foundation

extension LauncherImport {
    /// The Horizon installation (and world) a .jar picked for this request is converted into.
    var jarTarget: (profile: GameProfile, world: String?)? {
        switch self {
        case .content(let profile) where profile.engine == .horizon: (profile, nil)
        case .mods(let profile, let world, _) where profile.engine == .horizon: (profile, world)
        default: nil
        }
    }

    /// Mods and packs can be picked several at once.
    var takesSeveral: Bool {
        switch self {
        case .content, .mods: true
        default: false
        }
    }
}

extension LauncherModel {
    func convertJars(_ urls: [URL], into profile: GameProfile, world: String?,
                     progress: @escaping (TaskProgress) -> Void) async -> JarBatch {
        let content = HorizonContent(instance: AppPaths.instance(profile))
        let resources = AppPaths.horizonResources.appendingPathComponent(profile.version, isDirectory: true)
        let work = AppPaths.support.appendingPathComponent("JarConvert", isDirectory: true)
        let relay = ProgressRelay(progress)
        let batch = await Task.detached(priority: .userInitiated) {
            // The copies of the last conversion's jars go now.
            try? FileManager.default.removeItem(at: work)
            return JarImport.run(urls, content: content, world: world, vanillaItems: JarImport.vanillaItems(resources: resources),
                                 work: work.appendingPathComponent(UUID().uuidString, isDirectory: true)) { name, fraction in
                relay.send("Converting", name, fraction)
            }
        }.value
        ContentInstaller.shared.changed()
        for report in batch.reports {
            log.append("Converted " + report.fileName + ": " + report.verdict
                       + (report.converted.isEmpty ? "" : " (" + report.converted.joined(separator: ", ") + ")"))
        }
        return batch
    }

    /// Into the engine's installation of the same Minecraft and loader, made if there is none.
    func playUnchanged(_ report: JarReport, among batch: [JarReport], with engine: EngineKind) {
        guard let loader = report.loader(for: engine), let version = report.minecraft else { return }
        let existing = profiles(for: .java).first { $0.engine == engine && $0.version == version && $0.loader == loader.rawValue }
        let profile = existing ?? GameProfile(name: loader.title + " " + version, engine: engine, version: version,
                                              loader: loader.rawValue, icon: LauncherArt.grassBlock)
        do {
            let mods = AppPaths.ensure(AppPaths.instance(profile).appendingPathComponent("mods", isDirectory: true))
            for jar in report.classicJars(in: batch, for: engine) {
                let target = mods.appendingPathComponent(jar.lastPathComponent)
                if Files.exists(target) { try FileManager.default.removeItem(at: target) }
                try FileManager.default.copyItem(at: jar, to: target)
            }
        } catch {
            fail("Couldn’t add it to " + engine.title, error.localizedDescription)
            return
        }
        if existing == nil {
            save(profile, isNew: true)
        } else {
            select(profile)
            inbox.post(.success, "Added to " + profile.name, report.name)
        }
        sheet = nil
        page = .play
        revision += 1
    }
}
