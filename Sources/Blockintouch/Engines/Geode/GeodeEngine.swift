import Foundation

/// Minecraft Java through Geode (EmbeddedGeode): every version including 26.x, Fabric, Quilt, Forge,
/// NeoForge and OptiFine, drawn with Metal where it can be. Blockintouch brings the account, the installation
/// and the files; Crystall's own code does the rest.
@MainActor
final class GeodeEngine: GameEngine {
    let kind: EngineKind = .geode
    private let accounts: AccountService

    init(accounts: AccountService) { self.accounts = accounts }

    /// Crystall Metal will set mods aside, and the player hasn't said yes yet. Thrown before
    /// anything is downloaded or moved.
    struct SetsModsAside: Error { var files: [String] }

    /// Mods the player agreed to set aside, per installation, until Blockintouch closes.
    static var agreed: [UUID: Set<String>] = [:]

    func readiness(for profile: GameProfile) -> EngineReadiness {
        guard EmbeddedGeode.included else {
            return .unavailable("This build of Blockintouch doesn’t include Geode. Update Blockintouch.")
        }
        return profile.version.isEmpty ? .needsSetup("Choose a Minecraft version for this installation.") : .ready
    }

    func launch(_ profile: GameProfile, session: GameSession?, progress: @escaping (TaskProgress) -> Void) async throws {
        guard let session, let account = accounts.account(for: profile) else {
            throw BlockintouchError.message("Sign in with the Microsoft account that owns Minecraft: Java Edition to play.")
        }
        JavaLoaders.installing = false
        progress(TaskProgress(title: "Starting Geode", detail: profile.name))
        try EmbeddedGeode.start()
        try EmbeddedGeode.setAccount(account, session: session)

        let store = EmbeddedGeode.gameStore
        if let loader = profile.loader, !loader.isEmpty {
            progress(TaskProgress(title: "Installing \(JavaLoaders.title(loader))", detail: "for Minecraft \(profile.version)"))
        }
        guard let versionID = try await JavaLoaders.ready(
            profile, in: store,
            selectVanilla: { try EmbeddedGeode.select(profile, versionID: profile.version) },
            runInstaller: { jar, java in
                JITService.shared.prepareJavaLaunch()
                try EmbeddedGeode.runInstaller(jar, java: java)
            }) else { return }
        try EmbeddedGeode.select(profile, versionID: versionID)

        let aside = try EmbeddedGeode.chooseRenderer(minecraft: profile.version, loader: profile.loader)
        if !aside.isEmpty {
            guard Set(aside).isSubset(of: Self.agreed[profile.id] ?? []) else { throw SetsModsAside(files: aside) }
            Log.notice(.engines, "Set aside for Crystall Metal: " + aside.joined(separator: ", "))
        }
        GeodeShader.apply(profile, source: URL(fileURLWithPath: EmbeddedGeode.folder).appendingPathComponent(GeodeShader.pack))

        let title = "Downloading Minecraft \(profile.version)"
        progress(TaskProgress(title: title, detail: "Mojang's files", fraction: 0))
        let version = versionID
        try await ClassicDownloads.run(version, listener: { progress($0) }) { send in
            // fast, and resumable; then Crystall checks every file and reads the version
            let manifest = try await ClassicDownloader(store: store).prepare(versionID: version, for: .geode) { fraction, text in
                send(TaskProgress(title: title, detail: text, fraction: fraction))
            }
            try Task.checkCancellation()
            try await EmbeddedGeode.download(versionID: version, manifest: manifest) { fraction, text in
                send(TaskProgress(title: title, detail: text.isEmpty ? "Checking the files" : text,
                                  fraction: min(1, max(0, fraction))))
            }
        }
        try Task.checkCancellation()

        guard !JITService.wants(profile) || EmbeddedGeode.jitEnabled else {
            throw BlockintouchError.message("JIT turned off before Java could start. Press Play again.")
        }
        SwordBlock.prepare(versionID: versionID, store: store, libs: EmbeddedGeode.folder + "/libs")
        progress(TaskProgress(title: "Starting Minecraft \(profile.version)", detail: "Geode takes over the screen"))
        Log.notice(.engines, "Geode (Crystall \(EmbeddedGeode.coreVersion ?? "?")): launching \(versionID), renderer "
                   + (GeodeShader.renderer(profile).isEmpty ? "automatic" : GeodeShader.renderer(profile)))
        JavaTouch.prepare(engine: "Geode", home: EmbeddedGeode.home, instance: AppPaths.instance(profile))
        JITService.shared.prepareJavaLaunch()
        ClassicSession.begin(profile: profile, version: versionID, jit: JITService.shared.state)
        Self.quickPlay(profile)
        do {
            try EmbeddedGeode.launch()
        } catch {
            Self.quickPlay(QuickPlay.stripped(profile))
            ClassicSession.cancel()
            throw error
        }
    }

    /// Crystall's Java side opens the world or joins the server named in these. They outlast a
    /// launch, so they are cleared when nothing was picked.
    private static func quickPlay(_ profile: GameProfile) {
        for (name, key) in [("CRYSTALL_QUICKPLAY", QuickPlay.worldKey), ("CRYSTALL_QUICKPLAY_SERVER", QuickPlay.serverKey)] {
            if let value = profile.options[key] { setenv(name, value, 1) } else { unsetenv(name) }
        }
    }
}
