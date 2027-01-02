import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Where FlameLauncher BT is on this device, and what Blockintouch last asked it.
enum FlameApp {
    static let appFolderKey = "flame.liveContainer.app"
    static let dataFolderKey = "flame.liveContainer.data"
    private static let listKey = "flame.instances"
    private static let askedKey = "flame.askedForList"
    private static let sentKey = "flame.sentLaunch"

    static var installed: Bool { DeviceCapabilities.canOpen(scheme: FlameLink.scheme) }

    private static var appFolder: String {
        (UserDefaults.standard.string(forKey: appFolderKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Installed inside LiveContainer instead: iOS doesn't know Flame then.
    static var inLiveContainer: Bool {
        !installed && !appFolder.isEmpty && DeviceCapabilities.canOpen(scheme: "livecontainer")
    }

    static var available: Bool { installed || inLiveContainer }

    /// The link as it has to be sent on this device. Without one, Flame only opens.
    static func route(_ link: URL?) -> URL? {
        if installed { return link ?? FlameLink.open }
        return FlameLink.liveContainer(link, app: appFolder,
                                       data: UserDefaults.standard.string(forKey: dataFolderKey) ?? "")
    }

    static func mode(_ profile: GameProfile) -> FlameLink.Mode {
        profile.options[FlameLink.modeOption].flatMap(FlameLink.Mode.init(rawValue:)) ?? .jit
    }

    /// What about the installation itself Flame can't do, whether or not Flame is here.
    @MainActor static func problem(_ profile: GameProfile) -> String? {
        if profile.version.isEmpty { return "Choose a Minecraft version for this installation." }
        if let loader = profile.loader, !FlameLink.loaders.contains(loader) {
            return "Flame has no \(JavaLoaders.title(loader)). Choose another mod loader for this installation."
        }
        if mode(profile) == .interpreter && !FlameLink.interpreterRuns(profile.version) {
            return "Flame’s interpreter goes up to Minecraft \(FlameLink.newestInterpreted). "
                + "Choose JIT or an older version for this installation."
        }
        return nil
    }

    // MARK: Flame's answers

    /// Flame's installations, as of the last time the player asked for them.
    static var instances: [FlameLink.Instance] {
        get {
            UserDefaults.standard.data(forKey: listKey)
                .flatMap { try? JSONDecoder().decode([FlameLink.Instance].self, from: $0) } ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: listKey) }
    }

    static func noteAskedForList() { UserDefaults.standard.set(Date(), forKey: askedKey) }
    static func noteSentLaunch() { UserDefaults.standard.set(Date(), forKey: sentKey) }

    /// True once, soon after the question: an answer nobody asked for is ignored.
    static func takeAskedForList() -> Bool { take(askedKey, within: 600) }
    static func takeSentLaunch() -> Bool { take(sentKey, within: 600) }

    private static func take(_ key: String, within seconds: TimeInterval) -> Bool {
        guard let date = UserDefaults.standard.object(forKey: key) as? Date else { return false }
        UserDefaults.standard.removeObject(forKey: key)
        return Date().timeIntervalSince(date) < seconds
    }
}

/// Java in FlameLauncher BT, a separate app (a modified FlameLauncher for iOS, AGPL-3.0). It is
/// told which version to start and how; sign-in, downloads, worlds and mods are its own.
@MainActor
final class FlameEngine: GameEngine {
    let kind: EngineKind = .flame

    func readiness(for profile: GameProfile) -> EngineReadiness {
        if let problem = FlameApp.problem(profile) { return .needsSetup(problem) }
        if !FlameApp.available {
            return .needsSetup("Flame is a separate app. Get FlameLauncher BT, sign in there and install this version in it.")
        }
        return .ready
    }

    func launch(_ profile: GameProfile, session: GameSession?, progress: @escaping (TaskProgress) -> Void) async throws {
        switch readiness(for: profile) {
        case .ready: break
        case .needsSetup(let reason), .unavailable(let reason): throw BlockintouchError.message(reason)
        }
        // `session` is never passed on
        guard let link = FlameLink.launch(instance: profile.options[FlameLink.instanceOption], version: profile.version,
                                          loader: profile.loader, mode: FlameApp.mode(profile)),
              let url = FlameApp.route(link)
        else { throw BlockintouchError.message("Flame couldn’t be asked to start this installation.") }
        progress(TaskProgress(title: "Opening Flame", detail: "Minecraft \(profile.version)"))
        #if canImport(UIKit)
        FlameApp.noteSentLaunch()
        guard await UIApplication.shared.open(url) else {
            throw BlockintouchError.message("Flame didn’t open. Open it from the Home Screen once, then try again.")
        }
        #else
        _ = url
        throw BlockintouchError.message("Flame is only available on iPad and iPhone.")
        #endif
    }
}
