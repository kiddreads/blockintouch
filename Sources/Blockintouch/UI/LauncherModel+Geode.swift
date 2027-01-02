// Geode's part of the launcher (the offer to use it where Classic Java can't), and what the Java
// engines' loader installers left behind.

import Foundation

extension LauncherModel {
    /// Classic Java can't start this version: the same installation in Geode, one tap away.
    func offerGeode(_ profile: GameProfile, _ needs: ClassicDownloader.NeedsGeode) {
        log.append("Classic Java can’t run Minecraft " + needs.version)
        alert = LauncherAlert(title: "Play it with Geode?", message: needs.localizedDescription,
                              symbol: "diamond.fill", actions: [
            .init(title: "Play with Geode") { [weak self] in
                guard let self, var changed = profiles.first(where: { $0.id == profile.id }) else { return }
                changed.engine = .geode
                save(changed, isNew: false)
                play(changed)
            },
            .init(title: "Not now")
        ])
    }

    /// Crystall Metal can't run next to mods that change OpenGL drawing: say which wait, then play.
    func askToSetAside(_ files: [String], for profile: GameProfile) {
        let must = GeodeRenderer.metalOnly(profile.version)
        alert = LauncherAlert(
            title: files.count == 1 ? "One mod has to wait" : "\(files.count) mods have to wait",
            message: (must ? "On iPhone and iPad only Crystall Metal can draw Minecraft \(profile.version). "
                      : GeodeShader.renderer(profile) != (profile.options[GeodeRenderer.option] ?? "") ? "The Geode shader needs Crystall Metal. "
                      : "Crystall Metal is this installation’s renderer. ")
                + "These mods can’t run with it, so Geode sets them aside:\n\n" + files.joined(separator: "\n")
                + "\n\nNothing is deleted. They wait in mods/crystall-metal-off and come back when you play with another renderer."
                + (must ? " Shader packs don’t work with 26.4 yet." : ""),
            symbol: "puzzlepiece.extension.fill", actions: [
                .init(title: "Set aside and play") { [weak self] in
                    GeodeEngine.agreed[profile.id] = Set(files)
                    self?.play(profile)
                },
                .init(title: "Change renderer") { [weak self] in self?.sheet = .editor(profile, profile.engine) },
                .init(title: "Cancel")
            ])
    }

    /// At start: whether the Forge or NeoForge installer that closed Blockintouch did its work.
    func reportLoaderInstall() {
        guard let pending = JavaLoaders.takePending() else { return }
        let name = JavaLoaders.title(pending.loader)
        let geode = pending.engine == .geode
        let store = geode ? EmbeddedGeode.gameStore : EmbeddedJava.gameStore
        let done = JavaLoaders.installed(pending.loader, version: pending.version, minecraft: pending.minecraft, in: store) != nil
        log.append(name + (done ? " is installed for " : " wasn’t installed for ") + pending.name)
        if done {
            inbox.post(.success, name + " is installed", "Press Play on \(pending.name).")
        } else {
            inbox.post(.warning, name + " wasn’t installed",
                       "The installer didn’t finish. Press Play on \(pending.name) to try again; the details are in "
                           + (geode ? "Geode" : "Java") + "/latestlog.txt.")
        }
    }

    /// Opens one of Crystall's own pages. It loads the engine, so Classic Java then needs a restart.
    func openGeode(_ page: EmbeddedGeode.Page?) {
        guard launch == nil else { return }
        do {
            if let page { try EmbeddedGeode.open(page) } else { try EmbeddedGeode.openLauncher() }
        } catch {
            fail("Geode couldn’t open", error.localizedDescription)
        }
    }
}
