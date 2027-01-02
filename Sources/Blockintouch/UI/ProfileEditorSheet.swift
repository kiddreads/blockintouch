// New installation, or an installation's settings (Blockintosh's ProfileVersionSheet and JavaInstanceSheet).

import SwiftUI
import UIKit

struct ProfileEditorSheet: View {
    let original: GameProfile?
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var name: String
    @State private var engine: EngineKind
    @State private var version: String
    @State private var loader: String
    @State private var loaderVersion: String
    @State private var choosingLoader = false
    /// The Minecraft versions each loader exists for.
    @State private var loaderGames: [String: Set<String>] = [:]
    @State private var icon: String
    @State private var server: String
    @State private var ownAccount: Bool
    @State private var accountID: String
    @State private var renderer: String
    @State private var geodeMod: Bool
    @State private var geodeShader: Bool
    @State private var geodeShaderLevel: String
    @State private var choosingVersion = false
    @State private var flameMode: FlameLink.Mode
    /// One installation in Flame's list; empty for the newest played of this version and loader.
    @State private var flameInstance: String

    init(original: GameProfile?, engine: EngineKind) {
        self.original = original
        let engine = original?.engine ?? engine
        _engine = State(initialValue: engine)
        _name = State(initialValue: original?.name ?? "")
        _version = State(initialValue: original?.version ?? "")
        _loader = State(initialValue: original?.loader ?? "")
        _loaderVersion = State(initialValue: original?.options["loaderVersion"] ?? "")
        _icon = State(initialValue: original?.icon ?? (engine == .bedrockIPA ? LauncherArt.bedrockBlock : LauncherArt.grassBlock))
        _server = State(initialValue: original?.options["server"] ?? "")
        _renderer = State(initialValue: original?.options[GeodeRenderer.option] ?? "")
        _geodeMod = State(initialValue: original?.options[EmbeddedGeode.modOption] == "on")
        _geodeShader = State(initialValue: original?.options[GeodeShader.option] == "on")
        _geodeShaderLevel = State(initialValue: original?.options[GeodeShader.levelOption] ?? "")
        let account = original?.options[AccountService.profileOption]
        _ownAccount = State(initialValue: account != nil)
        _accountID = State(initialValue: account ?? "")
        _flameMode = State(initialValue: original.map(FlameApp.mode) ?? .jit)
        _flameInstance = State(initialValue: original?.options[FlameLink.instanceOption] ?? "")
    }

    var body: some View {
        LauncherSheetScaffold(title: original == nil ? "New installation" : "Edit installation",
                              subtitle: original == nil ? "Name it, choose how it runs, pick a version" : original?.name,
                              close: { model.sheet = nil }) {
            LauncherPanel(title: "NAME") {
                ChunkyField(placeholder: defaultName, text: $name)
            }
            LauncherPanel(title: "HOW IT RUNS") {
                ForEach(engineChoices) { kind in engineCard(kind) }
            }
            versionPanel
            if engine == .amethyst { loaderPanel }
            if engine == .geode { geodePanels }
            if engine == .flame { flamePanels }
            if engine == .web {
                accountPanel
                LauncherPanel(title: "SERVERS, VIDEO AND CONTROLS") {
                    if let original, original.engine == .web {
                        Button { save(then: .webSettings(original)) } label: {
                            Label("Java (Web) settings", systemImage: "slider.horizontal.3")
                        }
                        .buttonStyle(.chunky(.secondary, fill: true))
                        .disabled(version.isEmpty)
                    } else {
                        LauncherNote("Create the installation, then open its Java (Web) settings from the Play page.")
                    }
                }
            }
            if engine == .horizon {
                accountPanel
                LauncherPanel(title: "JOIN A SERVER ON START (OPTIONAL)") {
                    ChunkyField(placeholder: "Server address", text: $server)
                        .disabled(!model.network.isOnline)
                        .opacity(model.network.isOnline ? 1 : 0.5)
                    if !model.network.isOnline {
                        LauncherNote("Offline: singleplayer only. Servers come back when you’re online.")
                    }
                    if playsAs?.isOffline == true {
                        LauncherNote(AccountService.serversNeedMicrosoft)
                    }
                }
            }
            LauncherPanel(title: "ICON") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(68)), spacing: look.s(10))], spacing: look.s(10)) {
                    ForEach(LauncherProfileIcon.choices, id: \.self) { choice in
                        Button { icon = choice } label: {
                            LauncherProfileIcon(icon: choice, size: look.s(64))
                                .overlay(RoundedRectangle(cornerRadius: look.s(12))
                                    .strokeBorder(icon == choice ? look.mint : look.border, lineWidth: icon == choice ? 4 : 1))
                        }
                        .buttonStyle(ChunkyTileStyle())
                        .accessibilityLabel("Icon " + choice)
                        .accessibilityAddTraits(icon == choice ? .isSelected : [])
                    }
                }
            }
        } footer: {
            HStack(spacing: look.s(12)) {
                Button("CANCEL") { model.sheet = nil }.buttonStyle(.chunky(.secondary, fill: true, height: 64))
                Button(original == nil ? "CREATE" : "SAVE") { save(then: nil) }
                    .buttonStyle(.chunky(.primary, fill: true, height: 64))
                    // a Bedrock installation may be made before its IPA is imported
                    .disabled(engine != .bedrockIPA && version.isEmpty || tooNewForInterpreter)
            }
        }
        .onAppear {
            pickDefaultVersion()
            // a removed account no longer overrides anything
            if !model.accounts.accounts.contains(where: { $0.id == accountID }) { ownAccount = false }
        }
        .task(id: engine) {
            guard engine == .amethyst || engine == .geode || engine == .flame else { return }
            if model.catalog.versions.isEmpty { await model.catalog.refresh() }
            pickDefaultVersion()
            await withTaskGroup(of: (String, Set<String>?).self) { group in
                for name in JavaLoaders.choices where loaderGames[name] == nil {
                    group.addTask { (name, try? await JavaLoaders.games(name)) }
                }
                for await (name, games) in group { loaderGames[name] = games }
            }
        }
        .onChange(of: version) { old, _ in
            // one picked from Flame’s own list is there, whatever the loaders’ lists say
            if !loader.isEmpty, pinned.isEmpty, !offers(loader) { chooseLoader("") }
            if !old.isEmpty { loaderVersion = "" } // a loader version belongs to one Minecraft version
        }
        .sheet(isPresented: $choosingLoader) {
            LoaderVersionPickerSheet(loader: loader, minecraft: version, selection: $loaderVersion)
                .environment(\.look, look)
                .foregroundStyle(look.text)
                .tint(look.mint)
                .preferredColorScheme(look.classic ? nil : .dark)
        }
        .sheet(isPresented: $choosingVersion) {
            JavaVersionPickerSheet(engine: engine, selection: $version, interpreter: engine == .flame && flameMode == .interpreter)
                .environmentObject(model)
                .environment(\.look, look)
                .foregroundStyle(look.text)
                .tint(look.mint)
                .preferredColorScheme(look.classic ? nil : .dark)
        }
    }

    /// Whether the loader exists for the chosen Minecraft.
    private func offers(_ name: String) -> Bool {
        if version.isEmpty { return true }
        // OptiFine draws with OpenGL
        if name == "optifine" && engine == .geode && GeodeRenderer.metalOnly(version) { return false }
        return loaderGames[name]?.contains(version) ?? JavaLoaders.canExist(name, minecraft: version)
    }

    private var loaderPanel: some View {
        LauncherPanel(title: "MOD LOADER") {
            LauncherFlow(spacing: look.s(8)) {
                ChunkyChoice(title: "Vanilla", selected: loader.isEmpty) { chooseLoader("") }.fixedSize()
                ForEach(engine == .flame ? FlameLink.loaders : JavaLoaders.choices, id: \.self) { item in
                    ChunkyChoice(title: JavaLoaders.title(item), selected: loader == item) { chooseLoader(item) }.fixedSize()
                        .disabled(!offers(item)).opacity(offers(item) ? 1 : 0.4)
                }
            }
            if engine == .flame {
                LauncherNote("Flame uses the loader version its own installation has.")
            } else {
                loaderVersionButton
            }
            if engine != .flame && JavaLoaders.mayNeedInstaller(loader, minecraft: version) {
                LauncherNote("The first Play runs \(JavaLoaders.title(loader))’s own installer, then Blockintouch closes. Open it again and press Play.")
            }
            if engine != .flame && loader == "optifine" {
                LauncherNote("OptiFine comes from optifine.net. The first Play asks you to download it there.")
            }
            if !version.isEmpty && !JavaLoaders.canExist("forge", minecraft: version) {
                LauncherNote("Forge can be installed for Minecraft \(JavaLoaders.oldestForge) and newer.")
            }
        }
    }

    @ViewBuilder private var loaderVersionButton: some View {
        if !loader.isEmpty {
            Button { choosingLoader = true } label: {
                HStack {
                    Text(JavaLoaders.title(loader) + " " + (loaderVersion.isEmpty ? "· Automatic" : loaderVersion))
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                }
            }
            .buttonStyle(.chunky(.secondary, fill: true, height: 64))
            .disabled(version.isEmpty)
        }
    }

    private func chooseLoader(_ name: String) {
        guard loader != name else { return }
        loader = name
        loaderVersion = "" // one loader's versions aren't the other's
    }

    /// Who this installation would play as with the choices on screen.
    private var playsAs: MinecraftAccount? {
        (ownAccount ? model.accounts.accounts.first { $0.id == accountID } : nil)
            ?? model.accounts.defaultAccount(for: engine)
    }

    @ViewBuilder private var accountPanel: some View {
        if !model.accounts.accounts.isEmpty {
            LauncherPanel(title: "ACCOUNT") {
                ChunkyToggle(title: "Use a different account for this profile",
                             detail: ownAccount ? nil : "Uses " + (model.accounts.defaultAccount(for: engine)?.name ?? "the app account") + " for now.",
                             isOn: Binding(get: { ownAccount }, set: { on in
                                 if on && !model.accounts.accounts.contains(where: { $0.id == accountID }) {
                                     accountID = model.accounts.selected?.id ?? ""
                                 }
                                 ownAccount = on
                             }))
                if ownAccount {
                    ForEach(model.accounts.accounts) { account in
                        choiceRow(selected: accountID == account.id, title: account.name,
                                  detail: account.isOffline ? "Offline account" : account.gamertag ?? "Microsoft account") {
                            accountID = account.id
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var geodePanels: some View {
        loaderPanel
        LauncherPanel(title: "RENDERER") {
            ForEach(GeodeRenderer.allCases) { item in
                choiceRow(selected: renderer == item.rawValue, title: item.title, detail: item.detail) { renderer = item.rawValue }
            }
            if let note = GeodeRenderer.note(version) { LauncherNote(note) }
            if version == "1.21.11" && (loader == "fabric" || loader == "quilt") {
                ChunkyToggle(title: "Crystall’s mod", detail: "Its menus and touch extras in the game.", isOn: $geodeMod)
            }
            GeodeShaderSection(minecraft: version, loader: loader, renderer: renderer,
                               instance: original.map(AppPaths.instance), isOn: $geodeShader, level: $geodeShaderLevel)
        }
        accountPanel
        LauncherPanel(title: "MEMORY, SCREEN AND CONTROLS") {
            LauncherNote("These are the same for every Geode installation.")
            Button { save(then: .geode) } label: { Label("Save and open Geode settings", systemImage: "slider.horizontal.3") }
                .buttonStyle(.chunky(.secondary, fill: true))
                .disabled(version.isEmpty)
        }
    }

    private var tooNewForInterpreter: Bool {
        engine == .flame && flameMode == .interpreter && !version.isEmpty && !FlameLink.interpreterRuns(version)
    }

    /// The picked Flame installation, while version and loader still are its own.
    private var pinned: String {
        guard !flameInstance.isEmpty, engine == .flame else { return "" }
        if let listed = FlameApp.instances.first(where: { $0.id == flameInstance }) {
            return listed.version == version && listed.loader == (loader.isEmpty ? "vanilla" : loader) ? flameInstance : ""
        }
        // not in the last list: kept as it was saved, while nothing about it changes
        return flameInstance == original?.options[FlameLink.instanceOption] && version == original?.version
            && loader == (original?.loader ?? "") ? flameInstance : ""
    }

    @ViewBuilder private var flamePanels: some View {
        loaderPanel
        let listed = FlameApp.instances
        let chosen = pinned
        LauncherPanel(title: "HOW JAVA RUNS") {
            choiceRow(selected: flameMode == .jit, title: "JIT (automatic)",
                      detail: "Full speed. Flame turns JIT on, and shows how if it can’t.") { flameMode = .jit }
            choiceRow(selected: flameMode == .interpreter, title: "Interpreter (no JIT)",
                      detail: "Much slower. Up to Minecraft \(FlameLink.newestInterpreted). Best for old versions without mods.") {
                flameMode = .interpreter
            }
            if tooNewForInterpreter {
                LauncherNote("The interpreter can’t play \(version). Choose an older version, or JIT.")
            }
        }
        LauncherPanel(title: "WHICH ONE IN FLAME") {
            choiceRow(selected: chosen.isEmpty, title: "Last played of this version",
                      detail: "Flame picks the newest played with this version and mod loader.") { flameInstance = "" }
            ForEach(listed) { item in
                choiceRow(selected: chosen == item.id, title: item.name,
                          detail: "Minecraft " + item.version
                              + (item.loader == "vanilla" ? "" : " · " + JavaLoaders.title(item.loader))
                              + (item.mode == FlameLink.Mode.interpreter.rawValue ? " · interpreter" : "")) {
                    flameInstance = item.id
                    version = item.version
                    loader = item.loader == "vanilla" ? "" : item.loader
                    flameMode = FlameLink.Mode(rawValue: item.mode) ?? .jit
                }
            }
            if FlameApp.available {
                Button { model.askFlameForInstances() } label: {
                    Label(listed.isEmpty ? "Get the list from Flame" : "Get the list again", systemImage: "list.bullet")
                }
                .buttonStyle(.chunky(.secondary, fill: true))
                LauncherNote("Flame opens and comes straight back with its installations.")
            }
        }
        LauncherPanel(title: "ITS OWN APP") {
            LauncherNote("Flame signs in on its own and keeps its own worlds, mods and controls. Install this version in Flame first.")
            Button { save(then: .flameHelp) } label: { Label("Save and open Flame setup", systemImage: "flame.fill") }
                .buttonStyle(.chunky(.secondary, fill: true))
                .disabled(version.isEmpty || tooNewForInterpreter)
        }
    }

    /// An existing installation keeps its edition, and with it its files.
    private var engineChoices: [EngineKind] {
        guard let original else { return [.bedrockIPA, .horizon, .geode, .amethyst, .flame] + (model.webBuilds.builds.isEmpty ? [] : [.web]) }
        return EngineKind.allCases.filter {
            $0.edition == original.edition && ($0 != .web || original.engine == .web || !model.webBuilds.builds.isEmpty)
        }
    }

    private var defaultName: String {
        switch engine {
        case .bedrockIPA: "Minecraft"
        case .horizon: "Horizon"
        case .geode: "Minecraft" + (version.isEmpty ? "" : " " + version)
        case .amethyst: "Classic Java" + (version.isEmpty ? "" : " " + version)
        case .flame: "Flame" + (version.isEmpty ? "" : " " + version)
        case .web: "Java (Web)"
        }
    }

    private func engineCard(_ kind: EngineKind) -> some View {
        let selected = engine == kind
        return Button {
            guard engine != kind else { return }
            let editionChanged = engine.edition != kind.edition
            engine = kind
            version = kind == original?.engine ? original?.version ?? "" : ""
            if kind == .flame && !FlameLink.loaders.contains(loader) { chooseLoader("") }
            if editionChanged { icon = kind == .bedrockIPA ? LauncherArt.bedrockBlock : LauncherArt.grassBlock }
            pickDefaultVersion()
        } label: {
            HStack(alignment: .top, spacing: look.s(14)) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(look.font(26, .bold)).foregroundStyle(selected ? look.mint : look.muted)
                VStack(alignment: .leading, spacing: look.s(8)) {
                    Text(kind == .amethyst ? "Classic Java (JVM, Amethyst-style)" : kind == .horizon ? "Horizon (native, Rust)" : kind.title)
                        .font(look.font(20, .heavy))
                    EngineBadges(engine: kind)
                    LauncherNote(kind.launcherBlurb)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(look.s(14))
            .background(look.text.opacity(selected ? 0.08 : 0.03), in: RoundedRectangle(cornerRadius: look.radius(20)))
            .overlay(RoundedRectangle(cornerRadius: look.radius(20))
                .strokeBorder(selected ? look.mint : look.border, lineWidth: selected ? 3 : 1.5))
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var versionPanel: some View {
        LauncherPanel(title: "VERSION") {
            switch engine {
            case .bedrockIPA:
                if model.bedrock.builds.isEmpty {
                    LauncherNote("No builds yet. Import your own Minecraft for iOS IPA first; you can also save now and choose later.")
                    Button("Import an IPA in Versions") {
                        model.sheet = nil
                        model.edition = .bedrock
                        model.page = .library
                    }
                    .buttonStyle(.chunky(.secondary, fill: true))
                } else {
                    ForEach(model.bedrock.builds) { build in
                        versionRow(build.id, title: build.version,
                                   detail: (build.isPreview ? "Preview" : "Release") + " · build " + build.build
                                       + (build.isEncrypted ? " · encrypted" : ""))
                    }
                }
            case .horizon:
                ForEach(horizonVersions, id: \.self) { item in
                    versionRow(item, title: "Minecraft " + item,
                               detail: model.horizon.installedVersions.contains(item)
                                   ? "Downloaded"
                                   : "Not downloaded · Play downloads about " + LauncherFormat.bytes(HorizonResources.estimatedDownloadBytes))
                }
            case .geode, .amethyst, .flame:
                Button { choosingVersion = true } label: {
                    HStack {
                        Text(version.isEmpty ? "Choose a version" : "Minecraft " + version)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                    }
                }
                .buttonStyle(.chunky(.secondary, fill: true, height: 64))
                LauncherNote(engine == .flame
                    ? "Play opens Flame with this version. Install it there first; Flame downloads it."
                    : engine == .geode || EmbeddedJava.active
                    ? "Play downloads this version from Mojang and runs it inside Blockintouch."
                    : "Blockintouch opens Amethyst. Choose the same version there; Amethyst downloads the game.")
            case .web:
                if model.webBuilds.builds.isEmpty {
                    LauncherNote("No web clients yet. Import your own Eaglercraft file first.")
                    Button("Import in Versions") {
                        model.sheet = nil
                        model.edition = .java
                        model.page = .library
                    }
                    .buttonStyle(.chunky(.secondary, fill: true))
                } else {
                    ForEach(model.webBuilds.builds) { build in
                        versionRow(build.id, title: build.name,
                                   detail: build.versionText + (build.isWasm ? " · WebAssembly" : ""))
                    }
                }
            }
        }
    }

    private var horizonVersions: [String] {
        var list = model.horizon.installedVersions
        if !list.contains(HorizonResources.minecraftVersion) { list.append(HorizonResources.minecraftVersion) }
        return list
    }

    private func versionRow(_ id: String, title: String, detail: String) -> some View {
        choiceRow(selected: version == id, title: title, detail: detail) { version = id }
    }

    private func choiceRow(selected: Bool, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: look.s(12)) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(look.font(24, .bold)).foregroundStyle(selected ? look.mint : look.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(look.font(19, .bold))
                    Text(detail).font(look.font(15)).foregroundStyle(look.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, look.s(14))
            .frame(minHeight: look.s(64))
            .background(look.text.opacity(selected ? 0.08 : 0.03), in: RoundedRectangle(cornerRadius: look.radius(18)))
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func pickDefaultVersion() {
        guard version.isEmpty else { return }
        switch engine {
        case .bedrockIPA:
            version = model.bedrock.builds.first { !$0.isEncrypted }?.id ?? model.bedrock.builds.first?.id ?? ""
        case .horizon:
            version = model.horizon.installedVersions.last ?? HorizonResources.minecraftVersion
        case .geode:
            version = model.catalog.versions.first { $0.type == "release" }?.id ?? ""
        case .amethyst:
            version = model.catalog.classicVersions.first { $0.type == "release" }?.id ?? ""
        case .flame:
            version = model.catalog.flameVersions(interpreter: flameMode == .interpreter).first { $0.type == "release" }?.id ?? ""
        case .web:
            version = model.webBuilds.builds.last?.id ?? ""
        }
    }

    private func save(then next: LauncherSheet? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = defaultName
        // a fresh copy of the stored profile, so playtime recorded meanwhile is kept
        var profile = original.flatMap { old in model.profiles.first { $0.id == old.id } }
            ?? GameProfile(name: fallback, engine: engine, version: version)
        profile.name = trimmed.isEmpty ? fallback : trimmed
        profile.engine = engine
        profile.version = version
        profile.loader = (engine == .geode || engine == .amethyst) && JavaLoaders.choices.contains(loader)
            || engine == .flame && FlameLink.loaders.contains(loader) ? loader : nil
        if engine == .flame {
            profile.options[FlameLink.modeOption] = flameMode == .interpreter ? flameMode.rawValue : nil
            profile.options[FlameLink.instanceOption] = pinned.isEmpty ? nil : pinned
        }
        if engine == .geode {
            profile.options[GeodeRenderer.option] = renderer.isEmpty ? nil : renderer
            profile.options[EmbeddedGeode.modOption] = geodeMod ? "on" : nil
            profile.options[GeodeShader.option] = geodeShader ? "on" : nil
            profile.options[GeodeShader.levelOption] = geodeShaderLevel.isEmpty ? nil : geodeShaderLevel
        }
        profile.options["loaderVersion"] = profile.loader != nil && !loaderVersion.isEmpty ? loaderVersion : nil
        profile.icon = icon
        let address = server.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.options["server"] = engine == .horizon && !address.isEmpty ? address : nil
        profile.options[AccountService.profileOption] = (engine == .horizon || engine == .geode || engine == .web) && ownAccount
            && model.accounts.accounts.contains { $0.id == accountID } ? accountID : nil
        // switched off, or no longer Geode's: take the shader's selection back now
        if engine != .geode || !geodeShader { GeodeShader.clear(AppPaths.instance(profile)) }
        model.save(profile, isNew: original == nil)
        switch next {
        case .webSettings: model.sheet = .webSettings(profile)
        case .geode: model.sheet = .geode
        case .flameHelp: model.sheet = .flameHelp
        default: model.sheet = nil
        }
    }
}

/// A loader's versions for one Minecraft version.
struct LoaderVersionPickerSheet: View {
    let loader: String
    let minecraft: String
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.look) private var look
    @State private var versions: [JavaLoaders.Version] = []
    @State private var betas = false
    @State private var problem: String?

    /// With nothing but betas (new NeoForge, say) they show without asking.
    private var shown: [JavaLoaders.Version] {
        let all = betas || !versions.contains { !$0.beta }
        return versions.filter { all || !$0.beta || $0.id == selection }
    }

    var body: some View {
        LauncherSheetScaffold(title: JavaLoaders.title(loader) + " version", subtitle: "For Minecraft " + minecraft, close: { dismiss() }) {
            if versions.contains(where: \.beta) {
                HStack(spacing: look.s(8)) {
                    ChunkyChoice(title: "Betas", symbol: betas ? "checkmark" : nil, selected: betas) { betas.toggle() }
                }
            }
            if let problem {
                LauncherNote(problem)
                Button("Try again") { Task { await load() } }.buttonStyle(.chunkySecondary)
            } else if versions.isEmpty {
                HStack(spacing: look.s(12)) { ProgressView(); LauncherNote("Loading versions…") }
            }
            LazyVStack(spacing: look.s(8)) {
                row("", title: "Automatic", detail: automaticDetail)
                ForEach(shown) { item in
                    row(item.id, title: item.id, detail: item.note ?? (item.beta ? "Beta" : "Release"))
                }
            }
        } footer: {
            Button("DONE") { dismiss() }.buttonStyle(.chunky(.secondary, fill: true))
        }
        .task { await load() }
    }

    private var automaticDetail: String {
        switch loader {
        case "forge": "The one already installed, else Forge’s recommended one"
        case "optifine": "The one already installed, else you choose when you get it"
        case "neoforge": "The one already installed, else the newest"
        default: "The newest"
        }
    }

    private func row(_ id: String, title: String, detail: String) -> some View {
        Button {
            selection = id
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(look.font(20, .bold))
                    Text(detail).font(look.font(15)).foregroundStyle(look.muted)
                }
                Spacer()
                if selection == id { Image(systemName: "checkmark.circle.fill").foregroundStyle(look.mint) }
            }
            .padding(.horizontal, look.s(16))
            .frame(minHeight: look.s(64))
            .background(look.panel, in: RoundedRectangle(cornerRadius: look.radius(18)))
        }
        .buttonStyle(ChunkyTileStyle())
    }

    private func load() async {
        problem = nil
        do {
            versions = try await JavaLoaders.versions(loader, minecraft: minecraft)
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Java versions for Geode, Classic Java and Flame, from JavaCatalog.
struct JavaVersionPickerSheet: View {
    let engine: EngineKind
    @Binding var selection: String
    /// Flame without JIT: only what its interpreter can run.
    var interpreter = false
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.look) private var look
    @State private var search = ""
    @State private var snapshots = false
    @State private var old = false
    @State private var loading = false

    private var shown: [JavaCatalog.Version] {
        if engine == .flame {
            return model.catalog.flameVersions(interpreter: interpreter, snapshots: snapshots, matching: search)
        }
        return model.catalog.versions(classic: engine == .amethyst, snapshots: snapshots, old: old, matching: search)
    }

    var body: some View {
        LauncherSheetScaffold(title: "Minecraft version", subtitle: "Java Edition", close: { dismiss() }) {
            ChunkyField(placeholder: "Search versions", text: $search)
            HStack(spacing: look.s(8)) {
                ChunkyChoice(title: "Snapshots", symbol: snapshots ? "checkmark" : nil, selected: snapshots) { snapshots.toggle() }
                if engine != .flame {
                    ChunkyChoice(title: "Old", symbol: old ? "checkmark" : nil, selected: old) { old.toggle() }
                }
                Button { Task { await refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.chunkySecondary)
                    .accessibilityLabel("Refresh versions")
            }
            if engine == .amethyst {
                LauncherNote("Classic Java runs Minecraft up to \(JavaCatalog.newestClassic). For newer versions, choose Geode" + (EmbeddedGeode.included ? "." : " or Horizon."))
            }
            if engine == .flame {
                LauncherNote(interpreter ? "Flame’s interpreter runs Minecraft 1.7 to \(FlameLink.newestInterpreted)."
                                         : "Flame runs Minecraft 1.7 and newer.")
            }
            if loading {
                HStack(spacing: look.s(12)) { ProgressView(); LauncherNote("Loading versions…") }
            }
            if !loading, let error = model.catalog.lastError {
                LauncherNote(error)
            }
            LazyVStack(spacing: look.s(8)) {
                ForEach(shown) { item in
                    Button {
                        selection = item.id
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.id).font(look.font(20, .bold))
                                Text(item.type.replacingOccurrences(of: "_", with: " ").capitalized + " · "
                                     + item.released.formatted(date: .abbreviated, time: .omitted))
                                    .font(look.font(15)).foregroundStyle(look.muted)
                            }
                            Spacer()
                            if selection == item.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(look.mint) }
                        }
                        .padding(.horizontal, look.s(16))
                        .frame(minHeight: look.s(64))
                        .background(look.panel, in: RoundedRectangle(cornerRadius: look.radius(18)))
                    }
                    .buttonStyle(ChunkyTileStyle())
                }
            }
        } footer: {
            Button("DONE") { dismiss() }.buttonStyle(.chunky(.secondary, fill: true))
        }
        .task { if model.catalog.versions.isEmpty { await refresh() } }
    }

    private func refresh() async {
        loading = true
        await model.catalog.refresh()
        loading = false
    }
}

/// Classic Java lives in the Amethyst app: install it, give it JIT, play there.
struct ClassicJavaHelpSheet: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var installed = DeviceCapabilities.canOpen(scheme: "amethyst")
    @State private var builtIn = EmbeddedJava.enabled
    @State private var jit = EmbeddedJava.jitEnabled
    @State private var launcherError: String?

    var body: some View {
        LauncherSheetScaffold(title: "Set up Classic Java",
                              subtitle: builtIn && EmbeddedJava.included ? "Runs inside Blockintouch" : "Runs in the Amethyst app",
                              close: { model.sheet = nil }) {
            if EmbeddedJava.included {
                LauncherPanel(title: "BUILT-IN JAVA", badge: builtIn ? "ON" : "BETA") {
                    Toggle(isOn: $builtIn) {
                        Text("Play Classic Java inside Blockintouch").font(look.font(18, .bold))
                    }
                    .onChange(of: builtIn) { _, value in EmbeddedJava.enabled = value }
                    LauncherNote("Amethyst’s Java \(EmbeddedJava.runtimes.map(String.init).joined(separator: ", ")), LWJGL and renderers are part of this build. "
                                 + "Play downloads your version from Mojang (and the mod loader you chose), then the game takes over the screen. "
                                 + "Quitting Minecraft closes Blockintouch. Untested on iPad yet.")
                    SwordBlockToggle()
                    LauncherStep(number: 1, title: "Enable JIT for Blockintouch",
                                 detail: "In StikDebug (or SideStore) with its VPN on. On iPadOS 26 and later, long-press Blockintouch in StikDebug, "
                                 + "tap Assign Script and pick Java/UniversalJIT26.js in Blockintouch’s files.", done: jit)
                    LauncherStep(number: 2, title: "Press Play", detail: "If JIT is off, Play turns it on or shows you how.")
                    Button("Open Amethyst’s launcher (modpacks, controls)") {
                        do { try EmbeddedJava.openLauncher() } catch { launcherError = error.localizedDescription }
                    }
                    .buttonStyle(.chunky(.secondary, fill: true))
                    if let launcherError { LauncherNote(launcherError) }
                }
                .onAppear { EmbeddedJava.exportJITScript() }
                LauncherPanel(title: "CONTROLS") { JavaTouchShortcut() }
            }
            LauncherPanel(title: "STATUS", badge: installed ? "FOUND" : "NOT FOUND") {
                Text(installed ? "Amethyst is installed." : "Amethyst isn’t installed yet.")
                    .font(look.font(20, .bold))
                LauncherNote(EmbeddedJava.included
                    ? "This is only needed with built-in Java turned off. Then Play opens Amethyst, where you pick the version."
                    : "This build has no Java runtime of its own. Play opens Amethyst, where you pick the version.")
            }
            LauncherPanel(title: "HOW") {
                LauncherStep(number: 1, title: "Install Amethyst", detail: "With SideStore, like Blockintouch.", done: installed)
                LauncherStep(number: 2, title: "Enable JIT for Amethyst",
                             detail: "In SideStore or StikDebug, with their VPN connected. Java can’t run without it.")
                LauncherStep(number: 3, title: "Play", detail: "Press Play here, then choose your version in Amethyst.")
                LauncherNote("Rather skip all this? Horizon needs no JIT and runs inside Blockintouch.")
                Button("Open Amethyst’s page") {
                    if let url = URL(string: "https://github.com/AngelAuraMC/Amethyst-iOS") { UIApplication.shared.open(url) }
                }
                .buttonStyle(.chunky(.secondary, fill: true))
            }
        } footer: {
            HStack(spacing: look.s(12)) {
                Button("Check again") {
                    installed = DeviceCapabilities.canOpen(scheme: "amethyst")
                    jit = EmbeddedJava.jitEnabled
                }
                    .buttonStyle(.chunky(.secondary, fill: true))
                Button("Done") { model.sheet = nil }
                    .buttonStyle(.chunky(.primary, fill: true))
            }
        }
    }
}
