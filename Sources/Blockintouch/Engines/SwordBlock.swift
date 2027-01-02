// The sword-block button for Minecraft 1.8.9 and older, in Classic Java and Geode. The game's JVM
// gets a small agent (tools/swordblock) that says when a sword is held; the core shows the button.

import Foundation
import SwiftUI

enum SwordBlock {
    static let key = "swordBlockButton"
    private static let agentName = "blockintouch-sword.jar"

    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Call before a launch. `versionID` is what's launched (a loader has its own); `libs` is the
    /// core's folder of jars.
    static func prepare(versionID: String, store: URL, libs: String) {
        // The JVM reads this variable itself, so the player's Java arguments stay as they are.
        let variable = "JAVA_TOOL_OPTIONS"
        let agent = libs + "/" + agentName
        if isOn, swordsBlock(in: gameVersion(versionID, store: store)), FileManager.default.fileExists(atPath: agent) {
            let option = "-javaagent:" + agent
            setenv(variable, option.contains(" ") ? "\"\(option)\"" : option, 1)
        } else if let set = getenv(variable), String(cString: set).contains(agentName) {
            unsetenv(variable)
        }
    }

    /// The Minecraft version under a loader's or installer's version: what its JSON inherits from.
    static func gameVersion(_ versionID: String, store: URL) -> String {
        var id = versionID
        for _ in 0..<4 {
            let json = store.appendingPathComponent("versions/\(id)/\(id).json")
            guard let data = try? Data(contentsOf: json),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let parent = object["inheritsFrom"] as? String else { break }
            id = parent
        }
        return id
    }

    /// Beta 1.8 to 1.8.9, releases and snapshots. Later versions block with shields.
    static func swordsBlock(in version: String) -> Bool {
        func number(_ text: Substring) -> Int? { Int(text.prefix { $0.isNumber }) }
        if version.hasPrefix("b1.") { return (number(version.dropFirst(3)) ?? 0) >= 8 }
        if version.hasPrefix("1.") { return number(version.dropFirst(2)).map { $0 <= 8 } ?? false }
        // snapshots, such as 14w34a; 1.9's began with 15w31a
        let parts = version.split(separator: "w")
        guard parts.count == 2, parts[0].count == 2, let year = Int(parts[0]), let week = number(parts[1]) else { return false }
        return (year, week) < (15, 31)
    }
}

struct SwordBlockToggle: View {
    @AppStorage(SwordBlock.key) private var isOn = true

    var body: some View {
        ChunkyToggle(title: "Sword block button", detail: "Shows while you hold a sword in Minecraft 1.8.9 and older.", isOn: $isOn)
    }
}
