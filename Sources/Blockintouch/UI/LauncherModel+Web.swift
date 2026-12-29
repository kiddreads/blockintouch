// Java (Web) in the launcher: imported clients, installations and their saves.

import Foundation

extension LauncherModel {
    func prewarmWeb(_ profile: GameProfile) {
        // only once a client is there to run
        guard profile.engine == .web, launch == nil, webBuilds.build(profile.version) != nil else { return }
        WebEngine.prewarm(profile)
    }

    /// A client was imported: tell the player, and make the first installation for it.
    func imported(_ build: WebBuild) {
        inbox.post(.success, "Web client imported", build.name + " · " + build.versionText)
        if !profiles(for: .java).contains(where: { $0.engine == .web }) {
            save(GameProfile(name: "Java (Web)", engine: .web, version: build.id, icon: LauncherArt.grassBlock), isNew: true)
        }
    }

    /// The installation for a client, made when there is none.
    func useWebBuild(_ build: WebBuild) -> GameProfile {
        useVersion(.web, build.id, name: build.name, icon: LauncherArt.grassBlock)
    }

    func confirmDeleteWebBuild(_ build: WebBuild) {
        let users = profiles(for: .java).filter { $0.engine == .web && $0.version == build.id }
        alert = LauncherAlert(title: "Delete " + build.name + "?",
                              message: "The imported client is removed from Blockintouch. Worlds stay."
                                  + (users.isEmpty ? "" : " Installations using it need another client."),
                              symbol: "trash.fill", actions: [
            .init(title: "Delete client", destructive: true) { [weak self] in
                guard let self else { return }
                do {
                    try webBuilds.delete(build)
                } catch {
                    fail("Couldn’t delete the client", error.localizedDescription)
                }
                revision += 1
            },
            .init(title: "Cancel")
        ])
    }

    /// Web worlds live in the browser engine's storage, so "keeping" them means a save file in Files.
    func confirmDeleteWeb(_ profile: GameProfile) {
        alert = LauncherAlert(title: "Delete " + profile.name + "?",
                              message: "Its worlds and game settings are kept in the game itself. Keep a copy in Files, or delete them for good.",
                              symbol: "trash.fill", actions: [
            .init(title: "Delete, keep a copy", destructive: true) { [weak self] in self?.deleteWeb(profile, backUp: true) },
            .init(title: "Delete with worlds", destructive: true) { [weak self] in self?.deleteWeb(profile, backUp: false) },
            .init(title: "Cancel")
        ])
    }

    private func deleteWeb(_ profile: GameProfile, backUp: Bool) {
        guard working == nil, launch == nil else { return }
        working = TaskProgress(title: backUp ? "Keeping a copy" : "Deleting", detail: profile.name)
        Task {
            if backUp {
                do {
                    try await WebSaves.backUp(profile)
                } catch {
                    working = nil
                    return fail("Nothing was deleted", "The copy of the saves couldn’t be made. " + error.localizedDescription)
                }
            }
            delete(profile, deleteFiles: true)
            do {
                try await WebSaves.delete(profile.id)
            } catch {
                fail("Couldn’t delete the saves", error.localizedDescription)
            }
            working = nil
            revision += 1
        }
    }

    func copyWebSaves(from source: GameProfile, to copy: GameProfile) async {
        do {
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".btsave")
            let file = try await WebSaves.export(source, to: scratch)
            defer { try? FileManager.default.removeItem(at: file) }
            _ = try await WebSaves.restore(copy, from: file)
            inbox.post(.success, "Installation duplicated", copy.name)
        } catch {
            inbox.post(.warning, "Duplicated without worlds", error.localizedDescription)
        }
    }
}
