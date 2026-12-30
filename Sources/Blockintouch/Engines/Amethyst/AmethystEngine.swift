import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// The classic JVM path (PojavLauncher lineage, through Amethyst-iOS).
///
/// With the embedded engine on (EmbeddedJava.active) the game runs inside Blockintouch:
/// Amethyst's downloader fetches the version from Mojang, Fabric/Quilt come from their meta
/// servers, then Amethyst's game view starts the bundled JVM. That needs JIT; without it Play
/// asks StikDebug (or SideStore) to enable it and waits.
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
        let manifest = try? await JavaLoaders.manifest()
        var versionID = profile.version
        if let loader = profile.loader, !loader.isEmpty {
            progress(TaskProgress(title: "Installing \(loader.capitalized)", detail: "for Minecraft \(profile.version)"))
            versionID = try await JavaLoaders.install(loader, minecraft: profile.version, into: EmbeddedJava.gameStore)
        }
        try EmbeddedJava.select(profile, versionID: versionID)

        let title = "Downloading Minecraft \(profile.version)"
        progress(TaskProgress(title: title, detail: "Mojang's files", fraction: 0))
        try await EmbeddedJava.download(versionID: versionID, manifest: manifest) { fraction, text in
            let value = TaskProgress(title: title, detail: text, fraction: min(1, max(0, fraction)))
            if Thread.isMainThread {
                progress(value)
            } else {
                DispatchQueue.main.async { progress(value) }
            }
        }
        try Task.checkCancellation()

        if !EmbeddedJava.jitEnabled {
            progress(TaskProgress(title: "Turning on JIT", detail: "Built in first, then StikDebug or SideStore"))
            EmbeddedJava.exportJITScript()
            let asked = await EmbeddedJava.requestJIT()
            Log.info(.engines, "Classic Java: waiting for JIT (on or asked: \(asked))")
            if !EmbeddedJava.jitEnabled {
                progress(TaskProgress(title: "Waiting for JIT", detail: "Enable JIT for Blockintouch in StikDebug or SideStore, then come back"))
            }
            while !EmbeddedJava.jitEnabled {
                try await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        progress(TaskProgress(title: "Starting Minecraft \(profile.version)", detail: "Java takes over the screen"))
        Log.notice(.engines, "Classic Java: launching \(versionID) (\(EmbeddedJava.runtimes.map(String.init).joined(separator: ", ")))")
        try EmbeddedJava.launch()
    }
}

/// Mojang's version list and the Fabric / Quilt profile installers (their meta servers write a
/// version JSON that inheritsFrom the vanilla version, as their own installers do).
enum JavaLoaders {
    static let manifestURL = URL(string: "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json")!

    static func manifest() async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: manifestURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    /// Installs the newest stable loader for `minecraft` and returns its version id.
    static func install(_ loader: String, minecraft: String, into store: URL) async throws -> String {
        let base: String
        switch loader.lowercased() {
        case "fabric": base = "https://meta.fabricmc.net/v2"
        case "quilt": base = "https://meta.quiltmc.org/v3"
        default: throw BlockintouchError.message("\(loader) isn't supported here. Use Amethyst's launcher (Classic Java setup) for Forge and NeoForge.")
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
        let (data, response) = try await URLSession.shared.data(from: profileURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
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
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw BlockintouchError.message("\(url.host ?? "The server") didn't answer. Check your connection.")
        }
        return try JSONSerialization.jsonObject(with: data)
    }
}
