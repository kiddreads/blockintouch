// Ultimate Client's settings for Horizon: ultimate-client.json in a profile's game folder. The game
// (horizon-patch/ultimate.patch) reads it at start and writes it from its pause-menu page; Horizon
// Setup edits the same file before a launch. Keys this file doesn't know are kept as they are.

import Foundation

@MainActor
final class HorizonClientFeatures: ObservableObject {
    nonisolated static let fileName = "ultimate-client.json"

    /// A corner HUD: its key in the file and its name.
    struct Hud: Identifiable {
        let key: String
        let title: String
        /// Where it goes when switched on here.
        let home: String
        var id: String { key }
    }

    static let huds: [Hud] = [
        Hud(key: "fps", title: "FPS", home: "top_left"),
        Hud(key: "coordinates", title: "Coordinates", home: "top_left"),
        Hud(key: "cps", title: "CPS", home: "top_left"),
        Hud(key: "ping", title: "Ping", home: "top_left"),
        Hud(key: "server_address", title: "Server address", home: "top_left"),
        Hud(key: "speed", title: "Speed", home: "top_left"),
        Hud(key: "combo", title: "Combo counter", home: "top_left"),
        Hud(key: "saturation", title: "Saturation", home: "top_left"),
        Hud(key: "day_counter", title: "Day counter", home: "top_right"),
        Hud(key: "clock", title: "Clock", home: "top_right"),
        Hud(key: "session_time", title: "Session time", home: "top_right"),
        Hud(key: "armor_status", title: "Armor status", home: "bottom_right"),
        Hud(key: "held_item_counter", title: "Held item counter", home: "bottom_right"),
        Hud(key: "arrow_counter", title: "Arrow counter", home: "bottom_right"),
    ]

    static let corners: [(key: String, title: String)] = [
        ("top_left", "Top left"), ("top_right", "Top right"),
        ("bottom_left", "Bottom left"), ("bottom_right", "Bottom right"),
    ]

    static let shapes: [(key: String, title: String)] = [
        ("cross", "Cross"), ("circle", "Circle"), ("dot", "Dot"), ("t", "T"),
    ]

    static let colors = ["White", "Grey", "Yellow", "Gold", "Green", "Aqua", "Blue", "Pink", "Red", "Black"]

    @Published private(set) var folder: URL?
    @Published private var values: [String: Any] = [:]

    /// Reads the file of `folder` (a profile's game folder), or starts empty.
    func load(_ folder: URL?) {
        self.folder = folder
        values = folder.flatMap { Self.read(in: $0) } ?? [:]
    }

    nonisolated static func read(in folder: URL) -> [String: Any]? {
        let url = folder.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }

    private func save() {
        guard let folder else { return }
        Self.write(values, in: folder)
    }

    nonisolated static func write(_ values: [String: Any], in folder: URL) {
        var values = values
        values["version"] = values["version"] ?? 1
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appendingPathComponent(fileName), options: .atomic)
    }

    /// Called at each launch: the device's offset from UTC, for the Clock HUD.
    nonisolated static func stampClock(in folder: URL) {
        var values = read(in: folder) ?? [:]
        let minutes = TimeZone.current.secondsFromGMT() / 60
        if values["clock.utc_offset"] as? Int == minutes { return }
        values["clock.utc_offset"] = minutes
        write(values, in: folder)
    }

    func bool(_ key: String, _ fallback: Bool) -> Bool {
        (values[key] as? Bool) ?? (values[key] as? NSNumber)?.boolValue ?? fallback
    }

    func int(_ key: String, _ fallback: Int) -> Int {
        (values[key] as? NSNumber)?.intValue ?? fallback
    }

    func double(_ key: String, _ fallback: Double) -> Double {
        (values[key] as? NSNumber)?.doubleValue ?? fallback
    }

    func string(_ key: String, _ fallback: String) -> String {
        (values[key] as? String) ?? fallback
    }

    func set(_ key: String, _ value: Any) {
        values[key] = value
        save()
    }

    // MARK: Bindings for the panel

    func place(_ hud: Hud) -> String {
        let value = values["hud." + hud.key]
        if let on = value as? Bool { return on ? hud.home : "off" }
        return (value as? String) ?? "off"
    }

    func setPlace(_ hud: Hud, _ place: String) { set("hud." + hud.key, place) }
}
