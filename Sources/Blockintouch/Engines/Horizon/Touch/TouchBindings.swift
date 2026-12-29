// How actions reach Horizon: its controller bindings (horizon-controller.txt in the instance's
// folder, crates/horizon-client-input/src/gamepad.rs) and the options that change what a press means.

import Foundation

struct TouchBindings {
    /// Horizon's `Button::name`s, in bit order. Bits 16-22 are paddles no iOS controller sends, so
    /// they are free for actions Horizon leaves unbound.
    private static let buttons = ["south", "east", "west", "north", "lb", "rb", "lt", "rt", "select", "start",
                                  "ls", "rs", "up", "down", "left", "right", "l4", "l5", "r4", "r5", "c", "gl", "gr"]
    /// Bound into the instance's file before launch.
    private static let spares = [("key.hotbar.1", "l4"), ("key.hotbar.2", "l5"), ("key.hotbar.5", "r4"),
                                 ("key.hotbar.8", "r5"), ("key.command", "c"), ("key.playerlist", "gl"),
                                 ("key.toggleGui", "gr")]
    private static let defaults = [
        "key.jump": "south", "key.drop": "down", "key.swapOffhand": "west", "key.inventory": "north",
        "pad.hotbarPrevious": "lb", "pad.hotbarNext": "rb", "key.use": "lt", "key.attack": "rt",
        "key.sprint": "ls", "key.sneak": "rs", "key.togglePerspective": "select", "key.pickItem": "left",
        "key.chat": "up", "pad.radial": "right",
    ]

    private var bound: [String: String] = [:]
    var sneakToggles = true
    var sprintToggles = false
    /// The pad's look speed multiplier and dead zone, to turn drags into stick tilt.
    var lookSpeed: Float = 1
    var lookDeadzone: Float = 0.12
    var invertX = false
    var invertY = false
    var guiScale = 0

    func bit(action name: String) -> Int? {
        (bound[name] ?? Self.defaults[name]).flatMap { Self.buttons.firstIndex(of: $0) }
    }

    func bit(_ action: TouchAction) -> Int? {
        let name: String
        switch action {
        case .pause: return 9   // Start, while nothing is bound to it, is Escape.
        case .jump: name = "key.jump"
        case .sneak, .flyDown: name = "key.sneak"
        case .sprint: name = "key.sprint"
        case .attack: name = "key.attack"
        case .use: name = "key.use"
        case .inventory: name = "key.inventory"
        case .drop: name = "key.drop"
        case .swapOffhand: name = "key.swapOffhand"
        case .pickBlock: name = "key.pickItem"
        case .hotbarPrevious: name = "pad.hotbarPrevious"
        case .hotbarNext: name = "pad.hotbarNext"
        case .chat: name = "key.chat"
        case .command: name = "key.command"
        case .perspective: name = "key.togglePerspective"
        case .playerList: name = "key.playerlist"
        case .hideHUD: name = "key.toggleGui"
        case .radialMenu: name = "pad.radial"
        case .screenshot: name = "key.screenshot"
        case .debugScreen: return nil
        }
        return bit(action: name)
    }

    /// The presses that select hotbar slot 1-9: its own binding, else the nearest bound slot and
    /// steps from there.
    func hotbar(_ slot: Int) -> [Int] {
        if let bit = bit(action: "key.hotbar.\(slot)") { return [bit] }
        let anchors = (1...9).compactMap { anchor -> (steps: Int, bit: Int)? in
            guard let bit = bit(action: "key.hotbar.\(anchor)") else { return nil }
            var steps = (slot - anchor + 9) % 9
            if steps > 4 { steps -= 9 }
            return (steps, bit)
        }
        guard let best = anchors.min(by: { abs($0.steps) < abs($1.steps) }),
              let step = bit(best.steps > 0 ? .hotbarNext : .hotbarPrevious) else { return [] }
        return [best.bit] + Array(repeating: step, count: abs(best.steps))
    }

    private static func lines(_ file: URL) -> [String] {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "").components(separatedBy: "\n")
    }

    private static func values(_ file: URL) -> [String: String] {
        var found: [String: String] = [:]
        for line in lines(file) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            found[line[..<colon].trimmingCharacters(in: .whitespaces)] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return found
    }

    static func load(instance: URL) -> TouchBindings {
        var result = TouchBindings()
        let pad = values(instance.appendingPathComponent("horizon-controller.txt"))
        let options = values(instance.appendingPathComponent("options.txt"))
        for (key, value) in pad where key.hasPrefix("bind_") { result.bound[String(key.dropFirst(5))] = value }
        result.sneakToggles = pad["toggleSneak"] != "false" || options["toggleCrouch"] == "true"
        result.sprintToggles = options["toggleSprint"] == "true"
        result.lookSpeed = max(min(Float(pad["lookSensitivity"] ?? "") ?? 0.5, 1), 0.05) * 2
        result.lookDeadzone = max(min(Float(pad["lookDeadzone"] ?? "") ?? 0.12, 0.9), 0)
        result.invertX = pad["invertX"] == "true"
        result.invertY = pad["invertY"] == "true"
        result.guiScale = Int(options["guiScale"] ?? "") ?? 0
        return result
    }

    /// Before the game starts: binds the spare buttons (never over the player's own choice) and
    /// turns off what would stop the virtual pad working.
    static func prepare(instance: URL, hideHints: Bool) {
        let file = instance.appendingPathComponent("horizon-controller.txt")
        var lines = Self.lines(file)
        while lines.last?.isEmpty == true { lines.removeLast() }
        // Without bindLayout Horizon takes a file for an old one and moves several bindings.
        if lines.isEmpty { lines = ["bindLayout:2"] }
        func set(_ key: String, _ value: String, onlyIfPresent: Bool = false) {
            if let index = lines.firstIndex(where: { $0.hasPrefix(key + ":") }) {
                lines[index] = "\(key):\(value)"
            } else if !onlyIfPresent {
                lines.append("\(key):\(value)")
            }
        }
        set("enabled", "true", onlyIfPresent: true)
        set("flickStick", "false", onlyIfPresent: true)
        if hideHints { set("gameplayGuide", "off") }
        for (action, button) in spares
        where !lines.contains(where: { $0.hasPrefix("bind_\(action):") || ($0.hasPrefix("bind_") && $0.hasSuffix(":" + button)) }) {
            lines.append("bind_\(action):\(button)")
        }
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }
}
