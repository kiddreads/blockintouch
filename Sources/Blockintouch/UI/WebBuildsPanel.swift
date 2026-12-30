// Versions → Java (Web): the player's imported browser clients.

import SwiftUI

struct WebBuildsPanel: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        let busy = model.working != nil || model.launch != nil
        LauncherPanel(title: "JAVA (WEB) · YOUR OWN CLIENT") {
            LauncherNote("Plays Minecraft Java the way Eaglercraft does, with no JIT. Import your own offline .html, or a zip or folder holding it. Blockintouch includes no game files.")
            ForEach(model.webBuilds.builds) { build in row(build, busy: busy) }
            Button { model.requestImport(.webBuild) } label: { Label("Import a web client", systemImage: "square.and.arrow.down.fill") }
                .buttonStyle(.chunky(model.webBuilds.builds.isEmpty ? .primary : .secondary, fill: true))
                .disabled(model.working != nil)
        }
        DroppedFiles(title: "Web clients in your Import folder", extensions: ["html", "htm"]) { model.runImport(.webBuild, from: $0) }
    }

    private func row(_ build: WebBuild, busy: Bool) -> some View {
        HStack(spacing: look.s(12)) {
            LauncherAssetImage(file: LauncherArt.grassBlock).frame(width: look.s(48), height: look.s(48))
            VStack(alignment: .leading, spacing: 2) {
                Text(build.name).font(look.font(19, .bold)).lineLimit(2)
                Text(build.versionText + (build.isWasm ? " · WebAssembly" : "") + " · " + LauncherFormat.bytes(build.bytes))
                    .font(look.font(15)).foregroundStyle(look.muted)
            }
            Spacer(minLength: 0)
            Button { model.confirmDeleteWebBuild(build) } label: { Image(systemName: "trash.fill") }
                .buttonStyle(.chunkyDestructive)
                .disabled(busy)
                .accessibilityLabel("Delete " + build.name)
            Button("PLAY") { model.playVersion(model.useWebBuild(build)) }
                .buttonStyle(.chunkyPrimary)
                .disabled(busy)
                .accessibilityLabel("Play " + build.name)
        }
    }
}
