// The keys a Java game listens to, as GLFW numbers, from its own options.txt: old versions store
// LWJGL 2 numbers ("17"), newer ones names ("key.keyboard.w"). No app-only types here, so
// tools/engine-touch-check runs this exact code on a Mac.

import Foundation

/// A keyboard key (GLFW code) or a mouse button (0 left, 1 right, 2 middle).
enum JavaPress: Equatable, Sendable {
    case key(Int)
    case mouse(Int)

    var json: [String: Int] {
        switch self {
        case .key(let code): ["key": code]
        case .mouse(let button): ["mouse": button]
        }
    }
}

struct JavaKeys: Sendable {
    /// The lines of options.txt that bind a key, by mapping name; nil for one the player unbound.
    private var chosen: [String: JavaPress?] = [:]
    /// The game's own Toggle Crouch and Toggle Sprint: a press flips, so the button only taps.
    var toggleCrouch = false
    var toggleSprint = false

    /// Vanilla's defaults. A mapping with none here (Cinematic camera, say) has no button until the
    /// player binds it.
    static let defaults: [String: JavaPress] = {
        var keys: [String: JavaPress] = [
            "key.forward": .key(87), "key.left": .key(65), "key.back": .key(83), "key.right": .key(68),
            "key.jump": .key(32), "key.sneak": .key(340), "key.sprint": .key(341),
            "key.attack": .mouse(0), "key.use": .mouse(1), "key.pickItem": .mouse(2),
            "key.inventory": .key(69), "key.drop": .key(81), "key.swapOffhand": .key(70),
            "key.chat": .key(84), "key.command": .key(47), "key.playerlist": .key(258),
            "key.otherPlayers": .key(80), "key.advancements": .key(76), "key.quickActions": .key(71),
            "key.screenshot": .key(291), "key.togglePerspective": .key(294), "key.toggleGui": .key(290),
            "key.debug.overlay": .key(292), "key.toggleSpectatorShaderEffects": .key(293),
        ]
        for slot in 1...9 { keys["key.hotbar.\(slot)"] = .key(48 + slot) }
        return keys
    }()

    /// Other names options.txt has had for a mapping.
    private static let aliases = ["key.otherPlayers": ["key.socialInteractions"],
                                  "key.swapOffhand": ["key.swapHands"]]

    init() {}

    init(options: String) {
        for line in options.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon])
            // Forge adds ":CONTROL" and the like after the key.
            let value = line[line.index(after: colon)...].split(separator: ":").first.map(String.init) ?? ""
            if name == "toggleCrouch" {
                toggleCrouch = value == "true"
            } else if name == "toggleSprint" {
                toggleSprint = value == "true"
            } else if name.hasPrefix("key_") {
                if Self.isUnbound(value) {
                    chosen[String(name.dropFirst(4))] = .some(nil)
                } else if let press = Self.parse(value) {
                    chosen[String(name.dropFirst(4))] = .some(press)
                }
            }
        }
    }

    static func load(_ options: URL?) -> JavaKeys {
        guard let options, let text = try? String(contentsOf: options, encoding: .utf8) else { return JavaKeys() }
        return JavaKeys(options: text)
    }

    /// What to send for `mapping`; nil when the game has no key for it.
    subscript(mapping: String) -> JavaPress? {
        for name in [mapping] + (Self.aliases[mapping] ?? []) {
            if let found = chosen[name] { return found }
        }
        return Self.defaults[mapping]
    }

    private static func isUnbound(_ value: String) -> Bool { value == "0" || value == "key.keyboard.unknown" }

    static func parse(_ value: String) -> JavaPress? {
        if let number = Int(value) {
            // LWJGL 2: mouse buttons are 100 below zero.
            if number < 0 { return (0...7).contains(number + 100) ? .mouse(number + 100) : nil }
            return lwjgl2[number].map { .key($0) }
        }
        if value.hasPrefix("key.mouse.") {
            let button = String(value.dropFirst("key.mouse.".count))
            if let named = ["left": 0, "right": 1, "middle": 2][button] { return .mouse(named) }
            return Int(button).flatMap { (4...8).contains($0) ? .mouse($0 - 1) : nil }
        }
        guard value.hasPrefix("key.keyboard.") else { return nil }
        let name = String(value.dropFirst("key.keyboard.".count))
        if let code = named[name] { return .key(code) }
        if name.count == 1, let c = name.uppercased().unicodeScalars.first,
           ("A"..."Z").contains(c) || ("0"..."9").contains(c) {
            return .key(Int(c.value))
        }
        if name.hasPrefix("f"), let n = Int(name.dropFirst()), (1...25).contains(n) { return .key(289 + n) }
        if name.hasPrefix("keypad."), let n = Int(name.dropFirst(7)), (0...9).contains(n) { return .key(320 + n) }
        return nil
    }

    /// GLFW's codes by the game's key names.
    private static let named: [String: Int] = [
        "space": 32, "apostrophe": 39, "comma": 44, "minus": 45, "period": 46, "slash": 47, "semicolon": 59,
        "equal": 61, "left.bracket": 91, "backslash": 92, "right.bracket": 93, "grave.accent": 96,
        "world.1": 161, "world.2": 162, "escape": 256, "enter": 257, "tab": 258, "backspace": 259,
        "insert": 260, "delete": 261, "right": 262, "left": 263, "down": 264, "up": 265, "page.up": 266,
        "page.down": 267, "home": 268, "end": 269, "caps.lock": 280, "scroll.lock": 281, "num.lock": 282,
        "print.screen": 283, "pause": 284, "keypad.decimal": 330, "keypad.divide": 331,
        "keypad.multiply": 332, "keypad.subtract": 333, "keypad.add": 334, "keypad.enter": 335,
        "keypad.equal": 336, "left.shift": 340, "left.control": 341, "left.alt": 342, "left.win": 343,
        "right.shift": 344, "right.control": 345, "right.alt": 346, "right.win": 347, "menu": 348,
    ]

    /// LWJGL 2's key numbers as GLFW's codes.
    private static let lwjgl2: [Int: Int] = {
        var map: [Int: Int] = [
            1: 256, 11: 48, 12: 45, 13: 61, 14: 259, 15: 258, 26: 91, 27: 93, 28: 257, 29: 341, 39: 59,
            40: 39, 41: 96, 42: 340, 43: 92, 51: 44, 52: 46, 53: 47, 54: 344, 55: 332, 56: 342, 57: 32,
            58: 280, 69: 282, 70: 281, 71: 327, 72: 328, 73: 329, 74: 333, 75: 324, 76: 325, 77: 326,
            78: 334, 79: 321, 80: 322, 81: 323, 82: 320, 83: 330, 87: 300, 88: 301, 156: 335, 157: 345,
            181: 331, 184: 346, 199: 268, 200: 265, 201: 266, 203: 263, 205: 262, 207: 269, 208: 264,
            209: 267, 210: 260, 211: 261,
        ]
        for n in 2...10 { map[n] = 47 + n } // 1 to 9
        for n in 59...68 { map[n] = 231 + n } // F1 to F10
        for (start, letters) in [(16, "QWERTYUIOP"), (30, "ASDFGHJKL"), (44, "ZXCVBNM")] {
            for (i, c) in letters.unicodeScalars.enumerated() { map[start + i] = Int(c.value) }
        }
        return map
    }()
}
