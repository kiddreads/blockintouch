// The launcher's part of mods and packs: a pack file from Files, download errors, and the check
// before Play that the installation's mods are made for it.

import SwiftUI
import UIKit

extension LauncherModel {
    /// A .mrpack or CurseForge modpack zip the player picked: copied first, as the picker's access
    /// to it ends with the import.
    func importPack(_ url: URL) async throws {
        let copy = try await Task.detached(priority: .userInitiated) {
            try Files.reading(url) { source in
                try Files.requireSpace(Files.size(source))
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent("pack-\(UUID().uuidString).zip")
                try FileManager.default.copyItem(at: source, to: copy)
                return copy
            }
        }.value
        PackInstaller.install(.file(copy), model: self)
    }

    func requestPackFile() {
        requestImport(.custom { [weak self] url in try await self?.importPack(url) })
    }

    /// `hint` says what to do about files that only their own site hands out.
    func contentFailed(_ title: String, _ error: Error, hint: String) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            log.append("Download cancelled.")
            return
        }
        guard let blocked = error as? ContentBlocked else {
            fail(title, error.localizedDescription)
            return
        }
        log.append(title + ": " + blocked.files.map(\.name).joined(separator: ", "))
        let pages = blocked.files.compactMap(\.page)
        var actions: [LauncherAlert.Action] = []
        if let first = pages.first {
            actions.append(.init(title: pages.count == 1 ? "Open its page" : "Open the first page") {
                UIApplication.shared.open(first)
            })
        }
        if pages.count > 1 {
            actions.append(.init(title: "Copy all links") {
                UIPasteboard.general.string = pages.map(\.absoluteString).joined(separator: "\n")
            })
        }
        actions.append(.init(title: "Close"))
        alert = LauncherAlert(title: title, message: blocked.localizedDescription + "\n\n" + hint,
                              symbol: "hand.raised.fill", actions: actions)
    }

    // MARK: Before Play

    /// Files the player chose to play with although they don't fit, per installation, until the app closes.
    private static var playAnyway: [UUID: Set<String>] = [:]

    typealias ModMismatch = (report: ModReport, fixes: [JavaContentInstaller.Fix])

    static func fittingJob(_ profile: GameProfile) -> String { "fit|" + profile.id.uuidString }

    /// The installation's mods that need another Minecraft version or loader; nil when all is well.
    func modsThatDontFit(_ profile: GameProfile) async -> ModMismatch? {
        guard profile.engine == .geode || profile.engine == .amethyst && EmbeddedJava.active else { return nil }
        let releases = catalog.versions.filter { $0.type == "release" }.map(\.id)
        let target = JavaContentInstaller.Target(instance: AppPaths.instance(profile), minecraft: profile.version,
                                                 loader: profile.loader)
        let found = await JavaContentInstaller.shared.modsThatDontFit(target, releases: releases)
        let files = Set(found.report.problems.map(\.fileName))
        return files.isEmpty || files.isSubset(of: Self.playAnyway[profile.id] ?? []) ? nil : found
    }

    func askAboutMods(_ mismatch: ModMismatch, for profile: GameProfile, jit: JITRoute) {
        let (report, fixes) = mismatch
        let count = report.problems.count
        let loader = GeodeLoaders.title(profile.loader ?? "")
        let fixable = Set(fixes.map(\.fileName))
        var message = "This installation plays Minecraft \(profile.version) with \(loader). "
            + (count == 1 ? "This mod is for something else:" : "These mods are for something else:") + "\n\n"
            + report.problems.map { $0.name + ": " + $0.reason }.joined(separator: "\n")
        if let suggestion = report.suggestion {
            message += "\n\n" + (count == 1 ? "It is" : "Most of them are") + " made for Minecraft \(suggestion)."
        }
        if !fixes.isEmpty {
            message += "\n\nThere is a \(profile.version) version of "
                + (fixable.count == count && count > 1 ? "all of them." : fixes.map(\.name).joined(separator: ", ") + ".")
        }
        log.append("\(count) mods don’t fit " + profile.name)
        let files = report.problems.map(\.fileName)
        var actions: [LauncherAlert.Action] = []
        if !fixes.isEmpty {
            actions.append(.init(title: fixes.count == 1 ? "Get the \(profile.version) version"
                                                        : "Get the \(profile.version) versions") { [weak self] in
                self?.getFittingMods(fixes, for: profile, thenPlay: jit)
            })
        }
        actions += [
            .init(title: count == 1 ? "Turn it off and play" : "Turn those mods off and play") { [weak self] in
                self?.turnOffMods(files, for: profile, thenPlay: jit)
            },
            .init(title: "Play anyway") { [weak self] in
                Self.playAnyway[profile.id] = Set(files)
                self?.play(profile, jit: jit)
            },
            .init(title: "Cancel"),
        ]
        alert = LauncherAlert(title: count == 1 ? "One mod doesn’t fit" : "\(count) mods don’t fit",
                              message: message, symbol: "puzzlepiece.extension.fill", actions: actions)
    }

    /// Puts the matching build of each mod in its place, then plays; what is still wrong is asked about again.
    private func getFittingMods(_ fixes: [JavaContentInstaller.Fix], for profile: GameProfile, thenPlay jit: JITRoute) {
        let target = JavaContentInstaller.Target(instance: AppPaths.instance(profile), minecraft: profile.version,
                                                 loader: profile.loader)
        ContentJobs.shared.start(Self.fittingJob(profile), title: "Getting Minecraft \(profile.version) versions") { report in
            do {
                for fix in fixes {
                    try Task.checkCancellation()
                    _ = try await JavaContentInstaller.shared.install(fix.source, projectID: fix.projectID, title: fix.name,
                                                                      kind: .mod, world: nil, target: target,
                                                                      release: fix.release, report: report)
                }
            } catch {
                self.revision += 1
                self.contentFailed("Couldn’t get that version", error,
                                   hint: "Download it from its page in the browser, then add it with Add File.")
                return
            }
            self.revision += 1
            // ContentJobs drops the job once this returns, and Play waits for it
            Task { @MainActor in self.play(profile, jit: jit) }
        }
    }

    private func turnOffMods(_ files: [String], for profile: GameProfile, thenPlay jit: JITRoute) {
        let content = JavaContent(instance: AppPaths.instance(profile))
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    let folder = content.folder(.mod)
                    for file in files {
                        let from = folder.appendingPathComponent(file)
                        let to = Files.unused(file + JavaContent.disabledSuffix, in: folder)
                        try FileManager.default.moveItem(at: from, to: to)
                    }
                }.value
                JavaContentInstaller.shared.changed()
                revision += 1
                play(profile, jit: jit)
            } catch {
                fail("Couldn’t turn the mods off", error.localizedDescription)
            }
        }
    }
}
