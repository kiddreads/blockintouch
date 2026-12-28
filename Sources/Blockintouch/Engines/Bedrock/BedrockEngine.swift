import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Runs an imported Minecraft for iOS IPA through the player's installed LiveContainer.
@MainActor
final class BedrockEngine: GameEngine {
    let kind: EngineKind = .bedrockIPA
    private let library: BedrockLibrary

    init(library: BedrockLibrary) { self.library = library }

    func readiness(for profile: GameProfile) -> EngineReadiness {
        guard let build = library.builds.first(where: { $0.id == profile.version }) else {
            return .needsSetup("Import your Minecraft for iOS IPA and choose it for this profile.")
        }
        if build.isEncrypted {
            return .unavailable("This IPA is still encrypted by the App Store. You need a decrypted IPA of your own copy.")
        }
        if !library.liveContainerAvailable {
            return .needsSetup("Install LiveContainer (with SideStore) to run Minecraft.")
        }
        if build.liveContainerBundleName?.isEmpty ?? true {
            return .needsSetup("Share this IPA to LiveContainer and install it there, then confirm it in Blockintouch.")
        }
        return .ready
    }

    func launch(_ profile: GameProfile, session: GameSession?, progress: @escaping (TaskProgress) -> Void) async throws {
        switch readiness(for: profile) {
        case .ready: break
        case .needsSetup(let reason), .unavailable(let reason): throw BlockintouchError.message(reason)
        }
        guard let build = library.builds.first(where: { $0.id == profile.version }),
              let bundleName = build.liveContainerBundleName,
              let url = Self.launchURL(bundleName: bundleName, container: profile.options["container"])
        else { throw BlockintouchError.message("This profile's build is missing.") }

        progress(TaskProgress(title: "Opening LiveContainer", detail: "Minecraft \(build.version)"))
        #if canImport(UIKit)
        guard await UIApplication.shared.open(url) else {
            throw BlockintouchError.message("LiveContainer didn't open. Open it once, then try again.")
        }
        #else
        throw BlockintouchError.message("LiveContainer is only available on iPad and iPhone.")
        #endif
    }

    /// livecontainer://livecontainer-launch?bundle-name=<folder>.app[&container-folder-name=<folder>]
    nonisolated static func launchURL(bundleName: String, container: String?) -> URL? {
        var components = URLComponents()
        components.scheme = "livecontainer"
        components.host = "livecontainer-launch"
        components.queryItems = [URLQueryItem(name: "bundle-name", value: bundleName)]
        if let container, !container.isEmpty {
            components.queryItems?.append(URLQueryItem(name: "container-folder-name", value: container))
        }
        return components.url
    }
}
