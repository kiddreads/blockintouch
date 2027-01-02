// options.txt before the game starts: sensible values for this device in one tap (with undo), and
// the settings people change most.

import SwiftUI
import UIKit

struct GameSettingsSheet: View {
    let profile: GameProfile
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var saved = GameOptions.Values()
    @State private var values = GameOptions.Values()
    @State private var readable = true
    @State private var canUndo = false
    @State private var message: String?

    private var instance: URL { AppPaths.instance(profile) }
    /// Horizon takes the render distance from Horizon Setup, not from options.txt.
    private var horizon: Bool { profile.engine == .horizon }
    /// [before, applied] for Horizon's render distance.
    private var earlierKey: String { "bestSettings.horizonDistance." + profile.id.uuidString }
    private var earlierDistance: [Int]? { UserDefaults.standard.array(forKey: earlierKey) as? [Int] }

    private var recommended: [String: String] {
        GameOptions.recommended(memory: ProcessInfo.processInfo.physicalMemory,
                                framesPerSecond: UIScreen.main.maximumFramesPerSecond)
    }

    var body: some View {
        LauncherSheetScaffold(title: "Game settings", subtitle: profile.name + " · " + profile.launcherVersionText,
                              close: { model.sheet = nil }) {
            ExtrasMessage(text: message)
            AmethystAppNote(profile: profile)
            if readable {
                best
                editor
            }
        } footer: {
            HStack(spacing: look.s(12)) {
                Button("CANCEL") { model.sheet = nil }.buttonStyle(.chunky(.secondary, fill: true, height: 64))
                Button("SAVE") { save() }
                    .buttonStyle(.chunky(.primary, fill: true, height: 64))
                    .disabled(!readable)
            }
        }
        .task { load() }
    }

    private var best: some View {
        let wanted = recommended
        return LauncherPanel(title: "BEST FOR THIS DEVICE") {
            LauncherNote("Render distance \(wanted["renderDistance"] ?? "?") chunks, up to \(wanted["maxFps"] ?? "?") frames, "
                         + (wanted["graphicsMode"] == "0" ? "fast" : "fancy") + " graphics. Everything else you set stays.")
            if horizon { LauncherNote("On Horizon the render distance is one setting for every Horizon installation.") }
            Button { applyBest() } label: { Label("Use best settings", systemImage: "wand.and.stars") }
                .buttonStyle(.chunky(.primary, fill: true))
            if canUndo {
                Button { undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
        }
    }

    private var editor: some View {
        LauncherPanel(title: "BEFORE YOU PLAY") {
            if !horizon {
                ChunkyStepper(title: "Render distance", value: $values.renderDistance, range: 2...32, unit: "chunks")
                LauncherDivider()
            }
            ChunkyStepper(title: "Simulation distance", value: $values.simulationDistance, range: 5...32, unit: "chunks")
            LauncherDivider()
            ChunkyStepper(title: "Frame limit", detail: "260 means no limit.", value: $values.maxFps, range: 10...260, step: 10, unit: "fps")
            LauncherDivider()
            ChunkyToggle(title: "Fancy graphics", isOn: $values.fancyGraphics)
            ChunkyStepper(title: "Interface size", detail: "0 is automatic.", value: $values.guiScale, range: 0...6)
            LauncherDivider()
            ChunkyStepper(title: "Field of view", value: $values.fieldOfView, range: 30...110, step: 5, unit: "°")
            LauncherDivider()
            ChunkyStepper(title: "Brightness", value: $values.brightness, range: 0...100, step: 10, unit: "%")
            LauncherDivider()
            ChunkyStepper(title: "Volume", value: $values.volume, range: 0...100, step: 10, unit: "%")
            LauncherDivider()
            ChunkyToggle(title: "VSync", isOn: $values.verticalSync)
            ChunkyToggle(title: "Auto-jump", isOn: $values.autoJump)
            ChunkyToggle(title: "View bobbing", isOn: $values.viewBobbing)
        }
    }

    private func load() {
        do {
            saved = try GameOptions.read(instance)
            values = saved
            readable = true
        } catch {
            readable = false
            message = "options.txt couldn’t be read, so it was left as it is."
        }
        canUndo = GameOptions.undoRecord(instance) != nil || earlierDistance != nil
    }

    private func save() {
        do {
            try GameOptions.write(GameOptions.changes(from: saved, to: values), to: instance)
            model.sheet = nil
        } catch {
            message = error.localizedDescription
        }
    }

    private func applyBest() {
        var wanted = recommended
        do {
            if horizon, let distance = wanted.removeValue(forKey: "renderDistance").flatMap(Int.init),
               distance != model.settings.horizonRenderDistance {
                let earlier = earlierDistance?.first ?? model.settings.horizonRenderDistance
                UserDefaults.standard.set([earlier, distance], forKey: earlierKey)
                model.updateSettings { $0.horizonRenderDistance = distance }
            }
            try GameOptions.apply(wanted, to: instance)
            load()
            message = "Done. Undo puts your earlier values back."
        } catch {
            message = error.localizedDescription
        }
    }

    private func undo() {
        do {
            try GameOptions.undo(instance)
            if let pair = earlierDistance, pair.count == 2 {
                if model.settings.horizonRenderDistance == pair[1] {
                    model.updateSettings { $0.horizonRenderDistance = pair[0] }
                }
                UserDefaults.standard.removeObject(forKey: earlierKey)
            }
            load()
            message = "Your earlier values are back."
        } catch {
            message = error.localizedDescription
        }
    }
}
