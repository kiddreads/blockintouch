// Worlds, resource packs, shader packs and mods of one installation.

import SwiftUI

struct ContentPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var kind: ContentLibrary.Item.Kind = .world
    @State private var items: [ContentLibrary.Item] = []

    private var profile: GameProfile? { model.selectedProfile }

    private var kinds: [ContentLibrary.Item.Kind] {
        model.edition == .bedrock ? [.bedrockContent] : [.world, .resourcePack, .shaderPack, .mod]
    }

    private var shownKind: ContentLibrary.Item.Kind { kinds.contains(kind) ? kind : kinds[0] }

    var body: some View {
        LauncherPageShell(title: "Worlds & Content",
                          subtitle: profile.map { $0.name + " · " + $0.launcherSubtitle }
                              ?? "Choose an installation first") {
            if let profile, profile.engine != .web && profile.engine != .flame {
                Button { model.requestImport(.content(profile)) } label: {
                    Label("ADD FILE", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.chunky(.primary, height: 64))
                .disabled(model.working != nil)
            }
        } content: {
            if let profile, profile.engine == .web {
                profilePicker
                LauncherPanel(title: "JAVA (WEB)") {
                    LauncherNote("This game keeps its worlds and packs itself. Add resource packs from the game’s own menu. Export and import worlds in its settings.")
                    Button { model.sheet = .webSettings(profile) } label: { Label("Worlds and saves", systemImage: "globe.americas.fill") }
                        .buttonStyle(.chunky(.primary, fill: true))
                }
            } else if let profile, profile.engine == .flame {
                profilePicker
                LauncherGuidanceCard(title: "Flame has its own folders",
                                     message: "Worlds, packs and mods for this installation are kept in Flame. Add and export them there.",
                                     symbol: "folder.badge.questionmark",
                                     buttonTitle: FlameApp.available ? "Open Flame" : "Get Flame") {
                    if FlameApp.available { model.openFlame() } else { model.sheet = .flameHelp }
                }
            } else if let profile {
                profilePicker
                if kinds.count > 1 { kindPicker }
                // the list below is Import/Minecraft.bedrock: files at the top of Import still need adding
                DroppedFiles(title: "Add to " + profile.name,
                             extensions: model.edition == .java ? ["zip", "jar", "hmod", "hshader", ""]
                                 : ["mcworld", "mcpack", "mcaddon", "mctemplate"],
                             buttonTitle: "Add",
                             convertAll: profile.engine == .horizon ? { model.runImport(.content(profile), from: $0) } : nil) {
                    model.runImport(.content(profile), from: $0)
                }
                if profile.engine == .amethyst && !EmbeddedJava.active {
                    LauncherGuidanceCard(title: "Amethyst has its own folders",
                                         message: "Files added here stay in Blockintouch. To use them in Classic Java, add them in Amethyst too.",
                                         symbol: "folder.badge.questionmark")
                }
                if profile.engine == .geode, case let waiting = EmbeddedGeode.waitingMods(profile), !waiting.isEmpty {
                    LauncherNote("Set aside while Crystall Metal draws: " + waiting.joined(separator: ", ")
                                 + ". They’re safe, and come back when you play with another renderer.")
                }
                LauncherNote(hint(profile))
                list
            } else {
                LauncherPanel(title: "") {
                    LauncherEmpty(title: "No installation yet",
                                  message: "Worlds and packs belong to an installation.",
                                  art: LauncherArt.worldsBlock)
                    Button("New installation") {
                        model.sheet = .editor(nil, model.edition == .bedrock ? .bedrockIPA : .horizon)
                    }
                    .buttonStyle(.chunky(.primary, fill: true))
                }
            }
        }
        .task(id: reloadKey) { reload() }
    }

    private var reloadKey: String {
        (profile?.id.uuidString ?? "") + shownKind.rawValue + String(model.revision)
    }

    private func reload() {
        items = profile.map { model.content.items(for: $0, kind: shownKind) }?.sorted { $0.modified > $1.modified } ?? []
    }

    private var profilePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: look.s(10)) {
                ForEach(model.profiles(for: model.edition)) { item in
                    let selected = item.id == profile?.id
                    Button { model.select(item) } label: {
                        HStack(spacing: look.s(10)) {
                            LauncherProfileIcon(icon: item.icon, size: look.s(40))
                            Text(item.name).font(look.font(17, .bold)).lineLimit(1)
                        }
                        .padding(.horizontal, look.s(14))
                        .frame(minHeight: look.s(60))
                        .background(look.panel, in: RoundedRectangle(cornerRadius: look.radius(30, 6)))
                        .overlay(RoundedRectangle(cornerRadius: look.radius(30, 6))
                            .strokeBorder(selected ? look.mint : look.border, lineWidth: selected ? 3 : 1.5))
                    }
                    .buttonStyle(ChunkyTileStyle())
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(2)
        }
    }

    private var kindPicker: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(150)), spacing: look.s(8))], spacing: look.s(8)) {
            ForEach(kinds, id: \.self) { item in
                ChunkyChoice(title: title(item), symbol: symbol(item), selected: shownKind == item) { kind = item }
            }
        }
    }

    @ViewBuilder private var list: some View {
        if items.isEmpty {
            LauncherPanel(title: "") {
                LauncherEmpty(title: "No \(title(shownKind).lowercased()) yet",
                              message: "Add a file from Files, AirDrop it to Blockintouch, or drop it in the Import folder.",
                              symbol: symbol(shownKind),
                              art: shownKind == .world ? LauncherArt.worldsBlock : nil)
            }
        } else {
            LazyVGrid(columns: look.columns(360), spacing: look.s(14)) {
                ForEach(items) { item in row(item) }
            }
        }
    }

    private func row(_ item: ContentLibrary.Item) -> some View {
        LauncherPanel(title: "") {
            HStack(spacing: look.s(14)) {
                Group {
                    if item.kind == .world { LauncherAssetImage(file: LauncherArt.worldsBlock).padding(look.s(8)) }
                    else { Image(systemName: symbol(item.kind)).font(look.font(28, .bold)).foregroundStyle(look.mint) }
                }
                .frame(width: look.s(64), height: look.s(64))
                .background(look.surface, in: RoundedRectangle(cornerRadius: look.radius(16)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(look.font(20, .heavy)).lineLimit(2)
                    Text(LauncherFormat.bytes(item.bytes) + " · " + item.modified.formatted(date: .abbreviated, time: .shortened))
                        .font(look.font(15)).foregroundStyle(look.muted)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: look.s(10)) {
                if item.kind == .world {
                    Button { model.exportWorld(item) } label: { Label("Export", systemImage: "square.and.arrow.up") }
                        .buttonStyle(.chunky(.secondary, fill: true))
                        .disabled(model.working != nil)
                    if profile?.engine == .horizon {
                        Button { model.repairWorld(item) } label: { Label("Repair world", systemImage: "wrench.and.screwdriver.fill") }
                            .buttonStyle(.chunky(.secondary, fill: true))
                            .disabled(model.working != nil)
                    }
                } else if item.kind == .bedrockContent && !BedrockRuntime.shared.runsInApp {
                    Button { model.sheet = .share(item.url) } label: { Label("Open in Minecraft", systemImage: "square.and.arrow.up") }
                        .buttonStyle(.chunky(.primary, fill: true))
                } else {
                    Spacer(minLength: 0)
                }
                Button { model.delete(item) } label: {
                    LauncherAssetImage(file: LauncherArt.trash, pixel: true, fallback: "trash.fill")
                        .frame(width: look.s(22), height: look.s(22))
                }
                .buttonStyle(.chunkyDestructive)
                .accessibilityLabel("Delete " + item.name)
            }
        }
    }

    private func hint(_ profile: GameProfile) -> String {
        if model.edition == .bedrock {
            return BedrockRuntime.shared.runsInApp
                ? "Worlds, resource packs, behavior packs and skin packs go straight into this version’s Minecraft folders. Turn packs on in Minecraft’s settings."
                : "Keep .mcworld, .mcpack and .mcaddon files here, then tap Open in Minecraft and pick the game in the share sheet."
        }
        switch shownKind {
        case .world: return "Export zips a world so you can share or back it up."
        case .resourcePack: return "Turn packs on in Minecraft under Options → Resource Packs."
        case .shaderPack: return "Shader packs depend on what the engine supports."
        case .mod:
            return profile.engine == .horizon ? "A .jar is converted for Horizon: its blocks, items, recipes and textures, not its code."
                : profile.loader == nil ? "Java mods need Fabric, Quilt, Forge or NeoForge: edit this installation to add a loader."
                : "Mods must match Minecraft \(profile.version) and \(profile.loader?.capitalized ?? "the loader")."
        case .bedrockContent: return ""
        }
    }

    private func title(_ kind: ContentLibrary.Item.Kind) -> String {
        switch kind {
        case .world: "Worlds"
        case .resourcePack: "Resource Packs"
        case .shaderPack: "Shader Packs"
        case .mod: "Mods"
        case .bedrockContent: "Add-ons & Worlds"
        }
    }

    private func symbol(_ kind: ContentLibrary.Item.Kind) -> String {
        switch kind {
        case .world: "globe.americas.fill"
        case .resourcePack: "paintpalette.fill"
        case .shaderPack: "sparkles"
        case .mod: "hammer.fill"
        case .bedrockContent: "shippingbox.fill"
        }
    }
}
