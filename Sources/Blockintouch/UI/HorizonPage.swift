// Java Edition with Horizon: prepare resources on a computer, import them here, play.

import SwiftUI
import UIKit

struct HorizonPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    private static let project = "https://github.com/horizon-rust/horizon"

    var body: some View {
        LauncherPageShell(title: "Horizon Setup",
                          subtitle: "Minecraft: Java Edition \(HorizonResources.minecraftVersion), rebuilt natively in Rust on Metal",
                          artwork: LauncherArt.javaKeyArt) {
            Button { model.requestImport(.horizon) } label: { Label("IMPORT RESOURCES", systemImage: "square.and.arrow.down.fill") }
                .buttonStyle(.chunky(.primary, height: 64))
                .disabled(model.working != nil)
        } content: {
            LauncherColumns {
                engineCard
                DroppedFiles(title: "Waiting in your Import folder", extensions: ["zip", ""]) { model.runImport(.horizon, from: $0) }
                steps
            } aside: {
                installed
                settings
                classic
            }
        }
    }

    @ViewBuilder private var engineCard: some View {
        if model.horizon.engineIncluded {
            LauncherPanel(title: "ENGINE #1 · RECOMMENDED") {
                HStack(spacing: look.s(14)) {
                    Image(systemName: "checkmark.seal.fill").font(look.font(40)).foregroundStyle(look.mint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Horizon engine included in this build").font(look.font(20, .heavy))
                        LauncherNote("No JIT needed. You only bring the resources.")
                    }
                }
            }
        } else {
            LauncherGuidanceCard(title: "Horizon engine not in this build",
                                 message: "This copy of Blockintouch was built without libhorizon_ios. Install a release that includes it. You can still import resources now.",
                                 symbol: "shippingbox.and.arrow.backward.fill")
        }
    }

    private var steps: some View {
        let owns = model.accounts.selected?.ownsJava == true
        let imported = !model.horizon.installedVersions.isEmpty
        return LauncherPanel(title: "SET UP IN FOUR STEPS") {
            LauncherStep(number: 1, title: "Sign in to Java Edition",
                         detail: "Use the Microsoft account that owns Minecraft: Java Edition.", done: owns)
            if !owns {
                Button("Sign in with Microsoft") { model.signIn() }.buttonStyle(.chunky(.primary, fill: true))
            }
            LauncherDivider()
            LauncherStep(number: 2, title: "Prepare resources on a computer",
                         detail: "Run Horizon’s horizon-prepare tool with --complete on your own copy of Minecraft \(HorizonResources.minecraftVersion). Blockintouch ships no game files.",
                         done: imported)
            HStack(spacing: look.s(10)) {
                Button("Open Horizon’s page") {
                    if let url = URL(string: Self.project) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.chunky(.secondary, fill: true))
                Button {
                    UIPasteboard.general.string = Self.project
                    model.inbox.post(.info, "Link copied", "Paste it on your computer.")
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.chunkySecondary)
                    .accessibilityLabel("Copy link")
            }
            LauncherDivider()
            LauncherStep(number: 3, title: "Send the folder to this device",
                         detail: "Zip the prepared folder, then use AirDrop, iCloud Drive or a cable. Files → Blockintouch → Import also works.",
                         done: imported)
            LauncherDivider()
            LauncherStep(number: 4, title: "Import it here",
                         detail: "Choose the zip, or the folder itself. Then press Play.", done: imported)
            Button { model.requestImport(.horizon) } label: { Label("Choose zip or folder", systemImage: "folder.fill") }
                .buttonStyle(.chunky(.secondary, fill: true))
                .disabled(model.working != nil)
        }
    }

    private var installed: some View {
        LauncherPanel(title: "INSTALLED RESOURCES") {
            if model.horizon.installedVersions.isEmpty {
                LauncherNote("None yet.")
            }
            ForEach(model.horizon.installedVersions, id: \.self) { version in
                HStack(spacing: look.s(12)) {
                    LauncherAssetImage(file: LauncherArt.grassBlock).frame(width: look.s(48), height: look.s(48))
                    Text("Minecraft " + version).font(look.font(20, .bold))
                    Spacer(minLength: 0)
                    Button { model.deleteHorizon(version) } label: { Image(systemName: "trash.fill") }
                        .buttonStyle(.chunkyDestructive)
                        .accessibilityLabel("Delete resources " + version)
                }
            }
            if let profile = model.selectedProfile(for: .java), profile.engine == .horizon {
                Button { model.page = .play } label: { Label("Go to Play", systemImage: "play.fill") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            } else {
                Button("New Horizon installation") { model.sheet = .editor(nil, .horizon) }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
        }
    }

    private var settings: some View {
        LauncherPanel(title: "HORIZON SETTINGS") {
            ChunkyStepper(title: "Render distance", detail: "Lower it if the game stutters or the device runs warm.",
                          value: model.setting(\.horizonRenderDistance), range: 2...32, unit: "chunks")
            LauncherDivider()
            ChunkyToggle(title: "Fullscreen", isOn: model.setting(\.horizonFullscreen))
        }
    }

    private var classic: some View {
        LauncherPanel(title: "ENGINE #2 · CLASSIC JAVA") {
            EngineBadges(engine: .amethyst)
            LauncherNote("For other versions and mod loaders, play in the Amethyst app. It needs JIT.")
            Button("Set up Classic Java") { model.sheet = .classicHelp }.buttonStyle(.chunky(.secondary, fill: true))
        }
    }
}
