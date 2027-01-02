// Mods and packs for whichever installation the player is on: it says which engine, Minecraft and
// loader that is, and offers only what works there. Modpacks need no installation.

import SwiftUI
import UIKit

struct ModsPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @ObservedObject private var horizon = ContentInstaller.shared
    @ObservedObject private var java = JavaContentInstaller.shared
    @ObservedObject private var jobs = ContentJobs.shared
    @State private var kind: ContentKind = .mod
    @State private var browsing = false
    @State private var world = ""
    @State private var listing = ShelfListing()
    /// Modpacks on their own, whatever the installation.
    @State private var packsOnly = false
    @State private var anyPackVersion = false

    /// Every installation, the latest first.
    private var profiles: [GameProfile] {
        model.profiles.sorted { ($0.lastPlayed ?? $0.created) > ($1.lastPlayed ?? $1.created) }
    }

    /// The one last chosen or played; never just whichever Horizon installation there is.
    private var profile: GameProfile? {
        let list = model.profiles(for: model.edition)
        return list.first { $0.id.uuidString == model.selectedProfileIDs[model.edition.rawValue] }
            ?? list.filter { $0.lastPlayed != nil }.max { ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast) }
            ?? list.first { $0.engine != .horizon } ?? list.first
    }

    private var shelf: ContentShelf? {
        guard !packsOnly, let profile else { return nil }
        switch profile.engine {
        case .horizon: return HorizonShelf(profile: profile)
        case .geode: return JavaShelf(profile: profile)
        // the Amethyst app keeps its own folders
        case .amethyst: return EmbeddedJava.active ? JavaShelf(profile: profile) : nil
        // Flame is a separate app with its own folders
        case .flame, .web, .bedrockIPA: return nil
        }
    }

    private var shownKind: ContentKind {
        guard let shelf else { return .modpack }
        return shelf.kinds.contains(kind) ? kind : shelf.kinds.first ?? .modpack
    }

    private var subtitle: String {
        if packsOnly { return "A modpack makes a new installation" }
        guard let profile else { return "No installation yet" }
        return profile.name + " · " + profile.launcherSubtitle
    }

    var body: some View {
        LauncherPageShell(title: "Mods & Packs", subtitle: subtitle) {
            addButton
        } content: {
            picker
            if packsOnly || profile == nil {
                modpacks(for: nil)
            } else if let profile {
                switch profile.engine {
                case .bedrockIPA: BedrockContentSection(profile: profile)
                case .web: webSection(profile)
                case .flame: flameSection(profile)
                case .amethyst where shelf == nil: amethystSection(profile)
                default:
                    if let shelf { installationSection(shelf) }
                }
            }
        }
        .task(id: reloadKey) { await reload() }
        .task(id: updateKey) { await checkUpdates() }
    }

    @ViewBuilder private var addButton: some View {
        if let shelf, shownKind != .modpack {
            Button { model.requestImport(shelf.addRequest(shownKind, world: listing.world, model: model)) } label: {
                Label("ADD FILE", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.chunky(.primary, height: 64))
            .disabled(model.working != nil)
            .accessibilityHint("Adds a file to " + shelf.profile.name)
        } else if !packsOnly, let profile, profile.engine == .bedrockIPA {
            Button { model.requestImport(.content(profile)) } label: { Label("ADD FILE", systemImage: "plus.circle.fill") }
                .buttonStyle(.chunky(.primary, height: 64))
                .disabled(model.working != nil)
                .accessibilityHint("Adds a file to " + profile.name)
        }
    }

    // MARK: - Loading

    /// The installation and what about it changes what is offered.
    private var installationKey: String {
        guard let shelf else { return "none" }
        let profile = shelf.profile
        return [profile.id.uuidString, profile.engine.rawValue, profile.version, profile.loader ?? ""].joined(separator: "|")
    }

    private var updateKey: String { installationKey + "|" + shownKind.rawValue + "|" + (listing.world ?? "") }

    private var reloadKey: String {
        [installationKey, shownKind.rawValue, world, String(model.revision), String(horizon.revision),
         String(java.revision), String(jobs.jobs.count)].joined(separator: "|")
    }

    private func reload() async {
        guard let shelf else {
            listing = ShelfListing()
            return
        }
        let found = await shelf.list(shownKind, world: world)
        guard !Task.isCancelled else { return }
        listing = found
    }

    private func checkUpdates() async {
        guard let shelf else { return }
        await shelf.checkUpdates(shownKind, world: listing.world)
        // what was found by checksum counts as installed
        await reload()
    }

    // MARK: - Installation

    private var picker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: look.s(10)) {
                ForEach(profiles) { item in
                    let selected = !packsOnly && item.id == profile?.id
                    tile(selected: selected) {
                        packsOnly = false
                        listing = ShelfListing()
                        model.select(item)
                    } content: {
                        LauncherProfileIcon(icon: item.icon, size: look.s(40))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(look.font(17, .bold)).lineLimit(1)
                            Text(item.engine.title).font(look.font(13)).foregroundStyle(look.muted).lineLimit(1)
                        }
                    }
                }
                tile(selected: packsOnly || profile == nil) { packsOnly = true } content: {
                    Image(systemName: "plus.square.on.square").font(look.font(24, .bold)).foregroundStyle(look.mint)
                        .frame(width: look.s(40), height: look.s(40))
                    Text("From a modpack").font(look.font(17, .bold)).lineLimit(1)
                }
            }
            .padding(2)
        }
    }

    private func tile<Content: View>(selected: Bool, action: @escaping () -> Void,
                                     @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            HStack(spacing: look.s(10)) { content() }
                .padding(.horizontal, look.s(14))
                .frame(minHeight: look.s(60))
                .background(look.panel, in: RoundedRectangle(cornerRadius: look.radius(30, 6)))
                .overlay(RoundedRectangle(cornerRadius: look.radius(30, 6))
                    .strokeBorder(selected ? look.mint : look.border, lineWidth: selected ? 3 : 1.5))
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func badges(_ profile: GameProfile) -> some View {
        LauncherFlow(spacing: look.s(8)) {
            LauncherBadge(text: profile.engine.title, symbol: "gearshape.fill")
            LauncherBadge(text: "Minecraft " + profile.version, symbol: "cube.fill")
            if profile.engine != .horizon {
                LauncherBadge(text: profile.loader.map(GeodeLoaders.title) ?? "No mod loader", symbol: "puzzlepiece.extension.fill",
                              tint: profile.loader == nil ? LauncherLook.sand : nil)
            }
        }
    }

    // MARK: - Java and Horizon

    @ViewBuilder private func installationSection(_ shelf: ContentShelf) -> some View {
        let profile = shelf.profile
        badges(profile)
        if let java = shelf as? JavaShelf {
            if !java.hasModLoader {
                LauncherGuidanceCard(title: "No mod loader",
                                     message: profile.loader == nil
                                         ? "Mods need Fabric, Quilt, Forge or NeoForge. Pick one in this installation’s settings."
                                         : "\(GeodeLoaders.title(profile.loader ?? "")) doesn’t load mods from here. Pick Fabric, Quilt, Forge or NeoForge for mods.",
                                     symbol: "puzzlepiece.extension.fill", buttonTitle: "Add a mod loader") {
                    model.sheet = .editor(profile, profile.engine)
                }
            }
            if profile.engine == .geode, case let waiting = EmbeddedGeode.waitingMods(profile), !waiting.isEmpty {
                LauncherNote("Set aside while Crystall Metal draws: " + waiting.joined(separator: ", "))
            }
        }
        kindPicker(shelf)
        LauncherNote(shelf.hint(shownKind))
        if shownKind == .modpack {
            modpacks(for: profile)
        } else {
            DroppedFiles(title: "Add to " + profile.name, extensions: shelf.extensions, buttonTitle: "Add",
                         convertAll: profile.engine == .horizon ? { files in
                             model.runImport(shelf.addRequest(shownKind, world: listing.world, model: model), from: files)
                         } : nil) {
                model.runImport(shelf.addRequest(shownKind, world: listing.world, model: model), from: $0)
            }
            if shownKind == .dataPack && !listing.worlds.isEmpty { worldPicker }
            if shownKind == .dataPack && listing.worlds.isEmpty {
                LauncherPanel(title: "") {
                    LauncherEmpty(title: "No world yet",
                                  message: "Data packs belong to a world. Create one in the game, then come back.",
                                  art: LauncherArt.worldsBlock)
                }
            } else {
                HStack(spacing: look.s(8)) {
                    ChunkyChoice(title: "Installed", symbol: "checkmark.circle.fill", selected: !browsing) { browsing = false }
                    ChunkyChoice(title: "Browse", symbol: "magnifyingglass", selected: browsing) { browsing = true }
                }
                if browsing {
                    if let java = shelf as? JavaShelf, shownKind == .mod {
                        QuickInstallPanel(shelf: java, listing: listing).id(installationKey)
                    }
                    browser(shelf)
                } else {
                    installed(shelf)
                }
            }
        }
    }

    private func kindPicker(_ shelf: ContentShelf) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(150)), spacing: look.s(8))], spacing: look.s(8)) {
            ForEach(shelf.kinds) { item in
                ChunkyChoice(title: item.title, symbol: item.symbol, selected: shownKind == item) {
                    guard shownKind != item else { return }
                    listing = ShelfListing()
                    kind = item
                }
            }
        }
    }

    private var worldPicker: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(180)), spacing: look.s(8))], spacing: look.s(8)) {
            ForEach(listing.worlds, id: \.self) { item in
                ChunkyChoice(title: item, symbol: "globe.americas.fill", selected: listing.world == item) { world = item }
            }
        }
    }

    private func browser(_ shelf: ContentShelf) -> some View {
        let kind = shownKind
        return ContentBrowser(kind: kind, sources: shelf.sources(kind), sorts: shelf.sorts,
                              categories: shelf.categories, search: shelf.search,
                              state: { shelf.state(of: $0, kind, listing) },
                              install: { shelf.install($0, kind, world: listing.world, model: model) })
            .id(installationKey + kind.rawValue)
    }

    // MARK: - Installed

    @ViewBuilder private func installed(_ shelf: ContentShelf) -> some View {
        let items = listing.items.filter { $0.kind == shownKind }
        if items.isEmpty {
            LauncherPanel(title: "") {
                LauncherEmpty(title: "No \(shownKind.title.lowercased()) yet",
                              message: "Browse to install some, or add a file from Files.", symbol: shownKind.symbol)
                Button("Browse") { browsing = true }.buttonStyle(.chunky(.primary, fill: true))
            }
        } else {
            LazyVGrid(columns: look.columns(360), spacing: look.s(14)) {
                ForEach(items) { item in
                    ContentRow(title: item.name, detail: shelf.detail(item), symbol: item.kind.symbol,
                               selected: item.enabled && item.kind != .world, notes: shelf.notes(item),
                               isOn: item.kind != .world && shelf.canToggle(item)
                                   ? Binding(get: { item.enabled }, set: { shelf.setEnabled(item, $0, model: model) }) : nil,
                               update: shelf.hasUpdate(item) ? { shelf.update(item, model: model) } : nil,
                               updateTitle: shelf.updateTitle(item),
                               updating: shelf.isBusy(item),
                               remove: { shelf.delete(item, model: model) })
                }
            }
        }
    }

    // MARK: - Modpacks

    /// `profile` narrows the packs to its Minecraft and loader unless the player asks for all.
    @ViewBuilder private func modpacks(for profile: GameProfile?) -> some View {
        let narrow = profile != nil && !anyPackVersion
        let version = narrow ? profile?.version : nil
        let loader = narrow && !ContentRules.modLoaders(profile?.loader).isEmpty ? profile?.loader : nil
        LauncherFlow(spacing: look.s(8)) {
            Button { model.requestPackFile() } label: {
                Label("From a file (.mrpack or CurseForge .zip)", systemImage: "doc.badge.plus")
            }
            .buttonStyle(.chunky(.secondary))
            .disabled(model.working != nil || PackInstaller.busy)
            if profile == nil {
                Button { model.sheet = .editor(nil, EmbeddedGeode.included ? .geode : .horizon) } label: {
                    Label("New installation", systemImage: "plus")
                }
                .buttonStyle(.chunky(.secondary))
            }
        }
        DroppedFiles(title: "Install a modpack", extensions: ["mrpack"], buttonTitle: "Install") { url in
            model.runImport(.custom { try await model.importPack($0) }, from: url)
        }
        if let profile {
            ChunkyToggle(title: "Only packs for Minecraft \(profile.version)", isOn: Binding(get: { !anyPackVersion },
                                                                                           set: { anyPackVersion = !$0 }))
        }
        ContentBrowser(kind: .modpack, sources: [.modrinth, .curseforge], sorts: { _ in ContentSort.allCases },
                       categories: { source, kind in
                           if source == .modrinth { return (try? await Modrinth.categories(kind)) ?? [] }
                           return (try? await CurseForgeKey.client().categories(kind)) ?? []
                       },
                       search: { source, kind, query, sort, category, offset in
                           if source == .curseforge {
                               return try await CurseForgeKey.client().search(kind, query: query, gameVersion: version,
                                                                              loader: loader, category: category,
                                                                              sort: sort, offset: offset)
                           }
                           let filter = ContentFilter(gameVersions: version.map { [$0] } ?? [],
                                                      loaders: ContentRules.modLoaders(loader), category: category, sort: sort)
                           return try await Modrinth.search(kind, query: query, filter: filter, offset: offset)
                       },
                       state: { _ in PackInstaller.busy ? .waiting : .available },
                       install: { PackInstaller.install(.online($0, gameVersion: version, loader: loader), model: model) })
            .id("packs|" + (version ?? "") + "|" + (loader ?? ""))
    }

    // MARK: - Installations that keep content their own way

    @ViewBuilder private func webSection(_ profile: GameProfile) -> some View {
        LauncherPanel(title: "JAVA (WEB)") {
            LauncherNote("This game keeps its worlds and packs itself, and takes no mods. Add resource packs from the game’s own menu; export and import worlds in its settings.")
            Button { model.sheet = .webSettings(profile) } label: { Label("Worlds and saves", systemImage: "globe.americas.fill") }
                .buttonStyle(.chunky(.primary, fill: true))
        }
    }

    @ViewBuilder private func flameSection(_ profile: GameProfile) -> some View {
        badges(profile)
        LauncherGuidanceCard(title: "Flame has its own folders",
                             message: "Add mods and packs in Flame. Files added here would never reach it.",
                             symbol: "folder.badge.questionmark", buttonTitle: FlameApp.available ? "Open Flame" : "Get Flame") {
            if FlameApp.available { model.openFlame() } else { model.sheet = .flameHelp }
        }
    }

    @ViewBuilder private func amethystSection(_ profile: GameProfile) -> some View {
        badges(profile)
        LauncherGuidanceCard(title: "Amethyst has its own folders",
                             message: "This installation opens in the Amethyst app, which can’t see files added here. Turn on built-in Java, or play it with Geode.",
                             symbol: "folder.badge.questionmark", buttonTitle: "Classic Java setup") {
            model.sheet = .classicHelp
        }
    }
}

/// An installed thing: update, on and off, and remove, in the same places for everything.
struct ContentRow: View {
    let title: String
    let detail: String
    let symbol: String
    var selected = false
    var notes: [String] = []
    var isOn: Binding<Bool>? = nil
    var update: (() -> Void)? = nil
    var updateTitle = "Update"
    var updating = false
    var extra: (title: String, symbol: String, action: () -> Void)? = nil
    let remove: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        LauncherPanel(title: "", selected: selected) {
            HStack(spacing: look.s(14)) {
                ContentIcon(symbol: symbol)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(look.font(20, .heavy)).lineLimit(2)
                    Text(detail).font(look.font(15)).foregroundStyle(look.muted).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            ForEach(notes, id: \.self) { LauncherNote($0) }
            if let isOn { ChunkyToggle(title: isOn.wrappedValue ? "On" : "Off", isOn: isOn) }
            HStack(spacing: look.s(10)) {
                if let update {
                    Button(action: update) {
                        Label(updating ? "Updating…" : updateTitle, systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.chunky(.primary, fill: true))
                    .disabled(updating)
                } else if let extra {
                    Button(action: extra.action) { Label(extra.title, systemImage: extra.symbol) }
                        .buttonStyle(.chunky(.primary, fill: true))
                } else {
                    Spacer(minLength: 0)
                }
                Button(action: remove) {
                    LauncherAssetImage(file: LauncherArt.trash, pixel: true, fallback: "trash.fill")
                        .frame(width: look.s(22), height: look.s(22))
                }
                .buttonStyle(.chunkyDestructive)
                .accessibilityLabel("Delete " + title)
            }
        }
    }
}

/// The usual first mods, offered only where a build exists for this Minecraft and loader.
private struct QuickInstallPanel: View {
    let shelf: JavaShelf
    let listing: ShelfListing
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @ObservedObject private var jobs = ContentJobs.shared
    @State private var builds: [String: ContentRelease]?
    @State private var problem: String?

    private var offered: [JavaContentInstaller.QuickMod] {
        JavaContentInstaller.quickMods.filter { builds?[$0.slug] != nil }
    }

    private func isInstalled(_ mod: JavaContentInstaller.QuickMod) -> Bool {
        listing.items.contains { $0.modIDs.contains(mod.modID) }
            || builds?[mod.slug].map { listing.installed.contains("modrinth:" + $0.projectID) } == true
    }

    private func key(_ slug: String) -> String { "quick|" + shelf.profile.id.uuidString + "|" + slug }

    var body: some View {
        LauncherPanel(title: "QUICK INSTALL") {
            if let problem {
                LauncherNote(problem)
                Button("Try again") { Task { await load() } }.buttonStyle(.chunky(.secondary))
            } else if builds == nil {
                ProgressView().frame(maxWidth: .infinity)
            } else if offered.isEmpty {
                LauncherNote("None of the usual mods has a build for Minecraft \(shelf.profile.version) yet.")
            } else {
                LauncherFlow(spacing: look.s(8)) {
                    let pack = offered.filter { JavaContentInstaller.performancePack.contains($0.slug) }
                    if pack.count > 1 {
                        let missing = pack.filter { !isInstalled($0) }
                        button("Performance pack", slug: "performance-pack", done: missing.isEmpty, mods: missing)
                    }
                    ForEach(offered) { mod in
                        button(mod.name, slug: mod.slug, done: isInstalled(mod), mods: [mod])
                    }
                }
            }
        }
        .task { await load() }
    }

    private func button(_ title: String, slug: String, done: Bool, mods: [JavaContentInstaller.QuickMod]) -> some View {
        let busy = jobs.contains(key(slug))
        return Button {
            shelf.installQuick(mods, title: title, builds: builds ?? [:], key: key(slug), model: model)
        } label: {
            Label(busy ? "Installing…" : title, systemImage: done ? "checkmark.circle.fill" : "arrow.down.circle.fill")
        }
        .buttonStyle(.chunky(done ? .secondary : .primary))
        .disabled(done || busy)
        .accessibilityValue(done ? "Installed" : "")
    }

    private func load() async {
        problem = nil
        do {
            builds = try await JavaContentInstaller.shared.quickBuilds(shelf.target)
        } catch {
            if !(error is CancellationError) { problem = error.localizedDescription }
        }
    }
}

/// Bedrock: what the installation has, and files from the player, as on Worlds & Content.
private struct BedrockContentSection: View {
    let profile: GameProfile
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @Environment(\.openURL) private var openURL
    @State private var items: [ContentLibrary.Item] = []

    private var inApp: Bool { BedrockRuntime.shared.runsInApp }

    var body: some View {
        LauncherFlow(spacing: look.s(8)) {
            LauncherBadge(text: profile.engine.title, symbol: "gearshape.fill")
            LauncherBadge(text: profile.launcherVersionText, symbol: "cube.fill")
        }
        LauncherNote(inApp
            ? "Worlds, resource packs, behavior packs and skin packs (.mcworld, .mcpack, .mcaddon) go straight into this version’s Minecraft folders. Turn packs on in Minecraft’s settings."
            : "Keep .mcworld, .mcpack and .mcaddon files here, then tap Open in Minecraft and pick the game in the share sheet.")
        // Blockintouch downloads nothing for Bedrock: the player does, on CurseForge's own site
        Button { openURL(URL(string: "https://www.curseforge.com/minecraft-bedrock/addons")!) } label: {
            Label("Find add-ons on CurseForge", systemImage: "safari")
        }
        .buttonStyle(.chunky(.secondary))
        DroppedFiles(title: "Add to " + profile.name, extensions: ["mcworld", "mcpack", "mcaddon", "mctemplate"],
                     buttonTitle: "Add") { model.runImport(.content(profile), from: $0) }
        Group {
            if items.isEmpty {
                LauncherPanel(title: "") {
                    LauncherEmpty(title: "Nothing added yet",
                                  message: "Add a file from Files, AirDrop it to Blockintouch, or drop it in the Import folder.",
                                  symbol: "shippingbox.fill")
                }
            } else {
                LazyVGrid(columns: look.columns(360), spacing: look.s(14)) {
                    ForEach(items) { item in
                        ContentRow(title: item.name,
                                   detail: LauncherFormat.bytes(item.bytes) + " · "
                                       + item.modified.formatted(date: .abbreviated, time: .shortened),
                                   symbol: "shippingbox.fill",
                                   extra: inApp ? nil : ("Open in Minecraft", "square.and.arrow.up", { model.sheet = .share(item.url) }),
                                   remove: { model.delete(item) })
                    }
                }
            }
        }
        .task(id: profile.id.uuidString + String(model.revision)) {
            items = model.content.items(for: profile, kind: .bedrockContent).sorted { $0.modified > $1.modified }
        }
    }
}
