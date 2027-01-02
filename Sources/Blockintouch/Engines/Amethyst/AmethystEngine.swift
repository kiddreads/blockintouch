import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// The classic JVM path (PojavLauncher lineage, through Amethyst-iOS).
///
/// With the embedded engine on (EmbeddedJava.active) the game runs inside Blockintouch:
/// ClassicDownloader fetches the version from Mojang, Fabric/Quilt come from their meta
/// servers, then Amethyst's game view starts the bundled JVM. That needs JIT: LauncherModel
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

    private func launchEmbedded(_ profile: GameProfile, session: GameSession?, progress: @escaping (TaskProgress) -> Void) async throws {
        guard let session else {
            throw BlockintouchError.message("Sign in with the Microsoft account that owns Minecraft: Java Edition to play.")
        }
        progress(TaskProgress(title: "Starting Java", detail: profile.name))
        try EmbeddedJava.start()
        try EmbeddedJava.setAccount(session)

        progress(TaskProgress(title: "Checking Mojang's versions", detail: profile.version))
        var versionID = profile.version
        if let loader = profile.loader, !loader.isEmpty {
            progress(TaskProgress(title: "Installing \(loader.capitalized)", detail: "for Minecraft \(profile.version)"))
            versionID = try await JavaLoaders.install(loader, minecraft: profile.version, into: EmbeddedJava.gameStore)
        }
        try EmbeddedJava.select(profile, versionID: versionID)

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
        progress(TaskProgress(title: "Starting Minecraft \(profile.version)", detail: "Java takes over the screen"))
        Log.notice(.engines, "Classic Java: launching \(versionID) (\(EmbeddedJava.runtimes.map(String.init).joined(separator: ", ")))")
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

/// Mojang's version list and the Fabric / Quilt profile installers (their meta servers write a
/// version JSON that inheritsFrom the vanilla version, as their own installers do).
enum JavaLoaders {
    /// Installs the newest stable loader for `minecraft` and returns its version id.
    static func install(_ loader: String, minecraft: String, into store: URL) async throws -> String {
        let base: String
        switch loader.lowercased() {
        case "fabric": base = "https://meta.fabricmc.net/v2"
        case "quilt": base = "https://meta.quiltmc.org/v3"
        default: throw BlockintouchError.message("\(GeodeLoaders.title(loader)) isn't supported by Classic Java here. Choose Geode for this installation, or use Amethyst's launcher (Classic Java setup).")
        }
        guard let mc = minecraft.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw BlockintouchError.message("That version name can't be used.")
        }
        let list = try await json(URL(string: "\(base)/versions/loader/\(mc)")!)
        guard let entries = list as? [[String: Any]], !entries.isEmpty else {
            throw BlockintouchError.message("\(loader.capitalized) isn't available for Minecraft \(minecraft).")
        }
        let pick = entries.first { (($0["loader"] as? [String: Any])?["stable"] as? Bool) == true } ?? entries[0]
        guard let loaderVersion = (pick["loader"] as? [String: Any])?["version"] as? String,
              let encoded = loaderVersion.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw BlockintouchError.message("\(loader.capitalized)'s version list looks wrong. Try again later.")
        }
        let profileURL = URL(string: "\(base)/versions/loader/\(mc)/\(encoded)/profile/json")!
        let data = try await ClassicDownloader.data(from: profileURL)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"] as? String, !id.contains("/"), !id.contains("..") else {
            throw BlockintouchError.message("\(loader.capitalized) for Minecraft \(minecraft) couldn't be downloaded.")
        }
        let folder = store.appendingPathComponent("versions/\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent("\(id).json"), options: .atomic)
        Log.info(.downloads, "Installed \(id)")
        return id
    }

    private static func json(_ url: URL) async throws -> Any {
        try JSONSerialization.jsonObject(with: try await ClassicDownloader.data(from: url))
    }
}
