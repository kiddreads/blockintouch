// tools/touch-check (run.sh). Geometry follows horizon-patch/touch-set.patch (touch_input.rs):
// a control is a square `size` (of the height) tall, centred on its placement, mirrored for left hands.
import CoreGraphics
import Foundation

var failures: [String] = []

/// Every official action is a button or in the tray; a D-pad's centre is Sneak, Fly down sneaks.
for layout in TouchLayout.presets {
    let actions = Set(layout.controls.filter { !$0.hidden }.compactMap(\.action))
    let dpad = layout.controls.contains { $0.kind == .dpad && !$0.hidden }
    for action in TouchAction.official where !actions.contains(action) {
        if action == .sneak && (dpad || actions.contains(.flyDown)) { continue }
        failures.append("\(layout.name): no \(action.title)")
    }
    if layout.controls.contains(where: \.tray) && !actions.contains(.more) {
        failures.append("\(layout.name): a tray but no More button")
    }
}

func fmt(_ r: CGRect) -> String { String(format: "[%.3f %.3f %.3f %.3f]", r.minX, r.minY, r.maxX, r.maxY) }

struct Box { let name: String; let rect: CGRect }

/// What Horizon draws for `json` on a `screen` (points) at `pixelScale`: (always shown, tray).
func boxes(_ json: [String: Any], screen: CGSize, pixelScale: CGFloat) -> ([Box], [Box]) {
    let aspect = screen.width / screen.height
    let leftHanded = json["left_handed"] as? Bool ?? false
    func rect(_ place: [String: Any], mirror: Bool) -> CGRect {
        let center = place["center"] as! [Double]
        let size = CGFloat(place["size"] as! Double)
        var x = CGFloat(center[0])
        if mirror { x = 1 - x }
        let w = size / aspect
        return CGRect(x: x - w / 2, y: CGFloat(center[1]) - size / 2, width: w, height: size)
    }
    let names = ["move", "sprint", "jump", "sneak", "attack", "use", "chat", "pause", "settings", "inventory",
                 "debug", "perspective", "offhand", "shield"]
    let mode = ["crosshair": 0, "tap": 1, "dpad": 2][json["mode"] as! String]!
    let rows = json["layouts"] as! [[[String: Any]]]
    let visibility = json["button_visibility"] as! [Int]
    var shown: [Box] = []
    for (i, name) in names.enumerated() where name != "settings" {
        // Blockintouch never leaves a button to follow the scheme, except the joystick.
        guard visibility[i] == 1 || (name == "move" && visibility[i] == 0) else { continue }
        shown.append(Box(name: name, rect: rect(rows[mode][i], mirror: leftHanded)))
    }
    let extra = json["blockintouch"] as! [String: Any]
    var tray: [Box] = []
    for button in extra["buttons"] as! [[String: Any]] {
        let box = Box(name: button["label"] as! String, rect: rect(button["place"] as! [String: Any], mirror: leftHanded))
        if button["tray"] as! Bool { tray.append(box) } else { shown.append(box) }
    }
    if let more = extra["more"] as? [String: Any] { shown.append(Box(name: "More", rect: rect(more, mirror: leftHanded))) }
    let bar = TouchGeometry.gameHotbar(screen: screen, pixelScale: pixelScale, guiScale: 0)
    shown.append(Box(name: "hotbar", rect: CGRect(x: bar.minX / screen.width, y: bar.minY / screen.height,
                                                  width: bar.width / screen.width, height: bar.height / screen.height)))
    return (shown, tray)
}

func overlaps(_ a: [Box], _ b: [Box]?, _ label: String, dpad: Bool = false) {
    let pairs: [(Box, Box)] = b.map { b in a.flatMap { x in b.map { (x, $0) } } }
        ?? a.indices.flatMap { i in a.indices.filter { $0 > i }.map { (a[i], a[$0]) } }
    for (x, y) in pairs {
        // Horizon's D-pad has Sneak as its centre.
        if Set([x.name, y.name]) == ["move", "sneak"] && dpad { continue }
        let common = x.rect.intersection(y.rect)
        if !common.isNull && common.width > 0.001 && common.height > 0.001 {
            failures.append("\(label): \(x.name) \(fmt(x.rect)) overlaps \(y.name) \(fmt(y.rect))")
        }
    }
}

let screens: [(String, CGSize, CGFloat)] = [
    ("iPad 4:3", CGSize(width: 1024, height: 768), 2),
    ("iPhone 16:9", CGSize(width: 667, height: 375), 2),
    ("iPhone 19.5:9", CGSize(width: 852, height: 393), 3),
]
for layout in TouchLayout.presets {
    let json = HorizonTouchFile.json(for: layout, settings: TouchSettings())
    // JSON-safe (it is written with JSONSerialization).
    if !JSONSerialization.isValidJSONObject(json) { failures.append("\(layout.name): not JSON") }
    let extras = (json["blockintouch"] as! [String: Any])["buttons"] as! [[String: Any]]
    // Only actions Horizon's patch takes (it drops others), and the arrays at Horizon's lengths.
    for e in extras where !HorizonTouchFile.extraActions.contains(e["action"] as? String ?? "") {
        failures.append("\(layout.name): extra action \(e["action"] ?? "nil") isn't one Horizon knows")
    }
    if (json["button_visibility"] as? [Int])?.count != 14 || (json["layouts"] as? [[Any]])?.allSatisfy({ $0.count == 14 }) != true {
        failures.append("\(layout.name): button rows aren't Horizon's 14 controls")
    }
    let wanted = layout.controls.filter { !$0.hidden && $0.kind == .button && $0.action != .more }.count
    let built = (json["button_visibility"] as! [Int]).enumerated().filter { $0.element == 1 && $0.offset != 0 }.count
    if extras.count + built < wanted - 1 { // a D-pad's Sneak is its centre
        failures.append("\(layout.name): \(wanted) buttons, Horizon gets \(extras.count + built)")
    }
    for (screenName, size, scale) in screens {
        let (shown, tray) = boxes(json, screen: size, pixelScale: scale)
        let label = "\(layout.name) on \(screenName)"
        overlaps(shown, nil, label, dpad: json["mode"] as? String == "dpad")
        overlaps(tray, nil, label + " (tray)")
        overlaps(tray, shown, label + " (tray open)")
        for box in shown + tray where box.rect.minX < -0.001 || box.rect.maxX > 1.001 || box.rect.minY < -0.001 || box.rect.maxY > 1.001 {
            failures.append("\(label): \(box.name) is off screen")
        }
    }
}

// A pack that places its own F1 button: it lands in the top bar, over nothing.
let skin = TouchPackSkin(pictures: ["up": ["w": 1, "h": 1, "rects": ""]], f1: TouchPackF1(x: 48.5, size: 18))
for layout in TouchLayout.presets {
    for (screenName, size, scale) in screens {
        let json = HorizonTouchFile.json(for: layout, settings: TouchSettings(), pack: skin, aspect: size.width / size.height)
        if !JSONSerialization.isValidJSONObject(json) { failures.append("\(layout.name) with a pack: not JSON") }
        let (shown, tray) = boxes(json, screen: size, pixelScale: scale)
        let label = "\(layout.name) with a pack on \(screenName)"
        overlaps(shown, nil, label, dpad: json["mode"] as? String == "dpad")
        overlaps(tray, shown, label + " (tray open)")
    }
}

// Settings gone bad (NaN or infinity, which JSONSerialization raises on) still give a file it can write.
var broken = TouchSettings()
broken.buttonScale = .nan
broken.opacity = .infinity
broken.sensitivity = .nan
for layout in TouchLayout.presets where !JSONSerialization.isValidJSONObject(HorizonTouchFile.json(for: layout, settings: broken)) {
    failures.append("\(layout.name): NaN settings make a file JSONSerialization can't write")
}

if failures.isEmpty {
    print("touch-check: \(TouchLayout.presets.count) presets, \(TouchAction.official.count) controls each, no overlaps on \(screens.count) screens")
} else {
    failures.forEach { print("FAIL", $0) }
    exit(1)
}
