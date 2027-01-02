// Checks the touch file written for Classic Java and Geode: the keys read from options.txt, and that
// every preset and setting gives controls tools/touch-native can play. Writes the files the native
// checks load into the folder given as the only argument.

import Foundation

var failures = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    if !ok { failures += 1; print("FAIL: \(what())") }
}

// MARK: options.txt

let old = JavaKeys(options: """
version:1343
key_key.forward:17
key_key.jump:57
key_key.sneak:42
key_key.sprint:29
key_key.attack:-100
key_key.use:-99
key_key.drop:16
key_key.inventory:18
key_key.chat:0
key_key.hotbar.9:10
""")
check(old["key.forward"] == .key(87), "LWJGL 2: W")
check(old["key.jump"] == .key(32), "LWJGL 2: space")
check(old["key.sneak"] == .key(340), "LWJGL 2: left shift")
check(old["key.sprint"] == .key(341), "LWJGL 2: left control")
check(old["key.attack"] == .mouse(0), "LWJGL 2: left button")
check(old["key.use"] == .mouse(1), "LWJGL 2: right button")
check(old["key.drop"] == .key(81), "LWJGL 2: Q")
check(old["key.inventory"] == .key(69), "LWJGL 2: E")
check(old["key.chat"] == nil, "LWJGL 2: unbound")
check(old["key.hotbar.9"] == .key(57), "LWJGL 2: 9")
check(old["key.hotbar.1"] == .key(49), "a missing line keeps the default")

let new = JavaKeys(options: """
key_key.forward:key.keyboard.up
key_key.sneak:key.keyboard.right.shift
key_key.attack:key.keyboard.r
key_key.use:key.mouse.4
key_key.drop:key.keyboard.unknown
key_key.sprint:key.keyboard.left.alt:CONTROL
key_key.screenshot:key.keyboard.f12
key_key.socialInteractions:key.keyboard.o
toggleCrouch:true
toggleSprint:false
""")
check(new["key.forward"] == .key(265), "arrow key")
check(new["key.sneak"] == .key(344), "right shift")
check(new["key.attack"] == .key(82), "attack on a key")
check(new["key.use"] == .mouse(3), "side button")
check(new["key.drop"] == nil, "unbound")
check(new["key.sprint"] == .key(342), "Forge's modifier")
check(new["key.screenshot"] == .key(301), "F12")
check(new["key.otherPlayers"] == .key(79), "older name")
check(new.toggleCrouch && !new.toggleSprint, "toggle options")

// MARK: The file

let out = URL(fileURLWithPath: CommandLine.arguments[1])
func buttons(_ file: [String: Any]) -> [[String: Any]] { file["buttons"] as? [[String: Any]] ?? [] }
func write(_ file: [String: Any], _ name: String) {
    let data = try! JSONSerialization.data(withJSONObject: file, options: [.sortedKeys])
    try! data.write(to: out.appendingPathComponent(name + ".json"))
}

var variants: [(String, TouchSettings)] = [("defaults", TouchSettings())]
var s = TouchSettings(); s.leftHanded = true; s.buttonScale = 2; s.opacity = 1; s.crosshairAim = true
variants.append(("left-handed, large, crosshair", s))
s = TouchSettings(); s.sprintLock = false; s.sneakToggles = true; s.sprintToggles = true; s.bedrockToggles = false
s.topButtons = true; s.f1Button = true; s.buttonScale = .nan; s.sensitivity = .infinity
variants.append(("toggles and bad numbers", s))

for preset in TouchLayout.presets {
    for (label, settings) in variants {
        for aspect in [4.0 / 3, 2.17] {
            let file = JavaTouchFile.json(for: preset, settings: settings, keys: JavaKeys(), aspect: aspect)
            let name = "\(preset.id), \(label)"
            check(JSONSerialization.isValidJSONObject(file), "\(name): not JSON")
            let list = buttons(file)
            check(!list.isEmpty, "\(name): no buttons")
            for button in list {
                let role = button["role"] as? String ?? ""
                check(["hold", "act", "sneak", "sprint", "type", "pause", "previous", "next", "more"].contains(role), "\(name): role \(role)")
                check(button["press"] != nil || ["more", "previous", "next"].contains(role), "\(name): \(button["name"] ?? "?") sends nothing")
                for field in ["x", "y", "size", "alpha"] {
                    let v = button[field] as? Double ?? -1
                    check(v >= 0 && v <= 1, "\(name): \(button["name"] ?? "?") \(field) = \(v)")
                }
            }
            let hasTray = list.contains { $0["tray"] as? Bool == true }
            check(hasTray == list.contains { $0["role"] as? String == "more" }, "\(name): More without a tray, or a tray without More")
            if preset.tapAim {
                check(list.contains { $0["name"] as? String == "key.use" && $0["tray"] as? Bool == false }, "\(name): tap aim without a Use button")
            }
            check((file["keys"] as? [String: Any])?["hotbar"] != nil, "\(name): no hotbar keys")
        }
    }
}

func file(_ id: String, _ settings: TouchSettings = TouchSettings(), keys: JavaKeys = JavaKeys()) -> [String: Any] {
    JavaTouchFile.json(for: TouchLayout.presets.first { $0.id == id }!, settings: settings, keys: keys, aspect: 1180.0 / 820)
}
check(file("joystick")["sprintDrag"] as? String == "far", "sprint when dragged far is the default")
check(file("joystick")["aimOnly"] as? Bool == false, "Classic aims by tapping")
check(file("crosshair")["aimOnly"] as? Bool == true, "Crosshair aims with the crosshair")
var ring = TouchSettings(); ring.sprintFar = false
check(file("joystick", ring)["sprintDrag"] as? String == "ring", "past the ring")
ring.sprintLock = false
check(file("joystick", ring)["sprintDrag"] as? String == "off", "off")
check(file("joystick", keys: new)["sneak"] as? String == "game", "the game's Toggle Crouch")
var toggled = TouchSettings(); toggled.sneakToggles = true
check(file("joystick", toggled)["sneak"] as? String == "toggle", "Sneak set to Toggle")
check(!buttons(file("joystick", keys: new)).contains { $0["name"] as? String == "key.drop" }, "a button for an unbound key")
var mirrored = TouchSettings(); mirrored.leftHanded = true
let left = file("joystick", mirrored)["pad"] as! [String: Any], right = file("joystick")["pad"] as! [String: Any]
check(abs((left["x"] as! Double) + (right["x"] as! Double) - 1) < 1e-9, "left-handed mirrors the pad")

// A pack's pictures and the pixel art's icons ride along.
let skin = TouchPackSkin(pictures: ["key.jump": ["w": 2, "h": 2, "rects": "00000202ffff0000"],
                                    "stick.knob": ["w": 1, "h": 1, "rects": "00000101ff00ff00"]], f1: nil)
let packed = JavaTouchFile.json(for: TouchLayout.presets.first { $0.id == "crosshair" }!, settings: TouchSettings(),
                                keys: JavaKeys(), pack: skin, icons: ["key.jump": ["#.", ".#"]], aspect: 1180.0 / 820)
check(packed["pack"] != nil && packed["look"] as? String == "dark", "a pack's pictures, dark plates for the rest")

// With the app's own icons, as the app writes it (these are the pictures to look at).
for id in ["joystick", "crosshair", "bedrock-dpad"] {
    let file = JavaTouchFile.json(for: TouchLayout.presets.first { $0.id == id }!, settings: TouchSettings(),
                                  keys: JavaKeys(), icons: TouchPixelArt.engineIcons, aspect: 1180.0 / 820)
    if file["look"] != nil {
        for name in ["key.jump", "key.sneak", "pause", "more"] {
            check((file["icons"] as? [String: [String]])?[name] != nil, "\(id): no icon for \(name)")
        }
    }
    write(file, id)
}
write(packed, "pack")

print(failures == 0 ? "converter: ok" : "converter: \(failures) failures")
exit(failures == 0 ? 0 : 1)
