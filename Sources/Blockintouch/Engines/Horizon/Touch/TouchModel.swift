// Touch layouts and settings: plain values shared by the in-game overlay and the launcher's editor.

import CoreGraphics
import Foundation

/// What a button does. How it reaches Horizon is TouchBindings' business, so an action with no pad
/// button yet can later go to a C function of its own.
enum TouchAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case jump, sneak, flyDown, sprint, attack, use, inventory, drop, swapOffhand, pickBlock
    case hotbarPrevious, hotbarNext, chat, command, pause, perspective, playerList, hideHUD, radialMenu
    case screenshot, debugScreen
    case advancements, social, friends, quickActions, cinematic, highlightPlayers, spectatorEffects
    /// Opens and closes the layout's More tray (the controls marked `tray`).
    case more

    var id: String { rawValue }

    var title: String {
        switch self {
        case .jump: "Jump"
        case .sneak: "Sneak"
        case .flyDown: "Fly down"
        case .sprint: "Sprint"
        case .attack: "Attack"
        case .use: "Use"
        case .inventory: "Inventory"
        case .drop: "Drop"
        case .swapOffhand: "Swap hands"
        case .pickBlock: "Pick block"
        case .hotbarPrevious: "Previous"
        case .hotbarNext: "Next"
        case .chat: "Chat"
        case .command: "Command"
        case .pause: "Pause"
        case .perspective: "Camera"
        case .playerList: "Players"
        case .hideHUD: "Hide HUD"
        case .radialMenu: "Wheel"
        case .screenshot: "Screenshot"
        case .debugScreen: "Debug"
        case .advancements: "Advancements"
        case .social: "Social"
        case .friends: "Friends"
        case .quickActions: "Quick actions"
        case .cinematic: "Cinematic camera"
        case .highlightPlayers: "Highlight players"
        case .spectatorEffects: "Spectator view"
        case .more: "More"
        }
    }

    /// The short label drawn on a small button in the game (Horizon draws text, not symbols).
    var shortTitle: String {
        switch self {
        case .flyDown: "Down"
        case .swapOffhand: "Swap"
        case .pickBlock: "Pick"
        case .command: "/"
        case .playerList: "Tab"
        case .hideHUD: "F1"
        case .screenshot: "F2"
        case .debugScreen: "F3"
        case .perspective: "F5"
        case .advancements: "Adv"
        case .quickActions: "Quick"
        case .cinematic: "Cine"
        case .highlightPlayers: "Glow"
        case .spectatorEffects: "F4"
        case .inventory: "Inv"
        case .sprint: "Run"
        default: title
        }
    }

    /// The game's key mapping (vanilla's `key.*` names, Horizon's `pad.*` for its pad-only actions).
    /// Nil only for Pause (Escape) and the More tray, which are not mappings.
    var mapping: String? {
        switch self {
        case .jump: "key.jump"
        case .sneak, .flyDown: "key.sneak"
        case .sprint: "key.sprint"
        case .attack: "key.attack"
        case .use: "key.use"
        case .inventory: "key.inventory"
        case .drop: "key.drop"
        case .swapOffhand: "key.swapOffhand"
        case .pickBlock: "key.pickItem"
        case .hotbarPrevious: "pad.hotbarPrevious"
        case .hotbarNext: "pad.hotbarNext"
        case .chat: "key.chat"
        case .command: "key.command"
        case .perspective: "key.togglePerspective"
        case .playerList: "key.playerlist"
        case .hideHUD: "key.toggleGui"
        case .radialMenu: "pad.radial"
        case .screenshot: "key.screenshot"
        case .debugScreen: "key.debug.overlay"
        case .advancements: "key.advancements"
        case .social: "key.otherPlayers"
        case .friends: "key.friends"
        case .quickActions: "key.quickActions"
        case .cinematic: "key.smoothCamera"
        case .highlightPlayers: "key.spectatorOutlines"
        case .spectatorEffects: "key.toggleSpectatorShaderEffects"
        case .pause, .more: nil
        }
    }

    /// Every control in Minecraft's Controls screen that a touch screen can use. Each preset has all
    /// of them, as a button or in its More tray (TouchLayoutTests). Left out: moving (the joystick or
    /// D-pad), hotbar slots 1-9 (the hotbar), Fullscreen (iOS is always full screen), the creative
    /// toolbar's Save and Load activators (held with a number key, which touch has no way to add),
    /// Repeat recipe (inventory screens only) and the debug key combinations.
    static let official: [TouchAction] = [
        .attack, .use, .pickBlock, .jump, .sneak, .sprint, .drop, .inventory, .swapOffhand,
        .chat, .command, .playerList, .social, .friends, .advancements, .quickActions,
        .screenshot, .perspective, .cinematic, .hideHUD, .debugScreen, .highlightPlayers, .spectatorEffects,
        .pause,
    ]

    var symbol: String {
        switch self {
        case .jump: "arrow.up"
        case .sneak: "figure.walk.motion"
        case .flyDown: "arrow.down"
        case .sprint: "figure.run"
        case .attack: "hammer.fill"
        case .use: "hand.point.up.left.fill"
        case .inventory: "square.grid.3x3.fill"
        case .drop: "tray.and.arrow.down.fill"
        case .swapOffhand: "arrow.left.arrow.right"
        case .pickBlock: "eyedropper"
        case .hotbarPrevious: "chevron.left"
        case .hotbarNext: "chevron.right"
        case .chat: "bubble.left.fill"
        case .command: "terminal.fill"
        case .pause: "pause.fill"
        case .perspective: "camera.rotate.fill"
        case .playerList: "person.3.fill"
        case .hideHUD: "eye.slash.fill"
        case .radialMenu: "circle.grid.cross.fill"
        case .screenshot: "camera.fill"
        case .debugScreen: "info.circle"
        case .advancements: "rosette"
        case .social: "person.2.fill"
        case .friends: "person.crop.circle.badge.plus"
        case .quickActions: "bolt.circle.fill"
        case .cinematic: "film.fill"
        case .highlightPlayers: "person.fill.viewfinder"
        case .spectatorEffects: "eye.circle.fill"
        case .more: "ellipsis.circle.fill"
        }
    }
    /// Opens a screen, where fingers should reach the game itself.
    var opensScreen: Bool { [.inventory, .chat, .command, .pause, .advancements, .social, .friends].contains(self) }
}

enum TouchControlKind: String, Codable, Sendable { case button, joystick, dpad, hotbar }

struct TouchControl: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var kind: TouchControlKind = .button
    var action: TouchAction? = nil
    /// Centre, as fractions of the screen.
    var x = 0.5
    var y = 0.5
    /// A fraction of the screen's short side. For the hotbar, the height of a slot.
    var size = 0.11
    var opacity = 1.0
    var hidden = false
    /// Hotbar only: sit exactly over the game's own hotbar.
    var followsGame = false
    /// In the More tray: shown only while the layout's More button has it open.
    var tray = false

    var title: String {
        switch kind {
        case .joystick: "Joystick"
        case .dpad: "D-pad"
        case .hotbar: "Hotbar"
        case .button: action?.title ?? "Button"
        }
    }

    init(kind: TouchControlKind = .button, action: TouchAction? = nil, x: Double, y: Double, size: Double,
         followsGame: Bool = false, tray: Bool = false) {
        self.kind = kind
        self.action = action
        self.x = x
        self.y = y
        self.size = size
        self.followsGame = followsGame
        self.tray = tray
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(TouchControlKind.self, forKey: .kind)
        action = try c.decodeIfPresent(TouchAction.self, forKey: .action)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        x = Self.clamp(try? c.decode(Double.self, forKey: .x), 0, 1, 0.5)
        y = Self.clamp(try? c.decode(Double.self, forKey: .y), 0, 1, 0.5)
        size = Self.clamp(try? c.decode(Double.self, forKey: .size), 0.04, 0.6, 0.11)
        opacity = Self.clamp(try? c.decode(Double.self, forKey: .opacity), 0.05, 1, 1)
        hidden = (try? c.decode(Bool.self, forKey: .hidden)) ?? false
        followsGame = (try? c.decode(Bool.self, forKey: .followsGame)) ?? false
        tray = (try? c.decode(Bool.self, forKey: .tray)) ?? false
    }

    private static func clamp(_ value: Double?, _ low: Double, _ high: Double, _ fallback: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return min(max(value, low), high)
    }
}

/// Horizon's four control schemes (layout.rs `Mode::SCHEMES`): how the player moves and aims.
enum TouchScheme: String, Codable, CaseIterable, Sendable {
    case crosshair, tap, dpadTap, dpadCrosshair

    var title: String {
        switch self {
        case .crosshair: "Joystick & crosshair"
        case .tap: "Joystick & tap"
        case .dpadTap: "D-pad & tap"
        case .dpadCrosshair: "D-pad & crosshair"
        }
    }

    var usesDpad: Bool { self == .dpadTap || self == .dpadCrosshair }
}

struct TouchLayout: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    /// The preset a custom layout started from, for Reset.
    var base: String? = nil
    /// Taps and holds on the world attack and use.
    var worldGestures = true
    /// The scheme Horizon runs; nil works it out from the controls (a D-pad, attack and use buttons).
    var scheme: TouchScheme? = nil
    /// Mirrored left to right, whatever the Left-handed setting says.
    var mirrored = false
    /// The joystick appears where the thumb lands.
    var dynamicJoystick = false
    /// Pushing the joystick past its rim sprints.
    var sprintWithJoystick = false
    /// Buttons stay nearly opaque, whatever the opacity setting says.
    var solid = false
    var controls: [TouchControl]

    var isPreset: Bool { TouchLayout.presets.contains { $0.id == id } }

    /// The scheme this layout plays with.
    var effectiveScheme: TouchScheme {
        if let scheme { return scheme }
        let visible = controls.filter { !$0.hidden }
        let hasDpad = visible.contains { $0.kind == .dpad }
        let hasButtons = visible.contains { $0.action == .attack || $0.action == .use }
        return hasDpad ? (hasButtons ? .dpadCrosshair : .dpadTap) : (hasButtons ? .crosshair : .tap)
    }

    /// The one-line description the picker shows.
    var detail: String {
        if let line = TouchLayout.details[id] { return line }
        if let base, let line = TouchLayout.details[TouchLayout.resolve(base)] {
            return "Your copy of \(TouchLayout.presets.first { $0.id == TouchLayout.resolve(base) }?.name ?? "a preset"). " + line
        }
        return "Your own layout: \(effectiveScheme.title)."
    }

    init(id: String, name: String, base: String? = nil, worldGestures: Bool = true, scheme: TouchScheme? = nil,
         mirrored: Bool = false, dynamicJoystick: Bool = false, sprintWithJoystick: Bool = false, solid: Bool = false,
         controls: [TouchControl]) {
        self.id = id
        self.name = name
        self.base = base
        self.worldGestures = worldGestures
        self.scheme = scheme
        self.mirrored = mirrored
        self.dynamicJoystick = dynamicJoystick
        self.sprintWithJoystick = sprintWithJoystick
        self.solid = solid
        self.controls = controls
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = String(((try? c.decode(String.self, forKey: .name)) ?? "Layout").prefix(40))
        base = try? c.decodeIfPresent(String.self, forKey: .base)
        worldGestures = (try? c.decode(Bool.self, forKey: .worldGestures)) ?? true
        scheme = try? c.decodeIfPresent(TouchScheme.self, forKey: .scheme)
        mirrored = (try? c.decode(Bool.self, forKey: .mirrored)) ?? false
        dynamicJoystick = (try? c.decode(Bool.self, forKey: .dynamicJoystick)) ?? false
        sprintWithJoystick = (try? c.decode(Bool.self, forKey: .sprintWithJoystick)) ?? false
        solid = (try? c.decode(Bool.self, forKey: .solid)) ?? false
        controls = Array(try c.decode(LossyArray<TouchControl>.self, forKey: .controls).elements.prefix(48))
    }
}

extension TouchLayout {
    private static func b(_ action: TouchAction, _ x: Double, _ y: Double, _ size: Double = 0.1) -> TouchControl {
        TouchControl(action: action, x: x, y: y, size: size)
    }
    private static func stick(_ x: Double = 0.13, _ y: Double = 0.72, _ size: Double = 0.25) -> TouchControl {
        TouchControl(kind: .joystick, x: x, y: y, size: size)
    }
    private static func dpad(_ x: Double = 0.14, _ y: Double = 0.71, _ size: Double = 0.34) -> TouchControl {
        TouchControl(kind: .dpad, x: x, y: y, size: size)
    }
    private static var hotbar: TouchControl { TouchControl(kind: .hotbar, x: 0.5, y: 0.94, size: 0.07, followsGame: true) }
    private static var top: [TouchControl] {
        [b(.chat, 0.43, 0.055, 0.075), b(.pause, 0.5, 0.055, 0.075), b(.perspective, 0.57, 0.055, 0.075)]
    }
    private static var bag: [TouchControl] { [b(.inventory, 0.84, 0.945, 0.085), b(.drop, 0.16, 0.945, 0.085)] }
    private static var classicRight: [TouchControl] {
        [b(.jump, 0.91, 0.72, 0.135), b(.sneak, 0.81, 0.83, 0.1), b(.sprint, 0.91, 0.54, 0.09)]
    }

    /// The layout with every official control: the ones it leaves out go in its More tray, behind a
    /// More button at `more`, in a grid over the middle of the screen (clear of both thumbs, shown
    /// only while open). A D-pad's centre is its Sneak.
    func completed(more: (x: Double, y: Double) = (0.64, 0.055)) -> TouchLayout {
        var layout = self
        let visible = controls.filter { !$0.hidden && !$0.tray }
        var shown = Set(visible.compactMap(\.action))
        if shown.contains(.flyDown) || visible.contains(where: { $0.kind == .dpad }) { shown.insert(.sneak) }
        let missing = TouchAction.official.filter { !shown.contains($0) }
        guard !missing.isEmpty, !shown.contains(.more) else { return layout }
        layout.controls.append(TouchControl(action: .more, x: more.x, y: more.y, size: 0.075))
        for (i, action) in missing.enumerated() {
            layout.controls.append(TouchControl(action: action, x: Self.trayX + Double(i % Self.trayColumns) * Self.trayStep,
                                                y: Self.trayY + Double(i / Self.trayColumns) * 0.12, size: 0.07, tray: true))
        }
        return layout
    }

    static let trayColumns = 6, trayX = 0.31, trayY = 0.2, trayStep = 0.07

    /// Ids that were presets once, and the preset each one is now.
    private static let renamed = ["split": "miner"]

    /// A preset id as it is now (an old one maps to its successor); any other id unchanged.
    static func resolve(_ id: String) -> String { renamed[id] ?? id }

    /// The picker's line under each preset.
    static let details: [String: String] = [
        "joystick": "Bedrock-style: joystick, tap the world to place, hold still to mine.",
        "pvp": "Crosshair aim, a big Attack button under your thumb, and Sprint.",
        "builder": "Tap to place, a big Use button, and Pick block beside it.",
        "miner": "Crosshair aim with a large Attack button; Sneak toggles on and off.",
        "explorer": "The joystick starts wherever your thumb lands; only a few buttons.",
        "lefty": "Classic, mirrored: joystick on the right, buttons on the left.",
        "classic": "Pocket Edition style: a D-pad (tap its middle to sneak), tap to place.",
        "dpad-crosshair": "A D-pad to move, with Attack and Use buttons on the crosshair.",
        "big": "Large, solid buttons, easy for small hands and for everyone to hit.",
        "minimal": "Just move and jump: tap the world to place, hold still to mine.",
        "parkour": "Jump right under your thumb, with Sprint and Sneak beside it.",
        "tablet": "Spread out for the 12.9-inch iPad, with chat, camera and swap hands.",
    ]

    static let presets: [TouchLayout] = [
        // 1. Joystick & tap, the default (and Blockintouch's first layout, so its id stays).
        TouchLayout(id: "joystick", name: "Classic", scheme: .tap, controls: [
            stick(), hotbar,
        ] + classicRight + top + bag).completed(),
        // 2. Joystick & crosshair, compact, attack by the right thumb.
        TouchLayout(id: "pvp", name: "PvP", worldGestures: false, scheme: .crosshair, controls: [
            stick(0.12, 0.72, 0.23), b(.attack, 0.8, 0.63, 0.165), b(.use, 0.93, 0.47, 0.115),
            b(.jump, 0.92, 0.8, 0.13), b(.sprint, 0.7, 0.81, 0.095), b(.sneak, 0.07, 0.42, 0.085),
            b(.swapOffhand, 0.8, 0.41, 0.08), b(.inventory, 0.84, 0.945, 0.08), hotbar,
        ] + top).completed(),
        // 3. Joystick & tap, with a big use button.
        TouchLayout(id: "builder", name: "Builder", scheme: .tap, controls: [
            stick(), b(.use, 0.82, 0.6, 0.16), b(.attack, 0.93, 0.46, 0.11), b(.jump, 0.93, 0.74, 0.12),
            b(.flyDown, 0.83, 0.84, 0.1), b(.pickBlock, 0.725, 0.42, 0.09), hotbar,
        ] + top + bag).completed(),
        // 4. Joystick & crosshair, a large attack button.
        TouchLayout(id: "miner", name: "Miner", scheme: .crosshair, controls: [
            stick(), b(.attack, 0.81, 0.6, 0.2), b(.use, 0.94, 0.43, 0.11), b(.jump, 0.93, 0.8, 0.12),
            b(.sneak, 0.71, 0.83, 0.1), hotbar,
        ] + top + bag).completed(),
        // 5. Joystick & tap, the joystick follows the thumb.
        TouchLayout(id: "explorer", name: "Explorer", scheme: .tap, dynamicJoystick: true, controls: [
            stick(0.15, 0.7, 0.26), b(.jump, 0.91, 0.74, 0.13), b(.sprint, 0.91, 0.56, 0.09),
            b(.pause, 0.5, 0.055, 0.075), b(.inventory, 0.84, 0.945, 0.085), hotbar,
        ]).completed(),
        // 6. Classic, mirrored.
        TouchLayout(id: "lefty", name: "Left-handed", scheme: .tap, mirrored: true, controls: [
            stick(), hotbar,
        ] + classicRight + top + bag).completed(),
        // 7. D-pad & tap (its id is the old D-pad "Classic").
        TouchLayout(id: "classic", name: "D-pad Classic", scheme: .dpadTap, controls: [
            dpad(), b(.jump, 0.9, 0.76, 0.14), hotbar,
        ] + top + bag).completed(),
        // 8. D-pad & crosshair.
        TouchLayout(id: "dpad-crosshair", name: "D-pad Crosshair", scheme: .dpadCrosshair, controls: [
            dpad(), b(.attack, 0.8, 0.64, 0.14), b(.use, 0.92, 0.5, 0.13), b(.jump, 0.92, 0.78, 0.14),
            b(.sprint, 0.8, 0.83, 0.09), hotbar,
        ] + top + bag).completed(),
        // 9. Joystick & crosshair, big and solid.
        TouchLayout(id: "big", name: "Big Buttons", scheme: .crosshair, solid: true, controls: [
            stick(0.15, 0.7, 0.34), b(.attack, 0.78, 0.58, 0.22), b(.use, 0.92, 0.36, 0.18),
            b(.jump, 0.91, 0.8, 0.2), b(.sneak, 0.7, 0.82, 0.13), b(.pause, 0.5, 0.07, 0.1),
            b(.inventory, 0.93, 0.1, 0.12), hotbar,
        ]).completed(),
        // 10. Joystick & tap, the fewest buttons.
        TouchLayout(id: "minimal", name: "Minimal", scheme: .tap, controls: [
            stick(), b(.jump, 0.91, 0.76, 0.12), b(.pause, 0.5, 0.055, 0.07), b(.inventory, 0.84, 0.945, 0.08), hotbar,
        ]).completed(),
        // 11. Joystick & tap, jump by the thumb.
        TouchLayout(id: "parkour", name: "Parkour", scheme: .tap, sprintWithJoystick: true, controls: [
            stick(), b(.jump, 0.8, 0.79, 0.16), b(.sprint, 0.92, 0.63, 0.1), b(.sneak, 0.93, 0.83, 0.1), hotbar,
        ] + top + [b(.inventory, 0.84, 0.945, 0.085)]).completed(),
        // 12. Joystick & crosshair, spread out, with extras.
        TouchLayout(id: "tablet", name: "Tablet Pro", scheme: .crosshair, controls: [
            stick(0.12, 0.7, 0.24), b(.attack, 0.83, 0.6, 0.13), b(.use, 0.93, 0.46, 0.12),
            b(.jump, 0.93, 0.76, 0.13), b(.sneak, 0.83, 0.81, 0.1), b(.sprint, 0.73, 0.75, 0.09),
            b(.swapOffhand, 0.73, 0.57, 0.08), b(.debugScreen, 0.38, 0.055, 0.07), b(.chat, 0.44, 0.055, 0.07),
            b(.pause, 0.5, 0.055, 0.07), b(.perspective, 0.56, 0.055, 0.07), b(.playerList, 0.62, 0.055, 0.07),
            b(.inventory, 0.84, 0.945, 0.08), b(.drop, 0.16, 0.945, 0.08), hotbar,
        ]).completed(more: (0.68, 0.055)),
    ]
}

enum TouchStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case chunky, glass, outline, pixel, contrast
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chunky: "Blockintosh Chunky"
        case .glass: "Liquid Glass"
        case .outline: "Minimal outline"
        case .pixel: "Pixel"
        case .contrast: "High contrast"
        }
    }
}

struct TouchSettings: Codable, Equatable, Sendable {
    /// "Blockintouch overlay (beta)". Off (for now, always): no overlay, and Horizon's own touch
    /// controls run from Documents/touch-controls.json (HorizonTouchFile), so input never doubles.
    var enabled = false
    var style = TouchStyle.chunky
    /// "#RRGGBB"; nil follows the launcher's theme.
    var accent: String? = nil
    var opacity = 0.85
    var buttonScale = 1.0
    var leftHanded = false
    var sensitivity = 1.0
    var invertY = false
    var haptics = true
    var hideWithHardware = true
    /// Turns off Horizon's controller button hints, which the virtual pad would bring up.
    var hideHints = true
    /// World gestures: false is tap to attack and long press to use; true is tap to use and hold to mine.
    var tapUses = false
    /// Sprint lock: pushing the joystick past its ring, or a double tap forward, sprints until the
    /// thumb lets go.
    var sprintLock = true
    /// Sneak toggles with one tap (the game's own toggleCrouch option); off, it is held, and a
    /// double tap latches it on and off.
    var sneakToggles = false
    var defaultLayout = "joystick"
    var profileLayouts: [String: String] = [:]
    var layouts: [TouchLayout] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            if let found = try? c.decode(T.self, forKey: key) { value = found }
        }
        // The overlay isn't wired into Horizon yet: a saved `true` must not bring it back early.
        enabled = false
        get(.style, &style)
        accent = try? c.decode(String.self, forKey: .accent)
        get(.opacity, &opacity)
        get(.buttonScale, &buttonScale)
        get(.leftHanded, &leftHanded)
        get(.sensitivity, &sensitivity)
        get(.invertY, &invertY)
        get(.haptics, &haptics)
        get(.hideWithHardware, &hideWithHardware)
        get(.hideHints, &hideHints)
        get(.tapUses, &tapUses)
        get(.sprintLock, &sprintLock)
        get(.sneakToggles, &sneakToggles)
        get(.defaultLayout, &defaultLayout)
        get(.profileLayouts, &profileLayouts)
        // A preset that was renamed keeps its players.
        defaultLayout = TouchLayout.resolve(defaultLayout)
        profileLayouts = profileLayouts.mapValues(TouchLayout.resolve)
        layouts = (try? c.decode(LossyArray<TouchLayout>.self, forKey: .layouts).elements) ?? []
    }
}

/// Where controls land on a screen. The overlay and the editor use the same rules.
enum TouchGeometry {
    static func frame(_ control: TouchControl, screen: CGSize, settings: TouchSettings, pixelScale: CGFloat,
                      guiScale: Int) -> CGRect {
        if control.kind == .hotbar && control.followsGame {
            return gameHotbar(screen: screen, pixelScale: pixelScale, guiScale: guiScale)
        }
        let short = min(screen.width, screen.height)
        var side = CGFloat(control.size * settings.buttonScale) * short
        side = max(side, control.kind == .hotbar ? 30 : 40)
        let width = control.kind == .hotbar ? min(side * 9, screen.width) : side
        var x = CGFloat(settings.leftHanded && control.kind != .hotbar ? 1 - control.x : control.x) * screen.width
        var y = CGFloat(control.y) * screen.height
        x = min(max(x, width / 2), screen.width - width / 2)
        y = min(max(y, side / 2), screen.height - side / 2)
        return CGRect(x: x - width / 2, y: y - side / 2, width: width, height: side).integral
    }

    /// Vanilla's HUD hotbar: 182×22 GUI pixels at the bottom centre, at the largest GUI scale that
    /// still leaves 320×240, or the player's own `guiScale`.
    static func gameHotbar(screen: CGSize, pixelScale: CGFloat, guiScale: Int) -> CGRect {
        let width = Int(screen.width * pixelScale), height = Int(screen.height * pixelScale)
        var scale = 1
        while scale != guiScale && scale < width && scale < height
                && width / (scale + 1) >= 320 && height / (scale + 1) >= 240 {
            scale += 1
        }
        let unit = CGFloat(scale) / max(pixelScale, 1)
        let size = CGSize(width: 182 * unit, height: 22 * unit)
        return CGRect(x: (screen.width - size.width) / 2, y: screen.height - size.height, width: size.width, height: size.height)
    }
}
