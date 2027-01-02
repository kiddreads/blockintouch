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
            versionID = try await JavaLoaders.install(loader, version: profile.options["loaderVersion"],
                                                      minecraft: profile.version, into: EmbeddedJava.gameStore)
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
        SwordBlock.prepare(versionID: versionID, store: EmbeddedJava.gameStore, libs: Bundle.main.bundlePath + "/libs")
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
    struct Version: Identifiable, Hashable, Sendable {
        var id: String
        var stable: Bool
    }

    private static func base(_ loader: String) throws -> String {
        switch loader.lowercased() {
        case "fabric": return "https://meta.fabricmc.net/v2"
        case "quilt": return "https://meta.quiltmc.org/v3"
        default: throw BlockintouchError.message("\(GeodeLoaders.title(loader)) isn't supported by Classic Java here. Choose Geode for this installation, or use Amethyst's launcher (Classic Java setup).")
        }
    }

    private static func escaped(_ text: String) throws -> String {
        guard !text.contains("/"), let value = text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw BlockintouchError.message("That version name can't be used.")
        }
        return value
    }

    /// The loader's versions for `minecraft`, newest first. Sorted here: Quilt's list isn't in
    /// order, and doesn't say which are stable.
    static func versions(_ loader: String, minecraft: String) async throws -> [Version] {
        let list = try await json(URL(string: "\(try base(loader))/versions/loader/\(try escaped(minecraft))")!)
        let found = (list as? [[String: Any]] ?? []).compactMap { entry -> Version? in
            guard let item = entry["loader"] as? [String: Any], let id = item["version"] as? String else { return nil }
            return Version(id: id, stable: item["stable"] as? Bool ?? !id.contains("-"))
        }
        guard !found.isEmpty else {
            throw BlockintouchError.message("\(loader.capitalized) isn't available for Minecraft \(minecraft).")
        }
        return found.sorted { isNewer($0.id, than: $1.id) }
    }

    /// The Minecraft versions the loader exists for.
    static func games(_ loader: String) async throws -> Set<String> {
        let list = try await json(URL(string: "\(try base(loader))/versions/game")!) as? [[String: Any]] ?? []
        let games = Set(list.compactMap { $0["version"] as? String })
        guard !games.isEmpty else { throw BlockintouchError.message("\(loader.capitalized)'s version list looks wrong.") }
        return games
    }

    /// 0.24.0 before 0.24.0-beta.2, before 0.20.1.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func split(_ text: String) -> (String, String?) {
            let parts = text.split(separator: "-", maxSplits: 1).map(String.init)
            return (parts.first ?? "", parts.count > 1 ? parts[1] : nil)
        }
        let (x, y) = (split(a), split(b))
        let order = x.0.compare(y.0, options: .numeric)
        if order != .orderedSame { return order == .orderedDescending }
        guard let early = x.1 else { return y.1 != nil }
        guard let other = y.1 else { return false }
        return early.compare(other, options: .numeric) == .orderedDescending
    }

    /// Installs `version` of the loader for `minecraft`, or its newest stable one for nil, and
    /// returns the id it has in the game store.
    static func install(_ loader: String, version: String?, minecraft: String, into store: URL) async throws -> String {
        let loaderVersion: String
        if let version, !version.isEmpty {
            loaderVersion = version
        } else {
            let all = try await versions(loader, minecraft: minecraft)
            loaderVersion = (all.first(where: \.stable) ?? all[0]).id
        }
        let (base, mc, encoded) = (try base(loader), try escaped(minecraft), try escaped(loaderVersion))
        let profileURL = URL(string: "\(base)/versions/loader/\(mc)/\(encoded)/profile/json")!
        let data = try await ClassicDownloader.data(from: profileURL)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = object["id"] as? String, !id.contains("/"), !id.contains("..") else {
            throw BlockintouchError.message("\(loader.capitalized) \(loaderVersion) for Minecraft \(minecraft) couldn't be downloaded.")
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
