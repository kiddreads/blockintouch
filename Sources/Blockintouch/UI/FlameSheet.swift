// Flame is FlameLauncher BT, a separate app: where to get it, how to set it up, and who made it.

import SwiftUI
import UIKit

struct FlameSheet: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(FlameApp.appFolderKey) private var appFolder = ""
    @AppStorage(FlameApp.dataFolderKey) private var dataFolder = ""
    @State private var installed = FlameApp.installed

    var body: some View {
        LauncherSheetScaffold(title: "Set up Flame", subtitle: "Runs in its own app, FlameLauncher BT",
                              close: { model.sheet = nil }) {
            LauncherPanel(title: "STATUS", badge: installed ? "FOUND" : FlameApp.inLiveContainer ? "LIVECONTAINER" : "NOT FOUND") {
                Text(installed ? "FlameLauncher BT is installed."
                     : FlameApp.inLiveContainer ? "Blockintouch opens Flame through LiveContainer."
                     : "FlameLauncher BT isn’t installed yet.")
                    .font(look.font(20, .bold))
                if !installed {
                    Button { openPage(FlameLink.releasePage) } label: { Label("Get Flame", systemImage: "arrow.down.circle.fill") }
                        .buttonStyle(.chunky(.primary, fill: true, height: 64))
                    LauncherNote("Download FlameLauncher-BT.ipa there and install it with SideStore. It is about 290 MB.")
                }
                if FlameApp.available {
                    Button { model.openFlame() } label: { Label("Open Flame", systemImage: "arrow.up.forward.app.fill") }
                        .buttonStyle(.chunky(.secondary, fill: true))
                }
            }
            LauncherPanel(title: "HOW") {
                LauncherStep(number: 1, title: "Install FlameLauncher BT", detail: "With SideStore, like Blockintouch.",
                             done: installed)
                LauncherStep(number: 2, title: "Sign in there",
                             detail: "Flame has its own Microsoft sign-in, with the account that owns Minecraft: Java Edition.")
                LauncherStep(number: 3, title: "Install your version in Flame",
                             detail: "With the same mod loader. Flame downloads the game; Play here never downloads anything.")
                LauncherStep(number: 4, title: "Press Play here", detail: "Flame opens and starts it.")
            }
            LauncherPanel(title: "WHAT STAYS IN FLAME") {
                LauncherNote("Worlds, mods, resource packs, renderer, memory and on-screen controls are Flame’s own. "
                             + "Blockintouch’s are not carried over. Blockintouch only says which version, which mod loader "
                             + "and whether to use JIT.")
                LauncherNote("A Java game can start once each time Flame is open: to switch to another one, Flame asks to restart.")
            }
            LauncherPanel(title: "FLAME INSIDE LIVECONTAINER") {
                LauncherNote("Only if you installed Flame inside LiveContainer rather than with SideStore. "
                             + "Type its folder names from Flame’s app settings in LiveContainer.")
                ChunkyField(placeholder: "App folder, ending in .app", text: $appFolder)
                    .textInputAutocapitalization(.never)
                ChunkyField(placeholder: "Data folder (optional)", text: $dataFolder)
                    .textInputAutocapitalization(.never)
                LauncherNote("If Flame is already open in LiveContainer, Play may do nothing: close it there and press Play again.")
            }
            LauncherPanel(title: "ABOUT FLAME") {
                LauncherNote("Based on FlameLauncher for iOS by Donghyun Yang and contributors, AGPL-3.0. "
                             + "FlameLauncher BT is a modified version. It isn’t the original, and its authors don’t endorse it.")
                Button("FlameLauncher for iOS") { openPage("https://github.com/FlameLaunchers/FlameLauncher-iOS") }
                    .buttonStyle(.chunky(.secondary, fill: true))
                Button("FlameLauncher BT’s source") { openPage("https://github.com/kiddreads/FlameLauncher") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
        } footer: {
            HStack(spacing: look.s(12)) {
                Button("Check again") { installed = FlameApp.installed; model.revision += 1 }
                    .buttonStyle(.chunky(.secondary, fill: true))
                Button("Done") { model.revision += 1; model.sheet = nil }
                    .buttonStyle(.chunky(.primary, fill: true))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { installed = FlameApp.installed }
        }
    }

    private func openPage(_ address: String) {
        if let url = URL(string: address) { UIApplication.shared.open(url) }
    }
}
