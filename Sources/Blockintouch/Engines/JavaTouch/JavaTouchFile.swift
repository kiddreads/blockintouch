// The chosen Blockintouch layout as the two JVM engines play it (Classic Java and Geode): one JSON
// file that tools/touch-native reads inside the engine. It says where every control is, what key it
// sends and how it behaves, following Horizon's own touch controls (horizon-patch/touch-*.patch).
// The engines' own layout files are neither read nor written.
//
// No app-only types here, so tools/engine-touch-check runs this exact code on a Mac.

import Foundation

enum JavaTouchFile {
    /// Layouts without Attack and Use on screen act on taps. The JVM game has no way to tell us
    /// what is held, so a hold always mines: eating and drawing a bow need a Use button.
    static func playable(_ layout: TouchLayout) -> TouchLayout {
        var layout = layout
        guard layout.tapAim,
              !layout.controls.contains(where: { $0.action == .use && !$0.hidden && !$0.tray }) else { return layout }
        let size = 0.12
        let spots: [(x: Double, y: Double)] = [(0.775, 0.69), (0.775, 0.5), (0.92, 0.36), (0.68, 0.69), (0.68, 0.81)]
        // Measured on a 4:3 screen, the narrowest an iPad has in landscape.
        let spot = spots.first { spot in
            !layout.controls.contains { other in
                guard !other.hidden, !other.tray, other.kind != .hotbar else { return false }
                let apart = (size + other.size) / 2
                return abs(spot.x - other.x) * 4 / 3 < apart && abs(spot.y - other.y) < apart
            }
        } ?? spots[0]
        layout.controls.removeAll { $0.action == .use }
        layout.controls.append(TouchControl(action: .use, x: spot.x, y: spot.y, size: size))
        return layout
    }

    /// `aspect` is the screen's width over its height; `keys` come from the installation's options.txt.
    static func json(for chosen: TouchLayout, settings: TouchSettings, keys: JavaKeys, pack: TouchPackSkin? = nil,
                     icons: [String: [String]] = [:], aspect: Double = 4.0 / 3) -> [String: Any] {
        let layout = playable(settings.prepared(chosen, pack: pack, aspect: aspect))
        // Where a pack has no texture, the dark plates stand in, as in Horizon.
        let style = pack == nil ? settings.pixelStyle(for: layout) : .dark
        let mirrored = settings.leftHanded || layout.mirrored
        let scale = bounded(settings.buttonScale, 0.5, 2, else: 1)

        func place(_ x: Double, _ y: Double, _ size: Double, _ opacity: Double) -> [String: Any] {
            let x = bounded(x, 0.025, 0.975, else: 0.5)
            let alpha = settings.opacity * opacity
            return ["x": mirrored ? 1 - x : x, "y": bounded(y, 0.025, 0.975, else: 0.5),
                    "size": bounded(size * scale, 0.045, 0.45, else: 0.15),
                    "alpha": bounded(layout.solid ? max(alpha, 0.95) : alpha, 0, 1, else: 0.65)]
        }

        let visible = layout.controls.filter { !$0.hidden }
        let pad = visible.first { $0.kind == .dpad || $0.kind == .joystick }
        var buttons: [[String: Any]] = []
        func button(_ action: TouchAction, _ p: [String: Any], tray: Bool) {
            guard buttons.count < 64 else { return }
            var entry = p
            let role: String
            var press: JavaPress?
            switch action {
            case .more: role = "more"
            case .pause: role = "pause"; press = .key(256)
            case .hotbarPrevious: role = "previous"
            case .hotbarNext: role = "next"
            case .radialMenu: return // a controller's wheel: no key of the game's
            default:
                // A mapping the game has no key for would be a button that does nothing.
                guard let mapping = action.mapping, let found = keys[mapping] else { return }
                press = found
                role = switch action {
                case .sneak, .flyDown: "sneak"
                case .sprint: "sprint"
                case .attack, .use: "act"
                case .chat, .command: "type"
                default: "hold"
                }
            }
            entry["role"] = role
            entry["name"] = action == .pause ? "pause" : action == .more ? "more" : action.mapping ?? action.rawValue
            entry["label"] = action.shortTitle
            entry["tray"] = tray
            if let press { entry["press"] = press.json }
            buttons.append(entry)
        }

        // A D-pad's middle is its Sneak, as in Horizon.
        if let pad, pad.kind == .dpad {
            button(.sneak, place(pad.x, pad.y, pad.size / 3, pad.opacity), tray: false)
        }
        for control in visible where control.kind == .button {
            guard let action = control.action else { continue }
            if pad?.kind == .dpad && action == .sneak && !control.tray { continue }
            button(action, place(control.x, control.y, control.size, control.opacity), tray: control.tray)
        }
        // No tray buttons, no More.
        if !buttons.contains(where: { $0["tray"] as? Bool == true }) {
            buttons.removeAll { $0["role"] as? String == "more" }
        }

        var movement: [String: Any] = [:]
        for (name, mapping) in [("forward", "key.forward"), ("back", "key.back"), ("left", "key.left"),
                                ("right", "key.right"), ("sneak", "key.sneak"), ("sprint", "key.sprint"),
                                ("drop", "key.drop"), ("attack", "key.attack"), ("use", "key.use")] {
            if let press = keys[mapping] { movement[name] = press.json }
        }
        movement["hotbar"] = (1...9).map { keys["key.hotbar.\($0)"]?.json ?? [:] }

        let sneak = keys.toggleCrouch ? "game" : settings.sneakToggles(in: chosen) ? "toggle" : "latch"
        let sprint = keys.toggleSprint ? "game" : settings.sprintToggles(in: chosen) ? "toggle" : "hold"
        var file: [String: Any] = [
            "version": 1,
            "layout": chosen.name,
            // Crosshair aiming: touches on the world only turn the camera.
            "aimOnly": settings.aims(chosen),
            "tapAim": layout.tapAim,
            "sprintDrag": !settings.sprintLock ? "off" : settings.sprintFar ? "far" : "ring",
            "sneak": sneak,
            "sprint": sprint,
            "speed": bounded(settings.sensitivity, 0.1, 3, else: 1),
            "invertY": settings.invertY,
            "haptics": settings.haptics,
            "hideWithHardware": settings.hideWithHardware,
            "keys": movement,
            "buttons": buttons,
        ]
        if let pad {
            var p = place(pad.x, pad.y, pad.size, pad.opacity)
            p["kind"] = pad.kind == .dpad ? "dpad" : "joystick"
            // A D-pad and the pixel layouts' pad stay put; a joystick starts under the thumb.
            p["fixed"] = pad.kind == .dpad || (layout.pixelLook && !layout.dynamicJoystick)
            file["pad"] = p
        }
        if let style {
            file["look"] = style.rawValue
            file["icons"] = icons
        }
        if let pack { file["pack"] = pack.pictures }
        return file
    }

    /// `value` in `low...high`; NaN or infinity, which JSONSerialization can't write, gives `fallback`.
    private static func bounded(_ value: Double, _ low: Double, _ high: Double, else fallback: Double) -> Double {
        value.isFinite ? min(max(value, low), high) : fallback
    }
}
