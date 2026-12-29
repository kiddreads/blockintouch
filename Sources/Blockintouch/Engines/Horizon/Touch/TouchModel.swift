// Touch layouts and settings: plain values shared by the in-game overlay and the launcher's editor.

import CoreGraphics
import Foundation

/// What a button does. How it reaches Horizon is TouchBindings' business, so an action with no pad
/// button yet can later go to a C function of its own.
enum TouchAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case jump, sneak, flyDown, sprint, attack, use, inventory, drop, swapOffhand, pickBlock
    case hotbarPrevious, hotbarNext, chat, command, pause, perspective, playerList, hideHUD, radialMenu
    case screenshot, debugScreen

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
        }
    }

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
        }
    }

    /// False when Horizon can't hear it from a pad: offered nowhere.
    var isMapped: Bool { self != .screenshot && self != .debugScreen }
    /// Opens a screen, where fingers should reach the game itself.
    var opensScreen: Bool { [.inventory, .chat, .command, .pause].contains(self) }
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

    var title: String {
        switch kind {
        case .joystick: "Joystick"
        case .dpad: "D-pad"
        case .hotbar: "Hotbar"
        case .button: action?.title ?? "Button"
        }
    }

    init(kind: TouchControlKind = .button, action: TouchAction? = nil, x: Double, y: Double, size: Double,
         followsGame: Bool = false) {
        self.kind = kind
        self.action = action
        self.x = x
        self.y = y
        self.size = size
        self.followsGame = followsGame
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
    }

    private static func clamp(_ value: Double?, _ low: Double, _ high: Double, _ fallback: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return min(max(value, low), high)
    }
}

struct TouchLayout: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    /// The preset a custom layout started from, for Reset.
    var base: String? = nil
    /// Taps and holds on the world attack and use.
    var worldGestures = true
    var controls: [TouchControl]

    var isPreset: Bool { TouchLayout.presets.contains { $0.id == id } }

    init(id: String, name: String, base: String? = nil, worldGestures: Bool = true, controls: [TouchControl]) {
        self.id = id
        self.name = name
        self.base = base
        self.worldGestures = worldGestures
        self.controls = controls
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = String(((try? c.decode(String.self, forKey: .name)) ?? "Layout").prefix(40))
        base = try? c.decodeIfPresent(String.self, forKey: .base)
        worldGestures = (try? c.decode(Bool.self, forKey: .worldGestures)) ?? true
        controls = Array(try c.decode(LossyArray<TouchControl>.self, forKey: .controls).elements.prefix(48))
    }
}

extension TouchLayout {
    private static func b(_ action: TouchAction, _ x: Double, _ y: Double, _ size: Double = 0.1) -> TouchControl {
        TouchControl(action: action, x: x, y: y, size: size)
    }
    private static var stick: TouchControl { TouchControl(kind: .joystick, x: 0.13, y: 0.72, size: 0.25) }
    private static var hotbar: TouchControl { TouchControl(kind: .hotbar, x: 0.5, y: 0.94, size: 0.07, followsGame: true) }
    private static var top: [TouchControl] {
        [b(.chat, 0.43, 0.055, 0.075), b(.pause, 0.5, 0.055, 0.075), b(.perspective, 0.57, 0.055, 0.075)]
    }
    private static var bag: [TouchControl] { [b(.inventory, 0.775, 0.945, 0.085), b(.drop, 0.225, 0.945, 0.085)] }

    static let presets: [TouchLayout] = [
        TouchLayout(id: "joystick", name: "Joystick", controls: [
            stick, b(.jump, 0.91, 0.72, 0.135), b(.sneak, 0.81, 0.83, 0.1), b(.sprint, 0.91, 0.54, 0.09), hotbar,
        ] + top + bag),
        TouchLayout(id: "classic", name: "Classic", controls: [
            TouchControl(kind: .dpad, x: 0.14, y: 0.71, size: 0.34),
            b(.attack, 0.8, 0.72, 0.12), b(.use, 0.8, 0.54, 0.12), b(.sneak, 0.92, 0.72, 0.11),
            b(.sprint, 0.92, 0.54, 0.09), hotbar,
        ] + top + bag),
        TouchLayout(id: "split", name: "Split", worldGestures: false, controls: [
            stick, b(.attack, 0.8, 0.65, 0.135), b(.use, 0.92, 0.55, 0.125), b(.jump, 0.92, 0.77, 0.125),
            b(.sneak, 0.81, 0.84, 0.095), b(.sprint, 0.7, 0.8, 0.085), hotbar,
        ] + top + bag),
        TouchLayout(id: "pvp", name: "PvP", worldGestures: false, controls: [
            stick, b(.attack, 0.83, 0.66, 0.175), b(.use, 0.94, 0.49, 0.12), b(.jump, 0.93, 0.8, 0.135),
            b(.sprint, 0.73, 0.82, 0.095), b(.sneak, 0.07, 0.45, 0.085), b(.hotbarPrevious, 0.73, 0.54, 0.09),
            b(.hotbarNext, 0.9, 0.33, 0.09), b(.swapOffhand, 0.78, 0.39, 0.085), hotbar,
        ] + top + bag),
        TouchLayout(id: "builder", name: "Builder", controls: [
            stick, b(.use, 0.82, 0.63, 0.14), b(.attack, 0.93, 0.52, 0.12), b(.jump, 0.93, 0.72, 0.12),
            b(.flyDown, 0.82, 0.83, 0.1), b(.pickBlock, 0.72, 0.5, 0.09), hotbar,
        ] + top + bag),
        TouchLayout(id: "minimal", name: "Minimal", controls: [
            stick, b(.jump, 0.91, 0.76, 0.12), b(.pause, 0.5, 0.055, 0.07), b(.inventory, 0.775, 0.945, 0.08), hotbar,
        ]),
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
        get(.defaultLayout, &defaultLayout)
        get(.profileLayouts, &profileLayouts)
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
