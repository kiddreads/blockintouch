// Geode's settings. They are Crystall's own (GeodeSettings), the ones that matter most first; the
// rest, its touch layout editor, controller mapping and launcher are one tap away.

import SwiftUI
import UIKit

struct GeodeSheet: View {
    @EnvironmentObject private var model: LauncherModel
    @ObservedObject private var settings = GeodeSettings.shared
    @Environment(\.look) private var look

    var body: some View {
        LauncherSheetScaffold(title: "Geode settings", subtitle: "Based on Crystall. For every Geode installation",
                              close: { model.sheet = nil }) {
            LauncherPanel(title: "SCREEN") {
                ChunkyStepper(title: "Resolution", detail: "Lower it for more frames and a cooler device.",
                              value: $settings.resolution, range: 25...100, step: 5, unit: "%")
                LauncherDivider()
                ChunkyToggle(title: "Up to 120 frames", detail: "On screens that have 120 Hz. Off saves battery.",
                             isOn: $settings.highFrameRate)
                LauncherDivider()
                ChunkyToggle(title: "Performance numbers", detail: "Metal’s own overlay in the game.", isOn: $settings.performanceHUD)
                LauncherNote("The renderer, Metal or an OpenGL one, is chosen in each installation.")
            }
            LauncherPanel(title: "MEMORY") {
                ChunkyToggle(title: "Automatic", detail: "Geode picks what this device can give Java.", isOn: $settings.automaticMemory)
                if !settings.automaticMemory {
                    ChunkyStepper(title: "Java’s memory", detail: "In blocks of \(GeodeSettings.memoryStep) MB: "
                                      + "\(settings.memorySteps * GeodeSettings.memoryStep) MB. Too much and iOS closes the game.",
                                  value: $settings.memorySteps, range: 2...GeodeSettings.mostMemorySteps, unit: "blocks")
                }
            }
            LauncherPanel(title: "JIT", badge: DeviceCapabilities.jitEnabled ? "ON" : "OFF") {
                LauncherNote("Play turns JIT on or shows you how. Settings has the details.")
                ChunkyToggle(title: "Play without JIT when it’s off",
                             detail: "Only Minecraft 1.17 to 1.21.11, and much slower. Other versions still ask for JIT.",
                             isOn: $settings.withoutJIT)
            }
            LauncherPanel(title: "CONTROLS") {
                SwordBlockToggle()
                LauncherDivider()
                JavaTouchShortcut()
                pageButton("Geode’s own layout editor", "square.and.pencil", .controls)
                pageButton("Controller buttons", "gamecontroller.fill", .controller)
                LauncherNote("The last two open Geode’s own pages. Keyboard and mouse work as they are.")
            }
            LauncherPanel(title: "EVERYTHING ELSE") {
                pageButton("All Geode settings", "gearshape.2.fill", .settings)
                Button {
                    // it replaces the whole screen: this sheet has to be gone first
                    model.sheet = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { model.openGeode(nil) }
                } label: { Label("Open Geode’s own launcher", systemImage: "rectangle.stack.fill") }
                    .buttonStyle(.chunky(.secondary, fill: true))
                LauncherNote("For modpacks, OptiFine, skins and older Forge. “Blockintouch” at the top of its sidebar comes back. "
                             + "After any of Geode’s own pages, Classic Java needs Blockintouch opened again.")
            }
            LauncherPanel(title: "ABOUT GEODE") {
                LauncherDetail(title: "Crystall in this build", value: EmbeddedGeode.coreVersion ?? "None")
                LauncherNote("Geode is a modified version of Crystall. It isn’t the original, and Crystall’s author doesn’t endorse it. "
                             + "Crystall is built on Amethyst and PojavLauncher. All are free software (GPL-3.0). "
                             + "It sends no reports, and its files are in Geode in the Files app.")
                Button("Crystall’s page") {
                    if let url = URL(string: "https://github.com/Nichtpio1/crystall-ios") { UIApplication.shared.open(url) }
                }
                .buttonStyle(.chunky(.secondary, fill: true))
            }
        } footer: {
            Button("DONE") { model.sheet = nil }.buttonStyle(.chunky(.primary, fill: true))
        }
    }

    private func pageButton(_ title: String, _ symbol: String, _ page: EmbeddedGeode.Page) -> some View {
        Button { model.openGeode(page) } label: { Label(title, systemImage: symbol) }
            .buttonStyle(.chunky(.secondary, fill: true))
            .disabled(!EmbeddedGeode.included || model.launch != nil)
    }
}
