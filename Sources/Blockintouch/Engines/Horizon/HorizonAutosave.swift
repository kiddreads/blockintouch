#if canImport(UIKit)
import UIKit

/// Saves the world while Horizon runs: every 60 s, and when the app resigns active or goes to the
/// background. Horizon itself also saves on pause and every five minutes, and writes its options as
/// they change. All of it lands in the profile's game folder (`AppPaths.instance`).
@MainActor
enum HorizonAutosave {
    static let interval: TimeInterval = 60
    private static var timer: Timer?
    private static var observers: [NSObjectProtocol] = []

    /// Call before `horizon_ios_run`: these observers then run ahead of the game's own, which holds
    /// the main thread while it saves for the background.
    static func start(_ saveNow: HorizonRuntime.SaveNow?) {
        guard timer == nil else { return }
        guard let saveNow else {
            Log.notice(.horizon, "This Horizon library has no save entry point; only its own autosave runs.")
            return
        }
        // The main run loop keeps turning under the game, so the timer keeps firing.
        let repeating = Timer(timeInterval: interval, repeats: true) { _ in saveNow() }
        RunLoop.main.add(repeating, forMode: .common)
        timer = repeating
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { _ in
                saveNow()
            },
            // queue nil: on the main thread at once, before iOS may suspend the app
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
                guard Thread.isMainThread else { return saveNow() }
                MainActor.assumeIsolated { BackgroundSave().run(saveNow) }
            },
        ]
    }
}

/// Asks iOS for the few seconds the game's server thread needs to write the world.
@MainActor
private final class BackgroundSave {
    private var task = UIBackgroundTaskIdentifier.invalid

    func run(_ saveNow: HorizonRuntime.SaveNow) {
        task = UIApplication.shared.beginBackgroundTask(withName: "Saving the world") {
            MainActor.assumeIsolated { self.end() }
        }
        saveNow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            MainActor.assumeIsolated { self.end() }
        }
    }

    private func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
#endif
