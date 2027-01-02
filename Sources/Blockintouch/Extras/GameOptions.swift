// options.txt: the settings worth changing before launch, and one tap of sensible values for this
// device that can be undone. Lines we don't set stay as they are.

import Foundation

enum GameOptions {
    static func file(_ instance: URL) -> URL { instance.appendingPathComponent("options.txt") }
    /// What "best settings" wrote over.
    static func undoFile(_ instance: URL) -> URL { instance.appendingPathComponent("blockintouch-best-settings.json") }

    struct Change: Codable, Equatable, Sendable {
        /// The line's value before; nil when there was no such line.
        var original: String?
        var applied: String
    }

    // MARK: Best settings

    /// Values for a device with this much memory and a screen this fast. Keys Minecraft doesn't know
    /// in some version are ignored by it.
    static func recommended(memory: UInt64, framesPerSecond: Int) -> [String: String] {
        let gigabytes = Double(memory) / 1_000_000_000
        // a "6 GB" or "8 GB" device reports a little less
        let strong = gigabytes > 7, middle = gigabytes > 5
        return [
            "renderDistance": strong ? "12" : middle ? "8" : "6",
            "simulationDistance": strong ? "8" : middle ? "6" : "5",
            "maxFps": String(max(30, min(middle ? framesPerSecond : 60, 120))),
            "graphicsMode": strong ? "1" : "0",
            "particles": strong ? "0" : "1",
            "entityShadows": middle ? "true" : "false",
            "mipmapLevels": middle ? "2" : "0",
            "biomeBlendRadius": middle ? "2" : "1",
            "enableVsync": "true",
        ]
    }

    /// Writes `values`, remembering what was there. Applying twice keeps the first originals.
    static func apply(_ values: [String: String], to instance: URL) throws {
        try FileManager.default.createDirectory(at: instance, withIntermediateDirectories: true)
        var options = try KeyValueFile(file(instance))
        var record = undoRecord(instance) ?? [:]
        for (key, value) in values {
            let current = options[key]
            if current == value { continue }
            let first = record[key].map(\.original) ?? current
            record[key] = Change(original: first, applied: value)
            options[key] = value
        }
        // the record first: without it the new values would pass for the player's
        if !record.isEmpty {
            try JSONEncoder().encode(record).write(to: undoFile(instance), options: .atomic)
        }
        try options.write()
    }

    static func undoRecord(_ instance: URL) -> [String: Change]? {
        guard let data = try? Data(contentsOf: undoFile(instance)) else { return nil }
        return try? JSONDecoder().decode([String: Change].self, from: data)
    }

    /// Puts the earlier values back. One changed since (in the game or here) is the player's newer
    /// choice and stays.
    static func undo(_ instance: URL) throws {
        guard let record = undoRecord(instance) else { return }
        var options = try KeyValueFile(file(instance))
        for (key, change) in record where options[key] == change.applied {
            options[key] = change.original
        }
        try options.write()
        try? FileManager.default.removeItem(at: undoFile(instance))
    }

    // MARK: Editing

    /// The common settings, as the launcher shows them. Nil: the game's own default (no line).
    struct Values: Equatable, Sendable {
        var renderDistance = 12
        var simulationDistance = 12
        /// 260 is "unlimited".
        var maxFps = 120
        var fancyGraphics = true
        /// 0 is automatic.
        var guiScale = 0
        /// Degrees, 30 to 110.
        var fieldOfView = 70
        /// Percent.
        var brightness = 50
        var volume = 100
        var verticalSync = true
        var autoJump = false
        var viewBobbing = true
    }

    static func read(_ instance: URL) throws -> Values {
        let options = try KeyValueFile(file(instance))
        var values = Values()
        func int(_ key: String, _ range: ClosedRange<Int>) -> Int? {
            options[key].flatMap(Int.init).map { min(max($0, range.lowerBound), range.upperBound) }
        }
        func bool(_ key: String) -> Bool? { options[key].flatMap(Bool.init) }
        func decimal(_ key: String) -> Double? {
            options[key].flatMap(Double.init).flatMap { $0.isFinite && abs($0) < 1000 ? $0 : nil }
        }
        values.renderDistance = int("renderDistance", 2...32) ?? values.renderDistance
        values.simulationDistance = int("simulationDistance", 5...32) ?? values.simulationDistance
        values.maxFps = int("maxFps", 10...260) ?? values.maxFps
        if let mode = options["graphicsMode"].flatMap(Int.init) { values.fancyGraphics = mode != 0 }
        values.guiScale = int("guiScale", 0...6) ?? values.guiScale
        // stored as -1...1 around 70 degrees
        if let fov = decimal("fov") { values.fieldOfView = min(max(Int((fov * 40 + 70).rounded()), 30), 110) }
        if let gamma = decimal("gamma") { values.brightness = min(max(Int((gamma * 100).rounded()), 0), 100) }
        if let volume = decimal("soundCategory_master") { values.volume = min(max(Int((volume * 100).rounded()), 0), 100) }
        values.verticalSync = bool("enableVsync") ?? values.verticalSync
        values.autoJump = bool("autoJump") ?? values.autoJump
        values.viewBobbing = bool("bobView") ?? values.viewBobbing
        return values
    }

    /// The lines that differ between what was read and what the player chose.
    static func changes(from old: Values, to new: Values) -> [String: String] {
        var lines: [String: String] = [:]
        if new.renderDistance != old.renderDistance { lines["renderDistance"] = String(new.renderDistance) }
        if new.simulationDistance != old.simulationDistance { lines["simulationDistance"] = String(new.simulationDistance) }
        if new.maxFps != old.maxFps { lines["maxFps"] = String(new.maxFps) }
        if new.fancyGraphics != old.fancyGraphics { lines["graphicsMode"] = new.fancyGraphics ? "1" : "0" }
        if new.guiScale != old.guiScale { lines["guiScale"] = String(new.guiScale) }
        if new.fieldOfView != old.fieldOfView { lines["fov"] = String(Double(new.fieldOfView - 70) / 40) }
        if new.brightness != old.brightness { lines["gamma"] = String(Double(new.brightness) / 100) }
        if new.volume != old.volume { lines["soundCategory_master"] = String(Double(new.volume) / 100) }
        if new.verticalSync != old.verticalSync { lines["enableVsync"] = String(new.verticalSync) }
        if new.autoJump != old.autoJump { lines["autoJump"] = String(new.autoJump) }
        if new.viewBobbing != old.viewBobbing { lines["bobView"] = String(new.viewBobbing) }
        return lines
    }

    static func write(_ lines: [String: String], to instance: URL) throws {
        guard !lines.isEmpty else { return }
        try FileManager.default.createDirectory(at: instance, withIntermediateDirectories: true)
        var options = try KeyValueFile(file(instance))
        for key in lines.keys.sorted() { options[key] = lines[key] }
        try options.write()
    }
}
