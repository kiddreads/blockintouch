import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// The classic JVM path (PojavLauncher lineage, through Amethyst-iOS).
///
/// With the embedded engine on (EmbeddedJava.active) the game runs inside Blockintouch:
/// ClassicDownloader fetches the version from Mojang, JavaLoaders adds the mod loader, then
/// Amethyst's game view starts the bundled JVM. That needs JIT: LauncherModel
/// doesn't start this engine without it.
/// Otherwise this hands off to an installed Amethyst app (`amethyst://` only opens it).
@MainActor
final class AmethystEngine: GameEngine {
    let kind: EngineKind = .amethyst
    private var installed: Bool { DeviceCapabilities.canOpen(scheme: "amethyst") }

    init() {}

    func readiness(for profile: GameProfile) -> EngineReadiness {
        if EmbeddedJava.active {
            return profile.version.isEmpty ? .needsSetup("Choose a Minecraft version for this installation.") : .ready
        }
        return installed ? .ready : .needsSetup(
            "Classic Java needs a Java runtime and JIT. Turn on Blockintouch's built-in Java "
            + "in Classic Java setup, or install Amethyst (with SideStore).")
    }

    func launch(_ profile: GameProfile, session: GameSession?, progress: @escaping (TaskProgress) -> Void) async throws {
        if EmbeddedJava.active {
            try await launchEmbedded(profile, session: session, progress: progress)
            return
        }
        guard installed, let url = URL(string: "amethyst://") else {
            throw BlockintouchError.message("Install Amethyst, or turn on Blockintouch's built-in Java in Classic Java setup.")
        }
        progress(TaskProgress(title: "Opening Amethyst", detail: "Choose \(profile.version) there and press Play"))
        #if canImport(UIKit)
        guard await UIApplication.shared.open(url) else {
            throw BlockintouchError.message("Amethyst didn't open. Open it from the Home Screen.")
        }
        #else
        _ = url
        throw BlockintouchError.message("Amethyst is only available on iPad and iPhone.")
        #endif
    }

    // MARK: Embedded

    /// Forge and NeoForge 1.20+ open a loading window of their own before Minecraft's, which can't
    /// exist here and leaves the game hanging. Crystall does the same for Geode. (Forge 1.17 to 1.19
    /// take a Java flag, which Amethyst already passes.)
    private static func disableForgeEarlyWindow(_ profile: GameProfile) {
        let folder = AppPaths.instance(profile).appendingPathComponent("config", isDirectory: true)
        let file = folder.appendingPathComponent("fml.toml")
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if let line = text.firstMatch(of: #/(?m)^([ \t]*earlyWindowControl[ \t]*=[ \t]*)\S+/#) {
            text.replaceSubrange(line.range, with: line.1 + "false")
        } else {
            text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + "earlyWindowControl = false\n"
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            Log.notice(.engines, "Couldn’t turn Forge’s early window off: \(error.localizedDescription)")
        }
    }

    private func launchEmbedded(_ profile: GameProfile, session: GameSession?, progress: @escaping (TaskProgress) -> Void) async throws {
        guard let session else {
            throw BlockintouchError.message("Sign in with the Microsoft account that owns Minecraft: Java Edition to play.")
        }
        JavaLoaders.installing = false
        progress(TaskProgress(title: "Starting Java", detail: profile.name))
        // before a loader is installed for a version that can't be started
        let loader = profile.loader ?? ""
        if !loader.isEmpty && profile.version.wholeMatch(of: #/[0-9]+(\.[0-9]+)+/#) != nil
            && JavaLoaders.isBefore(JavaCatalog.newestClassic, profile.version) {
            throw ClassicDownloader.NeedsGeode(version: profile.version)
        }
        try EmbeddedJava.start()
        try EmbeddedJava.setAccount(session)

        progress(TaskProgress(title: "Checking Mojang's versions", detail: profile.version))
        if !loader.isEmpty {
            progress(TaskProgress(title: "Installing \(JavaLoaders.title(loader))", detail: "for Minecraft \(profile.version)"))
        }
        guard let versionID = try await JavaLoaders.ready(
            profile, in: EmbeddedJava.gameStore,
            selectVanilla: { try EmbeddedJava.select(profile, versionID: profile.version) },
            runInstaller: { jar, java in
                guard EmbeddedJava.jitEnabled else {
                    throw BlockintouchError.message("JIT turned off before the installer could start. Press Play again.")
                }
                JITService.shared.prepareJavaLaunch()
                try EmbeddedJava.runInstaller(jar, java: java)
            }) else { return }
        try EmbeddedJava.select(profile, versionID: versionID)
        if loader == "forge" || loader == "neoforge" { Self.disableForgeEarlyWindow(profile) }

        let title = "Downloading Minecraft \(profile.version)"
        progress(TaskProgress(title: title, detail: "Mojang's files", fraction: 0))
        let version = versionID
        try await ClassicDownloads.run(version, listener: { progress($0) }) { send in
            let manifest = try await ClassicDownloader(store: EmbeddedJava.gameStore).prepare(versionID: version) { fraction, text in
                send(TaskProgress(title: title, detail: text, fraction: fraction))
            }
            try Task.checkCancellation()
            // Amethyst's pass finds the files there, checks them and reads the version.
            try await EmbeddedJava.download(versionID: version, manifest: manifest) { fraction, text in
                send(TaskProgress(title: title, detail: text.isEmpty ? "Checking the files" : text,
                                  fraction: min(1, max(0, fraction))))
            }
        }
        try Task.checkCancellation()

        guard EmbeddedJava.jitEnabled else {
            throw BlockintouchError.message("JIT turned off before Java could start. Press Play again.")
        }
        SwordBlock.prepare(versionID: versionID, store: EmbeddedJava.gameStore, libs: Bundle.main.bundlePath + "/libs")
        progress(TaskProgress(title: "Starting Minecraft \(profile.version)", detail: "Java takes over the screen"))
        Log.notice(.engines, "Classic Java: launching \(versionID) (\(EmbeddedJava.runtimes.map(String.init).joined(separator: ", ")))")
        JavaTouch.prepare(engine: "Classic Java", home: EmbeddedJava.home, instance: AppPaths.instance(profile))
        JITService.shared.prepareJavaLaunch()
        ClassicSession.begin(profile: profile, version: versionID, jit: JITService.shared.state)
        do {
            try EmbeddedJava.launch()
        } catch {
            ClassicSession.cancel()
            throw error
        }
    }
}
