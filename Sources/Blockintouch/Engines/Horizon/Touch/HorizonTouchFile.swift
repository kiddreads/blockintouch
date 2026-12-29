// Writes Horizon's own touch layout (Documents/touch-controls.json) from the chosen Blockintouch layout.
// Horizon draws and runs the controls; this only maps our presets and settings onto its format
// (horizon-client-render/src/touch/layout.rs `Settings`, serde, snake_case, missing fields default).

import CryptoKit
import Foundation

enum HorizonTouchFile {
    static var url: URL { AppPaths.documents.appendingPathComponent("touch-controls.json") }
    /// What we wrote last. While the file still holds it, a new write is safe; if the player changed
    /// the layout in Horizon's own editor and our choice is the same, their edits stay.
    private static let stampKey = "horizonTouchStamp"

    /// Horizon's `Control` order (an index into each layout row and `button_visibility`).
    private enum Slot: Int, CaseIterable {
        case move, sprint, jump, sneak, attack, use, chat, pause, settings, inventory, debug, perspective, offhand, shield
    }
    private static let modeNames = ["crosshair", "tap", "dpad"]
    private static let followScheme = 0, shown = 1, hidden = 2

    /// Horizon's factory placements, for controls our layout leaves out.
    private static let defaults: [[Double]] = [
        [0.13, 0.76, 0.32], [0.72, 0.78, 0.105], [0.92, 0.78, 0.16], [0.81, 0.86, 0.115],
        [0.80, 0.64, 0.16], [0.92, 0.52, 0.16], [0.46, 0.055, 0.075], [0.50, 0.055, 0.075],
        [0.54, 0.055, 0.075], [0.73, 0.95, 0.075], [0.42, 0.055, 0.075], [0.58, 0.055, 0.075],
        [0.80, 0.96, 0.075], [0.92, 0.36, 0.12],
    ]

    private static func slot(for action: TouchAction) -> Slot? {
        switch action {
        case .jump: .jump
        case .sneak, .flyDown: .sneak
        case .sprint: .sprint
        case .attack: .attack
        case .use: .use
        case .chat: .chat
        case .pause: .pause
        case .inventory: .inventory
        case .perspective: .perspective
        case .swapOffhand: .offhand
        case .debugScreen: .debug
        default: nil
        }
    }

    /// Actions Horizon has no built-in button for go in as its custom buttons: a key mapping or a key.
    private static func token(for action: TouchAction) -> String? {
        switch action {
        case .drop: "action:key.drop"
        case .pickBlock: "action:key.pickItem"
        case .command: "action:key.command"
        case .playerList: "action:key.playerlist"
        case .screenshot: "action:key.screenshot"
        case .hideHUD: "key.keyboard.f1"
        default: nil // hotbar scrolling and the wheel have no key to send
        }
    }

    /// The JSON for `layout` with `settings`.
    static func json(for layout: TouchLayout, settings: TouchSettings) -> [String: Any] {
        let visible = layout.controls.filter { !$0.hidden }
        let hasDpad = visible.contains { $0.kind == .dpad }
        let hasButtons = visible.contains { $0.action == .attack || $0.action == .use }
        // D-pad (split when it has attack/use buttons), joystick with buttons on the crosshair, or tap to act.
        let mode = hasDpad ? 2 : hasButtons ? 0 : 1

        func place(_ x: Double, _ y: Double, _ size: Double, _ opacity: Double) -> [String: Any] {
            ["center": [x, y], "size": min(max(size, 0.045), 0.45), "opacity": min(max(opacity, 0), 1)]
        }
        let baseOpacity = 0.65
        var rows: [[[String: Any]]] = (0..<3).map { _ in defaults.map { place($0[0], $0[1], $0[2], baseOpacity) } }
        if hasDpad { // Horizon's D-pad row: sneak is the pad's centre
            rows[2][Slot.sneak.rawValue] = place(0.13, 0.76, 0.10, baseOpacity)
            rows[2][Slot.jump.rawValue] = place(0.90, 0.78, 0.14, baseOpacity)
        }
        var visibility = Array(repeating: hidden, count: Slot.allCases.count)
        visibility[Slot.settings.rawValue] = followScheme // keeps Horizon's own touch editor reachable
        var custom: [[String: Any]] = []

        for control in visible {
            let opacity = settings.opacity * control.opacity
            let p = place(control.x, control.y, control.size, opacity)
            switch control.kind {
            case .joystick, .dpad:
                rows[mode][Slot.move.rawValue] = p
                visibility[Slot.move.rawValue] = shown
            case .hotbar:
                continue // Horizon's hotbar is the game's own
            case .button:
                guard let action = control.action else { continue }
                if let slot = slot(for: action) {
                    // A D-pad's sneak is its centre: an extra sneak button would be a second one.
                    if slot == .sneak && hasDpad { visibility[slot.rawValue] = followScheme; continue }
                    if visibility[slot.rawValue] == shown { continue } // flyDown after sneak
                    rows[mode][slot.rawValue] = p
                    visibility[slot.rawValue] = shown
                } else if let token = token(for: action), custom.count < 32 {
                    custom.append(["key": token, "layouts": [p, p, p], "label": action.title])
                }
            }
        }
        if visibility[Slot.move.rawValue] == hidden { visibility[Slot.move.rawValue] = followScheme }
        if hasDpad && visibility[Slot.sneak.rawValue] == hidden { visibility[Slot.sneak.rawValue] = followScheme }

        return [
            "mode": modeNames[mode],
            "split_controls": hasDpad && hasButtons,
            "left_handed": settings.leftHanded,
            "swap_jump_sneak": false,
            "sprint_button": visibility[Slot.sprint.rawValue] == shown,
            "sprint_with_joystick": false,
            "offhand_button": visibility[Slot.offhand.rawValue] == shown,
            "shield_button": false,
            "button_visibility": visibility,
            "layouts": rows,
            "sensitivity": min(max(settings.sensitivity, 0.1), 3),
            "sensitivity_horizontal": 1.0,
            "sensitivity_vertical": 1.0,
            "sprint_toggle": false,
            // Joystick layouts with buttons: world taps also act, when the layout asks for gestures.
            "crosshair_gestures": mode == 0 && layout.worldGestures,
            "attack_button_look": true,
            "contextual_interact": false,
            "dynamic_joystick": false,
            "dynamic_area_x": 0.25,
            "dynamic_area_y": 1.0,
            "button_scale": min(max(settings.buttonScale, 0.5), 2),
            "circle_size": 32.0,
            "custom_buttons": custom,
        ]
    }

    /// Writes the file for this profile's layout before Horizon starts. Never throws: Horizon
    /// falls back to its defaults, or to what is already there.
    @MainActor
    static func write(for profile: GameProfile) {
        let store = TouchStore.shared
        let layout = store.layout(store.layoutID(for: profile))
        guard let data = try? JSONSerialization.data(withJSONObject: json(for: layout, settings: store.settings),
                                                     options: [.prettyPrinted, .sortedKeys]) else { return }
        let stamp = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let defaults = UserDefaults.standard
        // Same choice as last time and the file is the player's now: leave their in-game edits.
        if defaults.string(forKey: stampKey) == stamp, Files.exists(url) { return }
        do {
            try data.write(to: url, options: .atomic)
            defaults.set(stamp, forKey: stampKey)
            Log.info(.touch, "Touch layout \(layout.name) written for Horizon")
        } catch {
            Log.info(.touch, "Couldn't write Horizon's touch layout: \(error.localizedDescription)")
        }
    }
}
