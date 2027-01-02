// Versions: what can be played on this device. Java (Horizon's download, and Mojang's list for
// Amethyst) or Bedrock (the imported IPAs).

import SwiftUI

extension JavaCatalog {
    /// What Flame plays: 1.7 and newer, and without JIT nothing past its interpreter.
    func flameVersions(interpreter: Bool, snapshots: Bool = false, matching search: String = "") -> [Version] {
        let oldest = versions.first { $0.id == "1.7.2" }?.released ?? .distantPast
        return versions(classic: false, snapshots: snapshots, old: false, matching: search)
            .filter { $0.released >= oldest && (!interpreter || FlameLink.interpreterRuns($0.id)) }
    }

    /// Releases always; snapshots and old beta/alpha when asked for.
    func versions(classic: Bool, snapshots: Bool, old: Bool, matching search: String) -> [Version] {
        (classic ? classicVersions : versions).filter { item in
            let kind = item.type == "release" || (snapshots && item.type == "snapshot") || (old && item.type.hasPrefix("old_"))
            return kind && (search.isEmpty || item.id.localizedCaseInsensitiveContains(search))
        }
    }
}

struct LibraryPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        let java = model.edition == .java
        LauncherPageShell(title: "Versions",
                          subtitle: java ? "Java Edition · download and play on this device"
                                         : "Bedrock Edition · your own imported builds, chosen per installation",
                          artwork: java ? LauncherArt.javaKeyArt : LauncherArt.iosKeyArt) {
            if !java {
                Button { model.requestImport(.ipa) } label: { Label("IMPORT IPA", systemImage: "square.and.arrow.down.fill") }
                    .buttonStyle(.chunky(.primary, height: 64))
                    .disabled(model.working != nil)
            }
        } content: {
            if java {
                LauncherColumns {
                    HorizonVersionPanel()
                    ClassicVersionsPanel()
                    // only for who has a client: Blockintouch can't give one
                    if !model.webBuilds.builds.isEmpty { WebBuildsPanel() }
                } aside: {
                    advanced
                }
            } else {
                BedrockVersions()
            }
        }
    }

    private var advanced: some View {
        LauncherPanel(title: "ADVANCED") {
            LauncherNote("Already have a prepared Horizon resources folder or zip in Files? Import it instead of downloading.")
            Button { model.requestImport(.horizon) } label: { Label("Import resources", systemImage: "folder.fill") }
                .buttonStyle(.chunky(.secondary, fill: true))
                .disabled(model.working != nil || model.downloading)
            if model.webBuilds.builds.isEmpty {
                Button { model.requestImport(.webBuild) } label: { Label("Import your own web client file", systemImage: "globe") }
                    .buttonStyle(.chunky(.secondary, fill: true))
                    .disabled(model.working != nil)
            }
            Button { model.page = .horizon } label: { Label("Horizon Setup", systemImage: "bolt.fill") }
                .buttonStyle(.chunky(.secondary, fill: true))
        }
    }
}

private struct HorizonVersionPanel: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var bytes: Int64?

    private let version = HorizonResources.minecraftVersion

    var body: some View {
        let installed = model.horizon.installedVersions.contains(version)
        let online = model.network.isOnline
        let busy = model.working != nil || model.launch != nil || model.downloading
        LauncherPanel(title: "HORIZON · RECOMMENDED", badge: installed ? "DOWNLOADED" : "NOT DOWNLOADED") {
            HStack(spacing: look.s(14)) {
                LauncherAssetImage(file: LauncherArt.grassBlock).frame(width: look.s(64), height: look.s(64))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Minecraft " + version).font(look.font(24, .heavy))
                    Text(detail(installed: installed)).font(look.font(15)).foregroundStyle(look.muted)
                }
                Spacer(minLength: 0)
            }
            EngineBadges(engine: .horizon)
            if !model.horizon.engineIncluded {
                LauncherNote("This build of Blockintouch doesn’t include the Horizon engine, so it can’t play these files.")
            }
            if model.downloading {
                Button { model.cancelDownload() } label: { Label("CANCEL DOWNLOAD", systemImage: "xmark") }
                    .buttonStyle(.chunky(.destructive, fill: true, height: 68))
            } else if installed {
                Button {
                    model.playVersion(model.useVersion(.horizon, version, name: "Horizon", icon: LauncherArt.grassBlock))
                } label: { Label("PLAY", systemImage: "play.fill") }
                    .buttonStyle(.chunky(.primary, fill: true, height: 68))
                    .disabled(busy)
                HStack(spacing: look.s(10)) {
                    Button { model.downloadHorizon() } label: { Label("Repair", systemImage: "arrow.clockwise") }
                        .buttonStyle(.chunky(.secondary, fill: true))
                        .disabled(busy || !online)
                    Button { model.deleteHorizon(version) } label: { Label("Delete", systemImage: "trash.fill") }
                        .buttonStyle(.chunky(.destructive, fill: true))
                        .disabled(busy)
                }
            } else {
                Button { model.downloadHorizon() } label: { Label("DOWNLOAD", systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(.chunky(.primary, fill: true, height: 68))
                    .disabled(busy || !online)
            }
            if !online && !installed {
                LauncherNote("Connect to the internet to download.")
            }
        }
        .task(id: model.revision) {
            let folder = model.horizon.folder(for: version)
            bytes = await Task.detached(priority: .utility) { Files.size(folder) }.value
        }
    }

    private func detail(installed: Bool) -> String {
        if installed {
            guard let bytes, bytes > 0 else { return "On this device" }
            return "On this device · " + LauncherFormat.bytes(bytes)
        }
        return "Download: about " + LauncherFormat.bytes(HorizonResources.estimatedDownloadBytes)
    }
}

private struct ClassicVersionsPanel: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var search = ""
    @State private var snapshots = false
    @State private var old = false
    @State private var loading = false
    @State private var engine: EngineKind = EmbeddedGeode.included ? .geode : .amethyst

    var body: some View {
        let shown = engine == .flame
            ? model.catalog.flameVersions(interpreter: false, snapshots: snapshots, matching: search)
            : model.catalog.versions(classic: engine == .amethyst, snapshots: snapshots, old: old, matching: search)
        let made = Set(model.profiles(for: .java).filter { $0.engine == engine }.map(\.version))
        LauncherPanel(title: engine == .geode ? "EVERY JAVA VERSION · GEODE"
                      : engine == .flame ? "JAVA IN ITS OWN APP · FLAME" : "CLASSIC JAVA · AMETHYST") {
            HStack(spacing: look.s(8)) {
                if EmbeddedGeode.included {
                    ChunkyChoice(title: "Geode", symbol: "diamond.fill", selected: engine == .geode) { engine = .geode }
                }
                ChunkyChoice(title: "Classic Java", symbol: "cup.and.saucer.fill", selected: engine == .amethyst) { engine = .amethyst }
                ChunkyChoice(title: "Flame", symbol: "flame.fill", selected: engine == .flame) { engine = .flame }
            }
            LauncherNote(engine == .flame
                ? "Minecraft 1.7 and newer. Choose one to make an installation; Play opens Flame and starts it. Install it in Flame first."
                : engine == .geode
                ? "Choose one to make an installation and press Play: it runs right here. 26.x works too. Needs JIT."
                : EmbeddedJava.active
                ? "Every Java version up to \(JavaCatalog.newestClassic). Choose one to make an installation and press Play: it runs right here. Needs JIT."
                : "Every Java version up to \(JavaCatalog.newestClassic). Choose one to make an installation; Play opens Amethyst, where you pick the same version. Needs JIT.")
            ChunkyField(placeholder: "Search versions", text: $search)
            HStack(spacing: look.s(8)) {
                ChunkyChoice(title: "Snapshots", symbol: snapshots ? "checkmark" : nil, selected: snapshots) { snapshots.toggle() }
                if engine != .flame {
                    ChunkyChoice(title: "Old beta & alpha", symbol: old ? "checkmark" : nil, selected: old) { old.toggle() }
                }
                Button { Task { await refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.chunkySecondary)
                    .disabled(loading)
                    .accessibilityLabel("Refresh versions")
            }
            if loading {
                HStack(spacing: look.s(12)) { ProgressView(); LauncherNote("Loading versions…") }
            } else if let error = model.catalog.lastError {
                LauncherNote(error)
            }
            LazyVStack(spacing: look.s(8)) {
                ForEach(shown) { item in row(item, made: made.contains(item.id)) }
            }
        }
        .task { await refresh() }
    }

    private func row(_ item: JavaCatalog.Version, made: Bool) -> some View {
        Button { model.chooseJava(item.id, with: engine) } label: {
            HStack(spacing: look.s(12)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.id).font(look.font(20, .bold))
                    Text(item.type.replacingOccurrences(of: "_", with: " ").capitalized + " · "
                         + item.released.formatted(date: .abbreviated, time: .omitted))
                        .font(look.font(15)).foregroundStyle(look.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: made ? "checkmark.circle.fill" : "plus.circle")
                    .font(look.font(26, .bold)).foregroundStyle(made ? look.mint : look.muted)
            }
            .padding(.horizontal, look.s(16))
            .frame(minHeight: look.s(64))
            .background(look.text.opacity(0.04), in: RoundedRectangle(cornerRadius: look.radius(18)))
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityHint(made ? "Has an installation" : "Makes an installation")
    }

    private func refresh() async {
        loading = true
        await model.catalog.refresh()
        loading = false
    }
}

private struct BedrockVersions: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        let builds = model.bedrock.builds.sorted { $0.imported > $1.imported }
        DroppedFiles(title: "IPA files in your Import folder", extensions: ["ipa"]) { model.runImport(.ipa, from: $0) }
        if builds.isEmpty {
            LauncherPanel(title: "YOUR VERSIONS") {
                LauncherEmpty(title: "No builds yet",
                              message: "Import a decrypted Minecraft for iOS IPA that you own: pick it from Files, or share it to Blockintouch.",
                              art: LauncherArt.bedrockBlock)
            }
        } else {
            LazyVGrid(columns: look.columns(330), spacing: look.s(14)) {
                ForEach(builds) { build in card(build) }
            }
        }
    }

    private func card(_ build: BedrockBuild) -> some View {
        let profiles = model.profiles(for: .bedrock)
        return LauncherPanel(title: build.isPreview ? "PREVIEW" : "RELEASE",
                             badge: !BedrockRuntime.shared.runsInApp && build.liveContainerBundleName?.isEmpty == false
                                 ? "IN LIVECONTAINER" : nil) {
            Text("Minecraft " + build.version).font(look.font(24, .heavy))
            Text("Build \(build.build) · \(LauncherFormat.bytes(build.bytes))" + (build.isEncrypted ? " · encrypted, won’t run" : ""))
                .font(look.font(15)).foregroundStyle(look.muted)
            if !profiles.isEmpty {
                Text("Installations using it").font(look.font(17, .bold))
                LauncherFlow(spacing: look.s(8)) {
                    ForEach(profiles) { profile in
                        let uses = profile.version == build.id
                        Button {
                            guard !uses else { return }
                            var changed = profile
                            changed.version = build.id
                            model.save(changed, isNew: false)
                        } label: { Label(profile.name, systemImage: uses ? "checkmark.circle.fill" : "circle") }
                            .buttonStyle(.chunky(uses ? .primary : .secondary))
                            .accessibilityAddTraits(uses ? .isSelected : [])
                    }
                }
            }
            if let profile = model.installation(.bedrockIPA, build.id) {
                Button { model.playVersion(profile) } label: { Label("PLAY", systemImage: "play.fill") }
                    .buttonStyle(.chunky(.primary, fill: true, height: 68))
                    .disabled(model.launch != nil)
            } else {
                Button {
                    model.useVersion(.bedrockIPA, build.id, name: "Minecraft " + build.version, icon: LauncherArt.bedrockBlock)
                } label: { Label("NEW INSTALLATION", systemImage: "plus") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
            Button("Set up or delete") { model.page = .builds }
                .buttonStyle(.chunky(.secondary, fill: true))
        }
    }
}
