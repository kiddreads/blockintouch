// Picking a version on the Versions page: it becomes (or selects) an installation.

import Foundation

extension LauncherModel {
    /// The installation that already plays this version this way.
    func installation(_ engine: EngineKind, _ version: String) -> GameProfile? {
        profiles(for: engine.edition).first { $0.engine == engine && $0.version == version }
    }

    /// Selects the installation for a version, making one when there is none.
    @discardableResult
    func useVersion(_ engine: EngineKind, _ version: String, name: String, icon: String) -> GameProfile {
        if let existing = installation(engine, version) {
            select(existing)
            return existing
        }
        let profile = GameProfile(name: name, engine: engine, version: version, icon: icon)
        save(profile, isNew: true)
        return profile
    }

    func playVersion(_ profile: GameProfile) {
        select(profile)
        page = .play
        play(profile)
    }

    /// A Java version was chosen: it gets an installation, and the offer to play it.
    func chooseJava(_ version: String, with engine: EngineKind) {
        let prefix = engine == .geode ? "Minecraft " : engine == .flame ? "Flame " : "Classic Java "
        let profile = useVersion(engine, version, name: prefix + version, icon: LauncherArt.grassBlock)
        alert = LauncherAlert(title: "Minecraft " + version,
                              message: engine == .flame
                                  ? "Play opens Flame and starts \(version). Install it in Flame first; Flame downloads it."
                                  : engine == .geode || EmbeddedJava.active
                                  ? "Play downloads \(version) from Mojang and runs it right here. It needs JIT."
                                  : "Play opens Amethyst. Choose \(version) there; Amethyst downloads it. It needs JIT.",
                              symbol: "play.circle.fill", actions: [
            .init(title: "Play now") { [weak self] in self?.playVersion(profile) },
            .init(title: "Later")
        ])
    }
}
