// Mods, resource packs, shader packs and data packs of one Horizon installation: what is installed,
// and what Horizon's registry and Modrinth offer for it.

import SwiftUI

struct ModsPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @ObservedObject private var installer = ContentInstaller.shared
    @State private var kind: ContentKind = .mod
    @State private var browsing = false
    @State private var world = ""
    @State private var worlds: [String] = []
    @State private var items: [ContentItem] = []
    @State private var records: [ContentRecord] = []
    @State private var query = ""
    @State private var searched = ""
    @State private var chosenSource: ContentSource = .modrinth
    @State private var hits: [ContentHit] = []
    @State private var total = 0
    @State private var loading = false
    @State private var searchError: String?

    private var profiles: [GameProfile] { model.profiles(for: .java).filter { $0.engine == .horizon } }

    private var profile: GameProfile? {
        let selected = model.selectedProfile(for: .java)
        return selected?.engine == .horizon ? selected : profiles.first
    }

    private var content: HorizonContent? { profile.map { HorizonContent(instance: AppPaths.instance($0)) } }

    /// The world data packs go into.
    private var shownWorld: String? {
        kind == .dataPack ? (worlds.contains(world) ? world : worlds.first) : nil
    }

    private var sources: [ContentSource] {
        kind == .resourcePack || kind == .dataPack ? [.modrinth, .horizon] : [.horizon]
    }

    private var source: ContentSource { sources.contains(chosenSource) ? chosenSource : sources[0] }

    var body: some View {
        LauncherPageShell(title: "Mods & Packs",
                          subtitle: profile.map { $0.name + " · " + $0.launcherSubtitle }
                              ?? "For Horizon installations") {
            if let profile, let content {
                Button { model.requestImport(.mods(profile, world: shownWorld, take: importer(content))) } label: {
                    Label("ADD FILE", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.chunky(.primary, height: 64))
                .disabled(model.working != nil)
                .accessibilityHint("Adds a mod or pack to " + profile.name)
            }
        } content: {
            if let profile, let content {
                profilePicker
                kindPicker
                DroppedFiles(title: "Add to " + profile.name, extensions: ["zip", "jar", "hmod", "hshader"], buttonTitle: "Add",
                             convertAll: { model.runImport(.mods(profile, world: shownWorld, take: importer(content)), from: $0) }) {
                    model.runImport(.mods(profile, world: shownWorld, take: importer(content)), from: $0)
                }
                LauncherNote(hint)
                if kind == .dataPack && !worlds.isEmpty { worldPicker }
                if kind == .dataPack && worlds.isEmpty {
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
                    if browsing { browser(content) } else { installed(content) }
                }
            } else {
                LauncherPanel(title: "") {
                    LauncherEmpty(title: "No Horizon installation",
                                  message: "Mods and packs here are for the Horizon engine.",
                                  art: LauncherArt.worldsBlock)
                    Button("New installation") { model.sheet = .editor(nil, .horizon) }
                        .buttonStyle(.chunky(.primary, fill: true))
                }
            }
        }
        .task(id: reloadKey) { await reload() }
        .task(id: updateKey) { await checkUpdates() }
        .task(id: searchKey) { await search(more: false) }
    }

    // MARK: - Loading

    private var updateKey: String { (profile?.id.uuidString ?? "") + kind.rawValue + (shownWorld ?? "") }

    private var reloadKey: String { updateKey + String(model.revision) + "." + String(installer.revision) }

    private var searchKey: String {
        browsing ? kind.rawValue + source.rawValue + searched : ""
    }

    private func reload() async {
        guard let content else { return }
        let kind = kind
        let chosen = world
        let found = await Task.detached(priority: .userInitiated) {
            let worlds = content.worlds()
            let world = kind == .dataPack ? (worlds.contains(chosen) ? chosen : worlds.first) : nil
            return (worlds, content.items(kind, world: world), content.records())
        }.value
        guard !Task.isCancelled else { return }
        (worlds, items, records) = found
    }

    private func checkUpdates() async {
        guard let content, kind != .dataPack || shownWorld != nil else { return }
        let kind = kind
        let world = shownWorld
        let found = await Task.detached { content.items(kind, world: world) }.value
        await installer.checkUpdates(found, in: content)
    }

    private func search(more: Bool) async {
        guard browsing else { return }
        if !more {
            hits = []
            total = 0
        }
        loading = true
        searchError = nil
        // "Show more" outlives a change of kind or words: its answer is then for another list.
        let asked = searchKey
        do {
            switch source {
            case .modrinth:
                let page = try await Modrinth.search(kind, query: searched, offset: hits.count)
                guard !Task.isCancelled, asked == searchKey else { return }
                hits += page.hits.filter { new in !hits.contains { $0.id == new.id } }
                total = page.total
            case .horizon:
                let index = try await HorizonRegistry.shared.load()
                guard !Task.isCancelled, asked == searchKey else { return }
                hits = index.search(kind, query: searched)
                total = hits.count
            }
        } catch {
            guard !Task.isCancelled, asked == searchKey else { return }
            searchError = error.localizedDescription
        }
        loading = false
    }

    // MARK: - Pickers

    private var profilePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: look.s(10)) {
                ForEach(profiles) { item in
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
            ForEach(ContentKind.allCases) { item in
                ChunkyChoice(title: item.title, symbol: item.symbol, selected: kind == item) {
                    guard kind != item else { return }
                    kind = item
                    items = []
                    query = ""
                    searched = ""
                }
            }
        }
    }

    private var worldPicker: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(180)), spacing: look.s(8))], spacing: look.s(8)) {
            ForEach(worlds, id: \.self) { item in
                ChunkyChoice(title: item, symbol: "globe.americas.fill", selected: shownWorld == item) { world = item }
            }
        }
    }

    private var hint: String {
        switch kind {
        case .mod: "Content mods (.hmod) add blocks and items. A Java .jar is converted: its blocks, items, recipes and textures, not its code. Rust and WebAssembly mods and modpacks can’t run on iPad."
        case .resourcePack: "The last pack you turn on goes on top. Changes show the next time you play."
        case .shaderPack: "One shader pack at a time. Horizon also has built-in ones under Video Settings."
        case .dataPack: "Recipes, loot, tags, functions and worldgen work as in Java. A pack made for another Minecraft version may stop a world from loading."
        }
    }

    // MARK: - Installed

    @ViewBuilder private func installed(_ content: HorizonContent) -> some View {
        if items.isEmpty {
            LauncherPanel(title: "") {
                LauncherEmpty(title: "No \(kind.title.lowercased()) yet",
                              message: "Browse to install some, or add a file from Files.", symbol: kind.symbol)
                Button("Browse") { browsing = true }.buttonStyle(.chunky(.primary, fill: true))
            }
        } else {
            LazyVGrid(columns: look.columns(360), spacing: look.s(14)) {
                ForEach(items) { item in row(item, content) }
            }
        }
    }

    private func row(_ item: ContentItem, _ content: HorizonContent) -> some View {
        LauncherPanel(title: "", selected: item.enabled) {
            HStack(spacing: look.s(14)) {
                icon(nil)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(look.font(20, .heavy)).lineLimit(2)
                    Text([item.version, LauncherFormat.bytes(item.bytes), item.record?.source.title ?? ""]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(look.font(15)).foregroundStyle(look.muted).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            if let reason = installer.takenDown[item.id] { LauncherNote("Taken down: " + reason) }
            if let blocked = item.blocked {
                LauncherNote(blocked)
            } else {
                if let warning = item.warning { LauncherNote(warning) }
                ChunkyToggle(title: item.enabled ? "On" : "Off",
                             isOn: Binding(get: { item.enabled }, set: { set(item, $0, content) }))
            }
            HStack(spacing: look.s(10)) {
                if installer.updates[item.id] != nil {
                    Button { update(item, content) } label: {
                        Label(installer.busy.contains(item.id) ? "Updating…" : "Update", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.chunky(.primary, fill: true))
                    .disabled(installer.busy.contains(item.id))
                } else {
                    Spacer(minLength: 0)
                }
                Button { confirmDelete(item, content) } label: {
                    LauncherAssetImage(file: LauncherArt.trash, pixel: true, fallback: "trash.fill")
                        .frame(width: look.s(22), height: look.s(22))
                }
                .buttonStyle(.chunkyDestructive)
                .accessibilityLabel("Delete " + item.name)
            }
        }
    }

    private func icon(_ url: URL?) -> some View {
        Group {
            if let url {
                AsyncImage(url: url) { image in
                    image.resizable().interpolation(.medium).scaledToFit()
                } placeholder: {
                    symbol
                }
            } else {
                symbol
            }
        }
        .frame(width: look.s(64), height: look.s(64))
        .background(look.surface, in: RoundedRectangle(cornerRadius: look.radius(16)))
        .clipShape(RoundedRectangle(cornerRadius: look.radius(16)))
        .accessibilityHidden(true)
    }

    private var symbol: some View {
        Image(systemName: kind.symbol).font(look.font(28, .bold)).foregroundStyle(look.mint)
    }

    // MARK: - Browse

    @ViewBuilder private func browser(_ content: HorizonContent) -> some View {
        if sources.count > 1 {
            HStack(spacing: look.s(8)) {
                ForEach(sources, id: \.self) { item in
                    ChunkyChoice(title: item.title, selected: source == item) { chosenSource = item }
                }
            }
        }
        ChunkyField(placeholder: "Search " + kind.title.lowercased(), text: $query) {
            searched = query.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let searchError {
            LauncherGuidanceCard(title: "Couldn’t search", message: searchError, symbol: "wifi.exclamationmark",
                                 buttonTitle: "Try again") { Task { await search(more: false) } }
        } else if hits.isEmpty && loading {
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, minHeight: look.s(120))
        } else if hits.isEmpty {
            LauncherPanel(title: "") {
                LauncherEmpty(title: "Nothing found", message: "Try other words.", symbol: "magnifyingglass")
            }
        } else {
            LazyVGrid(columns: look.columns(360), spacing: look.s(14)) {
                ForEach(hits) { hit in result(hit, content) }
            }
            if hits.count < total && source == .modrinth {
                Button(loading ? "Loading…" : "Show more") { Task { await search(more: true) } }
                    .buttonStyle(.chunky(.secondary, fill: true))
                    .disabled(loading)
            }
        }
    }

    private func result(_ hit: ContentHit, _ content: HorizonContent) -> some View {
        let installed = records.contains {
            $0.kind == kind && $0.world == shownWorld && $0.source == hit.source && $0.projectID == hit.projectID
        } || kind == .mod && items.contains { $0.manifest?.id == hit.projectID }
        let busy = installer.busy.contains(ContentInstaller.key(hit, content, shownWorld))
        return LauncherPanel(title: "") {
            HStack(spacing: look.s(14)) {
                icon(hit.iconURL)
                VStack(alignment: .leading, spacing: 4) {
                    Text(hit.title).font(look.font(20, .heavy)).lineLimit(2)
                    Text(by(hit)).font(look.font(15)).foregroundStyle(look.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            Text(hit.summary).font(look.font(15)).foregroundStyle(look.muted).lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { install(hit, content) } label: {
                Label(installed ? "Installed" : busy ? "Installing…" : "Install",
                      systemImage: installed ? "checkmark.circle.fill" : "arrow.down.circle.fill")
            }
            .buttonStyle(.chunky(installed ? .secondary : .primary, fill: true))
            .disabled(installed || busy)
        }
    }

    private func by(_ hit: ContentHit) -> String {
        var parts = [hit.author]
        if hit.downloads > 0 { parts.append(hit.downloads.formatted(.number.notation(.compactName)) + " downloads") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: - Actions

    private func importer(_ content: HorizonContent) -> @MainActor (URL) async throws -> Void {
        let world = shownWorld
        let model = model
        return { url in
            // Coordinated, so a file still in iCloud is downloaded first.
            let added = try await Task.detached(priority: .userInitiated) {
                try Files.reading(url) { try content.importFile($0, world: world) }
            }.value
            model.inbox.post(added.note == nil ? .success : .warning, "Added " + added.item.name,
                             added.note ?? added.item.kind.singular)
            ContentInstaller.shared.changed()
        }
    }

    private func fail(_ title: String, _ error: Error) {
        model.alert = LauncherAlert(title: title, message: error.localizedDescription, actions: [.init(title: "OK")])
    }

    private func set(_ item: ContentItem, _ enabled: Bool, _ content: HorizonContent) {
        do {
            if let note = try content.setEnabled(item, enabled) { model.inbox.post(.info, item.name, note) }
        } catch {
            fail(enabled ? "Couldn’t turn it on" : "Couldn’t turn it off", error)
        }
        installer.changed()
    }

    private func confirmDelete(_ item: ContentItem, _ content: HorizonContent) {
        model.alert = LauncherAlert(title: "Delete " + item.name + "?",
                                    message: "It is removed from this installation.",
                                    symbol: "trash.fill", actions: [
            .init(title: "Delete", destructive: true) {
                do { try content.delete(item) } catch { fail("Couldn’t delete it", error) }
                ContentInstaller.shared.changed()
            },
            .init(title: "Cancel"),
        ])
    }

    private func install(_ hit: ContentHit, _ content: HorizonContent) {
        let kind = kind
        let world = shownWorld
        let name = profile?.name ?? ""
        Task {
            do {
                let note = try await installer.install(hit, kind: kind, world: world, into: content)
                model.inbox.post(note == nil ? .success : .warning, "Installed " + hit.title, note ?? name)
            } catch {
                fail("Couldn’t install " + hit.title, error)
            }
        }
    }

    private func update(_ item: ContentItem, _ content: HorizonContent) {
        Task {
            do {
                let note = try await installer.update(item, in: content)
                model.inbox.post(note == nil ? .success : .warning, "Updated " + item.name, note ?? "")
            } catch {
                fail("Couldn’t update " + item.name, error)
            }
        }
    }
}
