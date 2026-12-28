// Bedrock Builds: your own Minecraft for iOS IPAs, handed to LiveContainer.

import SwiftUI
import UIKit

struct BuildsPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        let builds = model.bedrock.builds.sorted { $0.imported > $1.imported }
        LauncherPageShell(title: "Bedrock Builds",
                          subtitle: "\(builds.count) imported · your own Minecraft for iOS, shared by all installations",
                          artwork: LauncherArt.iosKeyArt) {
            Button { model.requestImport(.ipa) } label: { Label("IMPORT IPA", systemImage: "square.and.arrow.down.fill") }
                .buttonStyle(.chunky(.primary, height: 64))
                .disabled(model.working != nil)
        } content: {
            LauncherColumns {
                DroppedFiles(title: "IPA files in your Import folder", extensions: ["ipa"]) { model.runImport(.ipa, from: $0) }
                if builds.isEmpty {
                    LauncherPanel(title: "YOUR LIBRARY") {
                        LauncherEmpty(title: "Your library starts here",
                                      message: "Import a decrypted Minecraft for iOS IPA that you own.",
                                      art: LauncherArt.bedrockBlock)
                    }
                } else {
                    ForEach(builds) { build in BuildCard(build: build) }
                }
            } aside: {
                liveContainer
                howItWorks
            }
        }
    }

    private var liveContainer: some View {
        let available = model.bedrock.liveContainerAvailable
        return LauncherPanel(title: "LIVECONTAINER", badge: available ? "FOUND" : "NOT FOUND") {
            Text(available ? "Ready to run your builds." : "LiveContainer runs Minecraft beside Blockintouch.")
                .font(look.font(19, .bold))
            LauncherNote(available ? "Share a build to it below, then tell Blockintouch what it was installed as."
                                   : "Install LiveContainer (with SideStore), open it once, then come back.")
            Button("Open LiveContainer") {
                guard let url = URL(string: "livecontainer://") else { return }
                UIApplication.shared.open(url) { opened in
                    guard !opened else { return }
                    Task { @MainActor in
                        model.inbox.post(.warning, "LiveContainer didn’t open", "Install it first, then try again.")
                    }
                }
            }
            .buttonStyle(.chunky(.secondary, fill: true))
        }
    }

    private var howItWorks: some View {
        LauncherPanel(title: "HOW IT WORKS") {
            LauncherStep(number: 1, title: "Import your IPA", detail: "It must be decrypted and your own copy.")
            LauncherStep(number: 2, title: "Install in LiveContainer", detail: "Pick LiveContainer in the share sheet.")
            LauncherStep(number: 3, title: "Tell us its name", detail: "So Play knows what to launch.")
            LauncherStep(number: 4, title: "Press Play", detail: "Blockintouch opens it through LiveContainer.")
        }
    }
}

private struct BuildCard: View {
    let build: BedrockBuild
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var appName = ""

    private var profile: GameProfile? {
        model.profiles(for: .bedrock).first { $0.version == build.id }
    }

    var body: some View {
        LauncherPanel(title: build.isPreview ? "PREVIEW" : "RELEASE",
                      badge: build.liveContainerBundleName?.isEmpty == false ? "IN LIVECONTAINER" : nil) {
            HStack(spacing: look.s(14)) {
                LauncherAssetImage(file: LauncherArt.bedrockBlock).frame(width: look.s(64), height: look.s(64))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Minecraft " + build.version).font(look.font(24, .heavy)).lineLimit(2)
                    Text("Build \(build.build) · \(LauncherFormat.bytes(build.bytes)) · "
                         + build.imported.formatted(date: .abbreviated, time: .omitted))
                        .font(look.font(15)).foregroundStyle(look.muted)
                    Text(build.bundleID).font(look.font(13, design: .monospaced)).foregroundStyle(look.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            if build.isEncrypted {
                HStack(alignment: .top, spacing: look.s(12)) {
                    Image(systemName: "lock.trianglebadge.exclamationmark.fill").font(look.font(26))
                        .foregroundStyle(LauncherLook.sand)
                    LauncherNote("Encrypted (App Store protection). It won’t run sideloaded: import a decrypted copy you own.")
                }
                .padding(look.s(12))
                .background(LauncherLook.sand.opacity(0.14), in: RoundedRectangle(cornerRadius: look.radius(16)))
            }
            Button {
                model.sheet = .share(model.bedrock.fileURL(for: build))
            } label: { Label("INSTALL IN LIVECONTAINER", systemImage: "square.and.arrow.up.fill") }
                .buttonStyle(.chunky(.primary, fill: true, height: 68))
            nameField
            if let profile {
                Button {
                    model.select(profile)
                    model.page = .play
                    model.play(profile)
                } label: { Label("PLAY " + profile.name.uppercased(), systemImage: "play.fill") }
                    .buttonStyle(.chunky(.secondary, fill: true))
                    .disabled(model.launch != nil)
            } else {
                Button {
                    let new = GameProfile(name: "Minecraft " + build.version, engine: .bedrockIPA,
                                          version: build.id, icon: LauncherArt.bedrockBlock)
                    model.save(new, isNew: true)
                } label: { Label("MAKE AN INSTALLATION", systemImage: "plus") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
            Button { model.deleteBuild(build) } label: { Label("Delete build", systemImage: "trash.fill") }
                .buttonStyle(.chunky(.destructive, fill: true))
        }
        .onAppear { appName = build.liveContainerBundleName ?? model.bedrock.suggestedBundleName(for: build) }
    }

    private var nameField: some View {
        let stored = build.liveContainerBundleName ?? ""
        return VStack(alignment: .leading, spacing: look.s(10)) {
            Text("Installed app name").font(look.font(19, .bold))
            LauncherNote(stored.isEmpty
                         ? "Once LiveContainer has installed it, confirm the name. A first install is usually the one filled in below. If Play fails, copy Minecraft’s launch URL in LiveContainer and paste it here."
                         : "Play opens this app in LiveContainer.")
            ChunkyField(placeholder: "Name ending in .app", text: $appName) { saveName() }
            HStack(spacing: look.s(10)) {
                Button { if let text = UIPasteboard.general.string { appName = Self.bundleName(from: text) } } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.chunky(.secondary, fill: true))
                Button(stored.isEmpty ? "I installed it" : "Save name") { saveName() }
                    .buttonStyle(.chunky(.primary, fill: true))
                    .disabled(Self.bundleName(from: appName) == stored)
            }
        }
    }

    private func saveName() {
        let name = Self.bundleName(from: appName)
        appName = name
        guard name != (build.liveContainerBundleName ?? "") else { return }
        model.bedrock.setLiveContainerBundleName(name, for: build)
        ChunkyHaptics.success()
        model.inbox.post(.success, "App name saved", name.isEmpty ? "Cleared." : name)
    }

    /// Accepts the name itself, or a LiveContainer launch URL carrying it as bundle-name.
    /// Matches how BedrockLibrary stores it: trimmed, ending in ".app".
    static func bundleName(from text: String) -> String {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: name),
           let value = components.queryItems?.first(where: { $0.name == "bundle-name" })?.value {
            name = value
        }
        if !name.isEmpty && !name.hasSuffix(".app") { name += ".app" }
        return name
    }
}

/// Files waiting in Documents/Import, offered for import.
struct DroppedFiles: View {
    let title: String
    /// Lower-case extensions wanted; empty takes anything, and "" also matches folders.
    let extensions: [String]
    var buttonTitle = "Import"
    let run: (URL) -> Void
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        let files = model.dropped.filter { extensions.isEmpty || extensions.contains($0.pathExtension.lowercased()) }
        if !files.isEmpty {
            LauncherPanel(title: title.uppercased()) {
                ForEach(files, id: \.self) { url in
                    HStack(spacing: look.s(12)) {
                        Image(systemName: "doc.badge.plus").font(look.font(24)).foregroundStyle(look.mint)
                        Text(url.lastPathComponent).font(look.font(17, .bold)).lineLimit(2)
                        Spacer(minLength: 0)
                        Button(buttonTitle) { run(url) }.buttonStyle(.chunkyPrimary).disabled(model.working != nil)
                    }
                }
            }
        }
    }
}
