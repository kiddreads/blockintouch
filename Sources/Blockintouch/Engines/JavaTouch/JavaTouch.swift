// Hands the chosen touch controls to Classic Java and Geode before their game screen opens
// (tools/touch-native, built into both). The environment variable is the whole hand-over: unset,
// the engine loads its own layout, which Blockintouch never writes to.

import Foundation
import UIKit

@MainActor
enum JavaTouch {
    private static let variable = "BLOCKINTOUCH_TOUCH"

    /// `home` is the engine's folder; `instance` the installation's game folder, for its options.txt
    /// (nil when the engine's own launcher picks the installation).
    static func prepare(engine: String, home: URL, instance: URL?) {
        let store = TouchStore.shared
        let settings = store.settings
        guard !settings.engineOwnControls else {
            unsetenv(variable)
            Log.info(.touch, "\(engine) uses its own touch controls")
            return
        }
        let layout = store.layout(settings.defaultLayout)
        let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen.bounds.size
        let aspect = screen.map { Double(max($0.width, $0.height) / max(min($0.width, $0.height), 1)) } ?? 4.0 / 3
        // A pack's D-pad and joystick buttons are different textures.
        let pack = settings.packStyle.flatMap {
            TouchPackLibrary.skin($0, dpad: layout.effectiveScheme.usesDpad, in: TouchPackStore.root)
        }
        let keys = JavaKeys.load(instance?.appendingPathComponent("options.txt"))
        let object = JavaTouchFile.json(for: layout, settings: settings, keys: keys, pack: pack,
                                        icons: TouchPixelArt.engineIcons, aspect: aspect)
        do {
            guard JSONSerialization.isValidJSONObject(object) else {
                throw BlockintouchError.message("it has a value JSON can't hold")
            }
            let file = AppPaths.ensure(home).appendingPathComponent("blockintouch-touch.json")
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: file, options: .atomic)
            setenv(variable, file.path, 1)
            Log.info(.touch, "Touch layout \(layout.name) written for \(engine)")
        } catch {
            unsetenv(variable)
            Log.info(.touch, "\(engine) keeps its own touch controls: \(layout.name) couldn't be written (\(error.localizedDescription))")
        }
    }
}
