// The touch controls' own settings file (touchpad.json beside the launcher's state).

import Combine
import Foundation

@MainActor
final class TouchStore: ObservableObject {
    static let shared = TouchStore()
    private static let file = "touchpad.json"

    @Published var settings: TouchSettings { didSet { if settings != oldValue { JSONStore.write(settings, to: Self.file) } } }

    private init() {
        settings = JSONStore.read(TouchSettings.self, from: Self.file) ?? TouchSettings()
    }

    var layouts: [TouchLayout] { TouchLayout.presets + settings.layouts }

    func layout(_ id: String) -> TouchLayout {
        layouts.first { $0.id == id } ?? TouchLayout.presets[0]
    }

    /// This profile's choice, else the profile's own `touchLayout` option, else the default.
    func layoutID(for profile: GameProfile?) -> String {
        let choice = profile.flatMap { settings.profileLayouts[$0.id.uuidString] ?? $0.options["touchLayout"] }
        if let choice, layouts.contains(where: { $0.id == choice }) { return choice }
        return layout(settings.defaultLayout).id
    }

    /// Saves an edited layout. A preset stays as it is: the edit becomes a copy, whose id returns.
    @discardableResult
    func save(_ layout: TouchLayout) -> String {
        var layout = layout
        if layout.isPreset {
            layout.base = layout.id
            layout.id = UUID().uuidString
            layout.name = unusedName(layout.name + " (mine)")
        }
        if let index = settings.layouts.firstIndex(where: { $0.id == layout.id }) {
            settings.layouts[index] = layout
        } else {
            settings.layouts.append(layout)
        }
        return layout.id
    }

    @discardableResult
    func duplicate(_ layout: TouchLayout) -> TouchLayout {
        var copy = layout
        copy.base = layout.isPreset ? layout.id : layout.base
        copy.id = UUID().uuidString
        copy.name = unusedName(layout.name + " copy")
        settings.layouts.append(copy)
        return copy
    }

    func rename(_ id: String, to name: String) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !name.isEmpty, let index = settings.layouts.firstIndex(where: { $0.id == id }) else { return }
        settings.layouts[index].name = name
    }

    func delete(_ id: String) {
        var next = settings
        next.layouts.removeAll { $0.id == id }
        next.profileLayouts = next.profileLayouts.filter { $0.value != id }
        if next.defaultLayout == id { next.defaultLayout = TouchLayout.presets[0].id }
        settings = next
    }

    /// A custom layout goes back to the preset it came from.
    func reset(_ id: String) {
        guard let index = settings.layouts.firstIndex(where: { $0.id == id }),
              let base = TouchLayout.presets.first(where: { $0.id == settings.layouts[index].base }) else { return }
        settings.layouts[index].controls = base.controls
        settings.layouts[index].worldGestures = base.worldGestures
    }

    func export(_ layout: TouchLayout) throws -> URL {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent(Files.safeName(layout.name, fallback: "Layout") + ".touchlayout.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(layout).write(to: file, options: .atomic)
        return file
    }

    func importLayout(from url: URL) throws {
        let wrong = BlockintouchError.message("That isn't a touch layout.")
        let data = try Files.reading(url) { source in
            guard Files.size(source) < 1_000_000 else { throw wrong }
            return try Data(contentsOf: source)
        }
        guard var layout = try? JSONDecoder().decode(TouchLayout.self, from: data), !layout.controls.isEmpty else { throw wrong }
        layout.id = UUID().uuidString
        layout.name = unusedName(layout.name)
        settings.layouts.append(layout)
    }

    private func unusedName(_ wanted: String) -> String {
        let taken = Set(layouts.map(\.name))
        var name = wanted
        var n = 2
        while taken.contains(name) {
            name = "\(wanted) \(n)"
            n += 1
        }
        return name
    }
}
