// General settings and About.

import SwiftUI
import UIKit

struct SettingsPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        LauncherPageShell(title: "Settings", subtitle: "For every game and installation. Horizon’s own are in Horizon Setup.") {
            EmptyView()
        } content: {
            LauncherColumns {
                LauncherPanel(title: "THEME") { ThemePicker() }
                LauncherPanel(title: "SIZE") {
                    Text("How chunky?").font(look.font(19, .bold))
                    HStack(spacing: look.s(8)) {
                        ChunkyChoice(title: "Chunky", selected: model.settings.uiScale < 1.12) {
                            model.updateSettings { $0.uiScale = 1.0 }
                        }
                        ChunkyChoice(title: "Extra chunky", selected: model.settings.uiScale >= 1.12) {
                            model.updateSettings { $0.uiScale = 1.25 }
                        }
                    }
                    LauncherNote("Makes every button, card and word bigger.")
                }
                LauncherPanel(title: "PLAYING") {
                    ChunkyToggle(title: "Keep screen awake", detail: "While Minecraft starts, and while Horizon runs.",
                                 isOn: model.setting(\.keepScreenAwake))
                    LauncherDivider()
                    ChunkyToggle(title: "Activity log on Play", detail: "Show the launcher’s latest output under the Play page.",
                                 isOn: model.setting(\.showActivityLog))
                    Button { model.page = .activity } label: { Label("Open activity log", systemImage: "terminal.fill") }
                        .buttonStyle(.chunky(.secondary, fill: true))
                }
                LauncherPanel(title: "STORAGE") {
                    Button { model.page = .storage } label: { Label("Manage storage", systemImage: "internaldrive.fill") }
                        .buttonStyle(.chunky(.secondary, fill: true))
                    LauncherNote("See what takes up space, delete it, or export a backup.")
                }
                JITSettingsPanel()
                LogsSettingsPanel()
                UpdatePanel()
                LauncherPanel(title: "SETUP") {
                    Button { model.showOnboarding() } label: { Label("Run setup again", systemImage: "sparkles") }
                        .buttonStyle(.chunky(.secondary, fill: true))
                    Button { model.page = .horizon; model.edition = .java } label: { Label("Horizon Setup", systemImage: "bolt.fill") }
                        .buttonStyle(.chunky(.secondary, fill: true))
                    if EmbeddedGeode.included {
                        Button { model.sheet = .geode } label: { Label("Geode settings", systemImage: "diamond.fill") }
                            .buttonStyle(.chunky(.secondary, fill: true))
                    }
                    LauncherNote("Your files are in the Files app under On My \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") → Blockintouch.")
                }
            } aside: {
                about
                JITDiagnosticsPanel()
            }
        }
    }

    private var about: some View {
        LauncherPanel(title: "ABOUT & CREDITS") {
            HStack(spacing: look.s(14)) {
                LauncherAssetImage(file: LauncherArt.grassBlock).frame(width: look.s(56), height: look.s(56))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Blockintouch").font(look.font(24, .heavy))
                    Text("Version " + AppBuild.full).font(look.font(15)).foregroundStyle(look.muted)
                }
            }
            if let warning = DeviceAdvice.current { LauncherNote(warning) }
            LauncherNote("Free software under AGPL-3.0, with no warranty. Its look and ideas come from Blockintosh.")
            credit("Blockintosh", "AGPL-3.0 · the launcher this is rebuilt from", "https://github.com/multision/BedrockOnMacOS")
            credit("Horizon", "LGPL-3.0 · the native Java engine", "https://github.com/horizon-rust/horizon")
            credit("LiveContainer", "AGPL-3.0 · code borrowed to run Bedrock in-app", "https://github.com/LiveContainer/LiveContainer")
            credit("litehook", "MIT · hooks for in-app Bedrock", "https://github.com/LiveContainer/litehook")
            credit("Crystall", "GPL-3.0 · Geode is a modified version of it, not the original and not endorsed by its author", "https://github.com/Nichtpio1/crystall-ios")
            credit("Amethyst", "GPL-3.0 · the classic Java path, and what Crystall is built on", "https://github.com/AngelAuraMC/Amethyst-iOS")
            credit("FlameLauncher", "AGPL-3.0 · Flame is based on FlameLauncher for iOS by Donghyun Yang and contributors; modified, not endorsed by them", "https://github.com/FlameLaunchers/FlameLauncher-iOS")
            credit("PojavLauncher", "GPL-3.0 · where Java on iPhone and iPad started", "https://github.com/PojavLauncherTeam/PojavLauncher_iOS")
            credit("ZIPFoundation", "MIT · zip files", "https://github.com/weichsel/ZIPFoundation")
            credit("idevice", "MIT · the built-in JIT enabler", "https://github.com/jkcoxson/idevice")
            credit("StikDebug", "AGPL-3.0 · how JIT is enabled on the iPad", "https://github.com/StephenDev0/StikDebug")
            credit("GNU AGPL-3.0", "Read the licence", "https://www.gnu.org/licenses/agpl-3.0.html")
            LauncherNote("Blockintouch is not an official Minecraft product and is not approved by or associated with Mojang, Microsoft or Apple. It ships no game files: you bring your own copy.")
        }
    }

    private func credit(_ name: String, _ detail: String, _ address: String) -> some View {
        Button {
            if let url = URL(string: address) { UIApplication.shared.open(url) }
        } label: {
            HStack(spacing: look.s(10)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(look.font(18, .bold))
                    Text(detail).font(look.font(15)).foregroundStyle(look.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(look.font(15, .bold)).foregroundStyle(look.muted)
            }
            .padding(.horizontal, look.s(14))
            .frame(minHeight: look.s(64))
            .background(look.text.opacity(0.05), in: RoundedRectangle(cornerRadius: look.radius(16)))
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityHint("Opens in the browser")
    }
}
