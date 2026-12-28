import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// The classic JVM path (PojavLauncher lineage). Blockintouch doesn't embed a Java runtime yet, so
/// this hands off to an installed Amethyst (github.com/AngelAuraMC/Amethyst-iOS). Its `amethyst://`
/// scheme only opens the app: it takes no version or profile.
@MainActor
final class AmethystEngine: GameEngine {
    let kind: EngineKind = .amethyst
    private var installed: Bool { DeviceCapabilities.canOpen(scheme: "amethyst") }

    init() {}

    func readiness(for profile: GameProfile) -> EngineReadiness {
        installed ? .ready : .needsSetup(
            "Classic Java needs a Java runtime and JIT, which Blockintouch doesn't include yet. "
            + "Install Amethyst (with SideStore) to play this profile.")
    }

    func launch(_ profile: GameProfile, session: GameSession?, progress: @escaping (TaskProgress) -> Void) async throws {
        guard installed, let url = URL(string: "amethyst://") else {
            throw BlockintouchError.message("Install Amethyst to play Classic Java. Blockintouch can't run Java by itself yet.")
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
}
