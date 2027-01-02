// Writes Horizon's own touch layout (Documents/touch-controls.json) from the chosen Blockintouch layout.
// Horizon draws and runs the controls; this only maps our presets and settings onto its format
// (horizon-client-render/src/touch/layout.rs `Settings`, serde, snake_case, missing fields default).

import CryptoKit
import Foundation
import UIKit

enum HorizonTouchFile {
    static var url: URL { AppPaths.documents.appendingPathComponent("touch-controls.json") }
    /// What we wrote last. While the file still holds it, a new write is safe; if the player changed
    /// the layout in Horizon's own editor and our choice is the same, their edits stay.
    private static let stampKey = "horizonTouchStamp"
    /// Raised whenever `json` changes what it writes for the same choice.
    private static let formatVersion = "6"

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

    /// The actions an extra button may send: exactly horizon-patch/touch-set.patch `EXTRA_ACTIONS`.
    static let extraActions: Set<String> = [
        "key.jump", "key.sneak", "key.sprint", "key.attack", "key.use", "key.inventory", "key.drop",
        "key.swapOffhand", "key.pickItem", "key.chat", "key.command", "key.playerlist", "key.otherPlayers",
        "key.friends", "key.advancements", "key.quickActions", "key.screenshot", "key.togglePerspective",
        "key.smoothCamera", "key.toggleGui", "key.debug.overlay", "key.spectatorOutlines",
        "key.toggleSpectatorShaderEffects", "pad.hotbarPrevious", "pad.hotbarNext", "pause",
    ]

    /// What one of our extra buttons sends (horizon-patch/touch-set.patch `EXTRA_ACTIONS`): a key
    /// mapping, or "pause" for Escape. The wheel is the pad's own screen, which touch can't steer.
    private static func extraAction(for action: TouchAction) -> String? {
        let name: String? = switch action {
        case .pause: "pause"
        case .radialMenu, .more: nil
        default: action.mapping
        }
        return name.flatMap { extraActions.contains($0) ? $0 : nil }
    }

    /// `value` in `low...high`; NaN or infinity (which `min`/`max` pass straight through, and which
    /// JSONSerialization can't write: it raises, and the app goes down) gives `fallback`.
    static func bounded(_ value: Double, _ low: Double, _ high: Double, else fallback: Double) -> Double {
        value.isFinite ? min(max(value, low), high) : fallback
    }

    /// The JSON for `layout` with `settings`, drawn with `pack`'s pictures when a pack style is
    /// picked; `aspect` is the screen's width over its height.
    ///
    /// Horizon's iOS touch path (horizon-client game/interface/touch_input.rs) reads only the
    /// placements, `button_visibility` (through `Settings::visible`), `left_handed` and the look
    /// speeds: on the world a tap uses and a still hold mines, both on the crosshair, in every scheme;
    /// it ignores `button_scale`. So sizes carry the button scale themselves, and attack and use are
    /// shown or hidden outright, never left to follow the scheme. Its own custom buttons need a key
    /// token per button and have no tray, so ours go in a `blockintouch` section that our patch
    /// (horizon-patch/touch-set.patch) reads: the extra buttons, the More tray, sprint lock.
    static func json(for chosen: TouchLayout, settings: TouchSettings, pack: TouchPackSkin? = nil,
                     aspect: Double = 4.0 / 3) -> [String: Any] {
        let layout = settings.prepared(chosen, pack: pack, aspect: aspect)
        // Where a pack has no texture, the dark plates stand in.
        let style = pack == nil ? settings.pixelStyle(for: layout) : .dark
        let visible = layout.controls.filter { !$0.hidden }
        let scheme = layout.effectiveScheme
        let mode = scheme.usesDpad ? 2 : scheme == .tap ? 1 : 0
        let hasDpad = scheme.usesDpad
        let scale = bounded(settings.buttonScale, 0.5, 2, else: 1)

        // Every number Horizon reads is in the range its `Placement::sanitize` keeps, and finite.
        func place(_ x: Double, _ y: Double, _ size: Double, _ opacity: Double) -> [String: Any] {
            ["center": [bounded(x, 0.025, 0.975, else: 0.5), bounded(y, 0.025, 0.975, else: 0.5)],
             "size": bounded(size, 0.045, 0.45, else: 0.15), "opacity": bounded(opacity, 0, 1, else: 0.65)]
        }
        func opacity(_ control: TouchControl?) -> Double {
            let value = settings.opacity * (control?.opacity ?? 1)
            return layout.solid ? max(value, 0.95) : value
        }
        let baseOpacity = layout.solid ? 0.95 : 0.65
        var rows: [[[String: Any]]] = (0..<3).map { _ in
            defaults.map { place($0[0], $0[1], $0[2] * scale, baseOpacity) }
        }
        let pad = visible.first { $0.kind == .dpad || $0.kind == .joystick }
        // The pixel layouts' D-pad is a real one (elsewhere Horizon plays a D-pad as a joystick).
        // A pack with D-pad arms makes any D-pad layout a real one.
        let pixelDpad = (layout.pixelLook || pack?.hasDpad == true) && hasDpad && pad?.kind == .dpad
        if hasDpad { // Horizon's D-pad row: sneak is the pad's centre, wherever the pad is
            let x = pad?.x ?? 0.13, y = pad?.y ?? 0.76, size = (pad?.size ?? 0.32) * (pixelDpad ? 1.0 / 3 : 0.3)
            rows[2][Slot.sneak.rawValue] = place(x, y, size * scale, opacity(pad))
            rows[2][Slot.jump.rawValue] = place(0.90, 0.78, 0.14 * scale, baseOpacity)
        }
        var visibility = Array(repeating: hidden, count: Slot.allCases.count)
        // Settings opens Horizon's touch editor, which iOS builds don't have: hidden.
        var extras: [[String: Any]] = []
        var more: [String: Any]? = nil
        func extra(_ action: TouchAction, _ p: [String: Any], tray: Bool) {
            guard let name = extraAction(for: action), extras.count < 48 else { return }
            extras.append(["action": name, "label": String(action.shortTitle.prefix(16)), "tray": tray, "place": p])
        }

        for control in visible {
            let p = place(control.x, control.y, control.size * scale, opacity(control))
            switch control.kind {
            case .joystick, .dpad:
                rows[mode][Slot.move.rawValue] = p
                visibility[Slot.move.rawValue] = shown
            case .hotbar:
                continue // Horizon's hotbar is the game's own
            case .button:
                guard let action = control.action else { continue }
                if action == .more {
                    more = p
                } else if control.tray {
                    // Built-in controls can't hide behind More: a tray copy is an extra button.
                    extra(action, p, tray: true)
                } else if let slot = slot(for: action) {
                    // A D-pad's sneak is its centre: an extra sneak button would be a second one.
                    if slot == .sneak && hasDpad { continue }
                    if visibility[slot.rawValue] == shown { continue } // flyDown after sneak
                    rows[mode][slot.rawValue] = p
                    visibility[slot.rawValue] = shown
                } else {
                    extra(action, p, tray: false)
                }
            }
        }
        if visibility[Slot.move.rawValue] == hidden { visibility[Slot.move.rawValue] = followScheme }
        if hasDpad { visibility[Slot.sneak.rawValue] = shown }

        var file: [String: Any] = [
            "mode": modeNames[mode],
            "split_controls": scheme == .dpadCrosshair,
            "left_handed": settings.leftHanded || layout.mirrored,
            "swap_jump_sneak": false,
            "sprint_button": visibility[Slot.sprint.rawValue] == shown,
            "sprint_with_joystick": layout.sprintWithJoystick && scheme != .dpadTap && scheme != .dpadCrosshair,
            "offhand_button": visibility[Slot.offhand.rawValue] == shown,
            "shield_button": false,
            "button_visibility": visibility,
            "layouts": rows,
            "sensitivity": bounded(settings.sensitivity, 0.1, 3, else: 1),
            "sensitivity_horizontal": 1.0,
            "sensitivity_vertical": 1.0,
            "sprint_toggle": false,
            // Crosshair layouts: world taps and holds also act (Horizon's iOS controls always do).
            "crosshair_gestures": (scheme == .crosshair || scheme == .dpadCrosshair) && layout.worldGestures,
            // Attack is held to mine; dragging it turns the camera only where Horizon supports that.
            "attack_button_look": true,
            "contextual_interact": false,
            "dynamic_joystick": layout.dynamicJoystick && !hasDpad,
            "dynamic_area_x": 0.4,
            "dynamic_area_y": 1.0,
            // Already in every size above.
            "button_scale": 1.0,
            "circle_size": 32.0,
            "custom_buttons": [] as [Any],
            "blockintouch": [
                "sprint_lock": settings.sprintLock,
                "sprint_far": settings.sprintLock && settings.sprintFar, // horizon-patch/zzz-sprint-far.patch
                // The rest is read by horizon-patch/touch-xhair.patch.
                "crosshair_only": settings.aims(chosen),
                "tap_aim": layout.tapAim,
                "fixed_pad": layout.pixelLook && !layout.dynamicJoystick && !hasDpad,
                "dpad": pixelDpad,
                "sprint_toggle": settings.sprintToggles(in: chosen),
                "look": style.map { $0.rawValue as Any } ?? NSNull(),
                "icons": style == nil ? [String: [String]]() : TouchPixelArt.engineIcons,
                "buttons": extras,
                // No tray buttons, no More.
                "more": extras.contains { $0["tray"] as? Bool == true } ? (more ?? NSNull()) as Any : NSNull(),
            ] as [String: Any],
        ]
        // Read by horizon-patch/zz-touch-pack.patch.
        if let pack, var section = file["blockintouch"] as? [String: Any] {
            section["pack"] = pack.pictures
            file["blockintouch"] = section
        }
        return file
    }

    /// Writes the file for this profile's layout before Horizon starts. Never throws: Horizon
    /// falls back to its defaults, or to what is already there.
    @MainActor
    static func write(for profile: GameProfile) {
        let store = TouchStore.shared
        // The Touch panel's layout: Horizon has no per-installation choice (the Web engine's is its own).
        let layout = store.layout(store.settings.defaultLayout)
        let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen.bounds.size
        let aspect = screen.map { Double(max($0.width, $0.height) / max(min($0.width, $0.height), 1)) } ?? 4.0 / 3
        // A pack's D-pad and joystick buttons are different textures.
        let pack = store.settings.packStyle.flatMap {
            TouchPackLibrary.skin($0, dpad: layout.effectiveScheme.usesDpad, in: TouchPackStore.root)
        }
        let object = json(for: layout, settings: store.settings, pack: pack, aspect: aspect)
        // `data(withJSONObject:)` raises (an Objective-C exception `try?` can't catch) on anything it
        // can't write, such as NaN: check first, and leave Horizon its defaults or the file it has.
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        else {
            Log.info(.touch, "Touch layout \(layout.name) not written for Horizon: it has a value JSON can't hold")
            return
        }
        // The format is part of the stamp: a file an older Blockintouch wrote is always replaced, even
        // when it is still the stamped one (build 11's hid attack and use in tap layouts and left
        // Horizon's iOS controls without the button scale).
        let stamp = formatVersion + ":" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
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
