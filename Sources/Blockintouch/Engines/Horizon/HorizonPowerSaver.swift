import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Horizon's power saver. The frame limit goes through horizon-patch/power-saver.patch, so it can
/// follow Low Power Mode and heat while the game runs; everything else is written to options.txt
/// before the game starts, and taken back out when the saver is off.
enum HorizonPowerSaver {
    enum Choice: String, CaseIterable, Sendable {
        case auto, off, balanced, max

        var title: String { rawValue.capitalized }

        var summary: String {
            switch self {
            case .auto:
                return "Off normally. Balanced with iOS Low Power Mode or a hot iPad; Max when it’s very hot."
            case .off:
                return "Your own settings. Nothing is changed."
            case .balanced:
                return "Up to 60 fps (30 in menus, pause, when away, or after a minute without input). Fewer particles and a simulation distance 2 lower. Same render distance."
            case .max:
                return "Balanced, plus 40 fps (45 on 60 Hz screens), render distance 2 lower and simpler or no clouds."
            }
        }
    }

    enum Level: Sendable { case off, balanced, max }

    static func level(_ choice: Choice, lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Level {
        switch choice {
        case .off: return .off
        case .balanced: return .balanced
        case .max: return .max
        case .auto:
            if thermal == .critical { return .max }
            return lowPower || thermal == .serious ? .balanced : .off
        }
    }

    /// Frames per second in a world; 0 leaves the player's own limit. A hot iPad lowers it
    /// further. 40 divides 120 evenly, so ProMotion screens don't judder.
    static func frameCap(_ level: Level, thermal: ProcessInfo.ThermalState, refresh: Int) -> Int {
        if level == .off { return 0 }
        if thermal == .critical { return 30 }
        if level == .max || thermal == .serious { return refresh > 60 ? 40 : 45 }
        return 60
    }

    static func renderDistance(_ own: Int, level: Level) -> Int {
        min(Swift.max(level == .max ? own - 2 : own, 2), 128)
    }

    // MARK: options.txt

    /// What the saver wrote over, kept beside options.txt.
    struct Saved: Codable, Equatable {
        /// The player's line value; nil when options.txt had no such line.
        var original: String?
        var applied: String
    }

    static let savedFile = "blockintouch-power.json"

    /// Puts back what an earlier launch changed, then applies `level` to the player's own values.
    /// A value changed in the game since then is the player's new choice and stays.
    static func rewrite(_ lines: [String], saved: [String: Saved], level: Level) -> (lines: [String], saved: [String: Saved]) {
        var lines = lines
        for (key, entry) in saved where value(of: key, in: lines) == entry.applied {
            set(key, to: entry.original, in: &lines)
        }
        var kept: [String: Saved] = [:]
        guard level != .off else { return (lines, kept) }

        func change(_ key: String, default fallback: String, _ transform: (String) -> String) {
            let original = value(of: key, in: lines)
            let current = original ?? fallback
            let applied = transform(current)
            guard applied != current else { return }
            kept[key] = Saved(original: original, applied: applied)
            set(key, to: applied, in: &lines)
        }
        // Defaults and spellings are Horizon's own (options_file.rs).
        change("simulationDistance", default: "12") { text in
            Int(text).map { String(Swift.max(5, $0 - 2)) } ?? text
        }
        change("particles", default: "0") { text in
            Int(text).map { String(Swift.min(2, $0 + 1)) } ?? text
        }
        // Minecraft's own idle limit: 30 fps after a minute without input, 10 after ten.
        change("inactivityFpsLimit", default: "\"afk\"") { _ in "\"afk\"" }
        if level == .max {
            change("renderClouds", default: "\"true\"") { text in
                switch text.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) {
                case "true": return "\"fast\""
                case "fast": return "\"false\""
                default: return text
                }
            }
        }
        return (lines, kept)
    }

    static func value(of key: String, in lines: [String]) -> String? {
        lines.first { $0.hasPrefix(key + ":") }.map { String($0.dropFirst(key.count + 1)) }
    }

    static func set(_ key: String, to value: String?, in lines: inout [String]) {
        let index = lines.firstIndex { $0.hasPrefix(key + ":") }
        guard let value else {
            if let index { lines.remove(at: index) }
            return
        }
        if let index { lines[index] = key + ":" + value } else { lines.append(key + ":" + value) }
    }
}

#if canImport(UIKit)
/// Keeps Horizon's frame limit in step with Low Power Mode and the thermal state while it runs.
@MainActor
enum HorizonPowerMonitor {
    private static var observers: [NSObjectProtocol] = []

    static func start(_ choice: HorizonPowerSaver.Choice, setFrameCap: HorizonRuntime.SetFrameCap?) {
        guard observers.isEmpty, choice != .off else { return }
        guard let setFrameCap else {
            Log.notice(.horizon, "This Horizon library has no frame limit entry point; the power saver only changes options.")
            return
        }
        let refresh = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen.maximumFramesPerSecond }.max() ?? 60
        let update: @Sendable () -> Void = {
            let info = ProcessInfo.processInfo
            let thermal = info.thermalState
            let level = HorizonPowerSaver.level(choice, lowPower: info.isLowPowerModeEnabled, thermal: thermal)
            setFrameCap(Int32(HorizonPowerSaver.frameCap(level, thermal: thermal, refresh: refresh)))
        }
        // Before observing: iOS posts thermal changes only after the state has been read.
        update()
        // queue nil: the game holds the main thread, and the entry point is safe from any thread.
        observers = [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification]
            .map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in update() }
            }
    }
}
#endif

#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI

/// Horizon Setup → Horizon Settings → Power saver.
struct HorizonPowerSaverPicker: View {
    @Binding var choice: String
    @Environment(\.look) private var look

    var body: some View {
        let chosen = HorizonPowerSaver.Choice(rawValue: choice) ?? .auto
        VStack(alignment: .leading, spacing: look.s(12)) {
            Text("Power saver").font(look.font(19, .bold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(110)), spacing: look.s(8))], spacing: look.s(8)) {
                ForEach(HorizonPowerSaver.Choice.allCases, id: \.self) { option in
                    ChunkyChoice(title: option.title, selected: chosen == option) { choice = option.rawValue }
                }
            }
            LauncherNote(chosen.summary)
            LauncherNote("The frame limit follows Low Power Mode and heat while you play; the rest is set when you press Play. Your own values come back when the saver is off.")
        }
    }
}
#endif
