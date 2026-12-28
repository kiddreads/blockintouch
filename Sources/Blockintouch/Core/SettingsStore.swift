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
        guard let data = try? Data(contentsOf: JSONStore.url(Self.file)),
              let stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let defaultData = try? JSONEncoder().encode(LauncherSettings()),
              var merged = (try? JSONSerialization.jsonObject(with: defaultData)) as? [String: Any]
        else { return }
        merged.merge(stored) { _, new in new }
        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged),
              let value = try? JSONDecoder().decode(LauncherSettings.self, from: mergedData)
        else { return }
        settings = value
    }

    func save() {
        JSONStore.write(settings, to: Self.file)
    }
}
