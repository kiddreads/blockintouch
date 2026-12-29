import Foundation
import SwiftUI

/// Launcher settings, persisted to AppPaths.state/settings.json.
@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings = LauncherSettings()
    private static let file = "settings.json"

    init() {}

    /// Stored keys are laid over the defaults, so a settings file from an older build still loads.
    func load() {
        let stored = JSONStore.read(Self.file, schema: LauncherSettings.schema, step: Self.migrate) { object in
            let defaults = try JSONEncoder().encode(LauncherSettings())
            var merged = try JSONSerialization.jsonObject(with: defaults) as? [String: Any] ?? [:]
            merged.merge(object) { _, new in new }
            return try JSONStore.decode(LauncherSettings.self, fromJSON: merged)
        }
        guard var value = stored else { return }
        value.schemaVersion = LauncherSettings.schema
        settings = value
    }

    /// One step per schema version. v0 (no schemaVersion) has the same keys as v1.
    private nonisolated static func migrate(_ version: Int, _ json: Any) -> Any? {
        version == 0 ? json : nil
    }

    func save() {
        JSONStore.write(settings, to: Self.file)
    }
}
