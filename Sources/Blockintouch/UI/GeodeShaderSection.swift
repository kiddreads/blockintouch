// The "Use Geode shader" switch of a Geode installation, with its level.

import SwiftUI

struct GeodeShaderSection: View {
    let minecraft: String
    let loader: String
    let renderer: String
    /// The installation's folder, nil before it is made.
    let instance: URL?
    @Binding var isOn: Bool
    @Binding var level: String
    @Environment(\.look) private var look

    var body: some View {
        if !minecraft.isEmpty {
            let support = GeodeShader.support(minecraft: minecraft, loader: loader, renderer: renderer, instance: instance)
            let possible = if case .unavailable = support { false } else { true }
            ChunkyToggle(title: "Use Geode shader",
                         detail: "Nicer light, shadows and water. Based on the Crystall shader.",
                         isOn: $isOn)
                .disabled(!possible && !isOn) // one that is on can still be turned off
                .opacity(possible ? 1 : 0.5)
            if let note = note(support) { LauncherNote(note) }
            if isOn && (support == .iris || support == .metal || support == .missingIris) {
                HStack(spacing: look.s(8)) {
                    ForEach(GeodeShader.Level.allCases) { item in
                        ChunkyChoice(title: item.title, selected: (GeodeShader.Level(rawValue: level) ?? .normal) == item) {
                            level = item.rawValue
                        }
                    }
                }
            }
        }
    }

    private func note(_ support: GeodeShader.Support) -> String? {
        switch support {
        case .unavailable(let reason): return reason
        case .missingIris: return "Needs the Iris and Sodium mods. Add them to this installation, or it plays without the shader."
        case .builtIn where isOn: return "This version has one level: Normal." + waiting
        case .metal where isOn: return waiting.trimmingCharacters(in: .whitespaces)
        case .iris where isOn: return "Iris draws it."
        default: return nil
        }
    }

    private var waiting: String {
        (renderer.isEmpty ? " Automatic uses Crystall Metal for it." : "") + " Sodium and Iris wait while it’s on."
    }
}
