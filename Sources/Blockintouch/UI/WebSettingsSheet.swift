// One Java (Web) installation's settings: controls, video, servers, saves.

import SwiftUI
import UniformTypeIdentifiers

struct WebSettingsSheet: View {
    let profile: GameProfile
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @ObservedObject private var store = TouchStore.shared
    @State private var options: WebOptions
    @State private var serverName = ""
    @State private var serverAddress = ""
    @State private var serverProblem: String?
    @State private var worlds: [WebWorld]?
    @State private var busy: String?
    @State private var message: String?
    @State private var picking = false
    @State private var replacing: URL?

    init(profile: GameProfile) {
        self.profile = profile
        _options = State(initialValue: WebOptions(profile: profile))
    }

    var body: some View {
        LauncherSheetScaffold(title: "Java (Web) settings", subtitle: profile.name, close: { close() }) {
            controls
            video
            servers
            relay
            saves
            advanced
        } footer: {
            Button("DONE") { close() }.buttonStyle(.chunky(.primary, fill: true, height: 64))
        }
        .onDisappear { keep() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: WebStorage.saveExtension) ?? .data, .data]) { result in
            if case .success(let url) = result { bringIn(url) }
        }
        .confirmationDialog("Replace this installation’s saves?",
                            isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } }),
                            titleVisibility: .visible, presenting: replacing) { url in
            Button("Replace all saves", role: .destructive) { restore(url) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Every world and setting here is replaced by the ones in the file.") }
    }

    private func close() {
        keep()
        model.sheet = nil
    }

    private func keep() {
        guard var stored = model.profiles.first(where: { $0.id == profile.id }),
              WebOptions(profile: stored) != options else { return }
        stored.options[WebOptions.key] = options.encoded
        model.save(stored, isNew: false)
    }

    // MARK: - controls

    private var controls: some View {
        LauncherPanel(title: "CONTROLS") {
            ChunkyToggle(title: "Use the game’s own touch controls",
                         detail: "Instead of Blockintouch’s. Only builds made for touch screens have them.",
                         isOn: $options.gameControls)
            if !options.gameControls {
                LauncherDivider()
                Text("Layout").font(look.font(19, .bold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(140)), spacing: look.s(8))], spacing: look.s(8)) {
                    ForEach(store.layouts) { layout in
                        ChunkyChoice(title: layout.name, selected: store.layoutID(for: profile) == layout.id) {
                            store.settings.profileLayouts[profile.id.uuidString] = layout.id
                        }
                    }
                }
                Text("Style").font(look.font(19, .bold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(150)), spacing: look.s(8))], spacing: look.s(8)) {
                    ForEach(TouchStyle.allCases) { style in
                        ChunkyChoice(title: style.title, selected: store.settings.style == style) { store.settings.style = style }
                    }
                }
                LauncherNote("Style and the settings below are shared with the Touch panel. A control style other than Automatic, or a touch pack’s, takes the place of Style. Java (Web) always aims at the crosshair.")
                TouchAimingOptions(web: profile)
                ChunkyToggle(title: "Left-handed", detail: "Mirror every control.", isOn: $store.settings.leftHanded)
                ChunkyStepper(title: "Button size", value: percent(\.buttonScale), range: 50...200, step: 10, unit: "%")
                ChunkyStepper(title: "Look speed", value: percent(\.sensitivity), range: 10...300, step: 10, unit: "%")
                ChunkyStepper(title: "Button opacity", value: percent(\.opacity), range: 10...100, step: 5, unit: "%")
                ChunkyToggle(title: "Invert up and down", isOn: $store.settings.invertY)
                ChunkyToggle(title: "Tap to place, hold to mine", detail: "Off: tap to mine or hit, hold to use. Not used with crosshair aiming.", isOn: $store.settings.tapUses)
                ChunkyToggle(title: "Haptics", isOn: $store.settings.haptics)
                ChunkyToggle(title: "Hide buttons with a keyboard or controller", isOn: $store.settings.hideWithHardware)
                ChunkyToggle(title: "Block button (1.8 and older)",
                             detail: "Beside Attack while you play. The web version can’t see what you’re holding, so it shows without a sword too.",
                             isOn: $options.blockButton)
            }
            LauncherDivider()
            ChunkyToggle(title: "Controller support",
                         detail: "Blockintouch maps controllers to the game. Turn off if your build handles them itself.",
                         isOn: $options.mapController)
        }
    }

    private func percent(_ key: WritableKeyPath<TouchSettings, Double>) -> Binding<Int> {
        Binding(get: { Int((store.settings[keyPath: key] * 100).rounded()) },
                set: { store.settings[keyPath: key] = Double($0) / 100 })
    }

    // MARK: - video

    private var video: some View {
        LauncherPanel(title: "VIDEO") {
            Text("Render distance").font(look.font(19, .bold))
            choices([(0, "Game’s own"), (4, "4"), (6, "6"), (8, "8"), (12, "12")], selection: $options.renderDistance)
            Text("Frame limit").font(look.font(19, .bold))
            choices([(0, "Game’s own"), (30, "30"), (60, "60"), (120, "120"), (260, "Unlimited")], selection: $options.maxFps)
            LauncherNote("A change here is written into the game’s settings at the next start.")
            ChunkyToggle(title: "Show FPS and memory", isOn: $options.showStats)
            ChunkyToggle(title: "Hide the home bar",
                         detail: "Turn off to make leaving by an accidental swipe harder: iPadOS then asks for a second swipe.",
                         isOn: $options.hideHomeBar)
        }
    }

    private func choices(_ values: [(Int, String)], selection: Binding<Int>) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(90)), spacing: look.s(8))], spacing: look.s(8)) {
            ForEach(values, id: \.0) { value, title in
                ChunkyChoice(title: title, selected: selection.wrappedValue == value) { selection.wrappedValue = value }
            }
        }
    }

    // MARK: - servers

    private var servers: some View {
        LauncherPanel(title: "SERVERS") {
            ForEach(options.servers) { server in
                HStack(spacing: look.s(12)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.name).font(look.font(18, .bold)).lineLimit(1)
                        Text(server.address + (server.isDirect ? " · through Blockintouch" : ""))
                            .font(look.font(15)).foregroundStyle(look.muted).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    ChunkyChoice(title: "Join on start", symbol: options.joinServer == server.id ? "checkmark" : nil,
                                 selected: options.joinServer == server.id) {
                        options.joinServer = options.joinServer == server.id ? nil : server.id
                    }
                    .fixedSize()
                    Button {
                        options.servers.removeAll { $0.id == server.id }
                        if options.joinServer == server.id { options.joinServer = nil }
                    } label: { Image(systemName: "trash.fill") }
                        .buttonStyle(.chunkyDestructive)
                        .accessibilityLabel("Remove " + server.name)
                }
            }
            ChunkyField(placeholder: "Server name", text: $serverName)
            ChunkyField(placeholder: "Address: wss://… or play.example.net", text: $serverAddress)
            if let serverProblem { LauncherNote(serverProblem) }
            Button("Add server") { addServer() }
                .buttonStyle(.chunky(.secondary, fill: true))
                .disabled(serverAddress.trimmingCharacters(in: .whitespaces).isEmpty)
            LauncherNote("A ws:// or wss:// address is an Eaglercraft server. Any other address is a normal Java server: Blockintouch connects to it for the game (1.8 and 1.12.2 servers), and signs in with this installation’s Microsoft account when the server asks. Follow each server’s rules; some don’t allow browser clients.")
        }
    }

    private func addServer() {
        var address = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = address.lowercased()
        if lower.hasPrefix("ws://") || lower.hasPrefix("wss://") {
            guard URL(string: address)?.host != nil else {
                serverProblem = "That address isn’t complete."
                return
            }
        } else {
            if lower.contains("://") { address = "" }
            guard WebServer.target(address) != nil else {
                serverProblem = "Use a name like play.example.net or play.example.net:25565."
                return
            }
        }
        let name = serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        options.servers.append(WebServer(name: String((name.isEmpty ? address : name).prefix(60)), address: address))
        serverName = ""
        serverAddress = ""
        serverProblem = nil
    }

    private var relay: some View {
        LauncherPanel(title: "SHARED WORLDS (LAN)") {
            ChunkyField(placeholder: "Relay address: wss://…", text: $options.relay)
            LauncherNote("To open a world to friends, or join theirs by code, the game needs a relay. Enter one you trust; leave empty for the client’s own.")
        }
    }

    // MARK: - saves

    private var saves: some View {
        LauncherPanel(title: "WORLDS AND SAVES") {
            ChunkyToggle(title: "Back up when you leave",
                         detail: "A copy in Files → Blockintouch → Web Backups. The last three are kept.",
                         isOn: $options.backup)
            LauncherDivider()
            if let busy {
                HStack(spacing: look.s(12)) { ProgressView(); LauncherNote(busy) }
            }
            if let message { LauncherNote(message) }
            if let worlds {
                if worlds.isEmpty { LauncherNote("No worlds yet.") }
                ForEach(worlds) { world in
                    HStack(spacing: look.s(12)) {
                        Image(systemName: "globe.americas.fill").font(look.font(22)).foregroundStyle(look.mint)
                        Text(world.name).font(look.font(18, .bold)).lineLimit(2)
                        Spacer(minLength: 0)
                        Button("Export") { share("Exporting " + world.name) { try await WebSaves.export(profile, world: world) } }
                            .buttonStyle(.chunkySecondary)
                            .disabled(busy != nil)
                    }
                }
            } else {
                Button("Show worlds") { loadWorlds() }
                    .buttonStyle(.chunky(.secondary, fill: true))
                    .disabled(busy != nil)
            }
            Button { share("Exporting everything") { try await WebSaves.export(profile) } } label: {
                Label("Export all saves", systemImage: "square.and.arrow.up.fill")
            }
            .buttonStyle(.chunky(.secondary, fill: true))
            .disabled(busy != nil)
            Button { picking = true } label: { Label("Import saves or a world", systemImage: "square.and.arrow.down.fill") }
                .buttonStyle(.chunky(.secondary, fill: true))
                .disabled(busy != nil)
            LauncherNote("These are Blockintouch’s .btsave files. The game’s own world export and import (EPK) work from its menus too.")
        }
    }

    /// Runs one job on the saves, showing what it is doing and what went wrong. The launcher counts
    /// it as its current task, so the game can't be started halfway through.
    private func job(_ title: String, then: @escaping @MainActor () -> Void = {},
                     _ work: @escaping @MainActor () async throws -> Void) {
        guard busy == nil, model.working == nil else { return }
        busy = title
        message = nil
        model.working = TaskProgress(title: title, detail: profile.name)
        Task {
            var failed = false
            do {
                try await work()
            } catch {
                failed = true
                message = error.localizedDescription
            }
            busy = nil
            model.working = nil
            if !failed { then() }
        }
    }

    private func loadWorlds() {
        job("Looking for worlds") { worlds = try await WebSaves.worlds(profile) }
    }

    private func share(_ title: String, _ export: @escaping @MainActor () async throws -> URL) {
        keep()
        var file: URL?
        job(title, then: { if let file { model.sheet = .share(file) } }) { file = try await export() }
    }

    /// A single world is added beside the others; a whole-installation file asks first.
    private func bringIn(_ url: URL) {
        if isWorldFile(url) { restore(url) } else { replacing = url }
    }

    private func isWorldFile(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return WebStorage.worldName(in: url) != nil
    }

    private func restore(_ url: URL) {
        job("Importing") {
            let added = try await WebSaves.restore(profile, from: url)
            message = added.map { "Added the world “\($0)”." } ?? "Saves restored."
            worlds = try await WebSaves.worlds(profile)
        }
    }

    // MARK: - advanced

    private var advanced: some View {
        LauncherPanel(title: "ADVANCED") {
            ChunkyToggle(title: "Debug logging", detail: "The game’s messages go to Blockintouch’s log (Activity).",
                         isOn: $options.debugLogs)
            ChunkyToggle(title: "Let the game pick files",
                         detail: "Needed to load a skin or a world from Files inside the game. Off keeps the game full screen.",
                         isOn: $options.allowFiles)
            if model.webBuilds.build(profile.version)?.unpacked != nil {
                ChunkyToggle(title: "Faster loading", detail: "Use the unpacked copy of the client’s assets. Turn off if it won’t start.",
                             isOn: $options.useUnpacked)
            }
        }
    }
}
