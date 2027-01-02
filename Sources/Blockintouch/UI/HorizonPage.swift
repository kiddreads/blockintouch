// Java Edition with Horizon: sign in, download Minecraft in Versions, play.

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct HorizonPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    private static let project = "https://github.com/horizon-rust/horizon"

    var body: some View {
        LauncherPageShell(title: "Horizon Setup",
                          subtitle: "Minecraft: Java Edition \(HorizonResources.minecraftVersion), rebuilt natively in Rust on Metal",
                          artwork: LauncherArt.javaKeyArt) {
            Button { model.page = .library } label: { Label("DOWNLOAD IN VERSIONS", systemImage: "arrow.down.circle.fill") }
                .buttonStyle(.chunky(.primary, height: 64))
        } content: {
            LauncherColumns {
                engineCard
                DroppedFiles(title: "Waiting in your Import folder", extensions: ["zip", ""]) { model.runImport(.horizon, from: $0) }
                steps
                advancedImport
            } aside: {
                installed
                settings
                HorizonTouchPanel()
                HorizonClientPanel()
                if EmbeddedGeode.included { geode }
                classic
                flame
            }
        }
    }

    @ViewBuilder private var engineCard: some View {
        if model.horizon.engineIncluded {
            LauncherPanel(title: "ENGINE #1 · RECOMMENDED") {
                HStack(spacing: look.s(14)) {
                    Image(systemName: "checkmark.seal.fill").font(look.font(40)).foregroundStyle(look.mint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Horizon engine included in this build").font(look.font(20, .heavy))
                        LauncherNote("No JIT needed. Download Minecraft in Versions and play.")
                    }
                }
            }
        } else {
            LauncherGuidanceCard(title: "Horizon engine not in this build",
                                 message: "This copy of Blockintouch was built without libhorizon_ios. Install a release that includes it. You can still download Minecraft now.",
                                 symbol: "shippingbox.and.arrow.backward.fill")
        }
    }

    private var steps: some View {
        let owns = model.accounts.selected.map { model.accounts.canPlayJava($0) } ?? false
        let downloaded = !model.horizon.installedVersions.isEmpty
        return LauncherPanel(title: "SET UP IN THREE STEPS") {
            LauncherStep(number: 1, title: "Sign in to Java Edition",
                         detail: "Use the Microsoft account that owns Minecraft: Java Edition.", done: owns)
            if !owns {
                Button("Sign in with Microsoft") { model.signIn() }.buttonStyle(.chunky(.primary, fill: true))
            }
            LauncherDivider()
            LauncherStep(number: 2, title: "Download Minecraft \(HorizonResources.minecraftVersion)",
                         detail: "In Versions, right on this device: about \(LauncherFormat.bytes(HorizonResources.estimatedDownloadBytes)). Blockintouch ships no game files.",
                         done: downloaded)
            Button { model.page = .library } label: { Label("Open Versions", systemImage: "books.vertical.fill") }
                .buttonStyle(.chunky(.secondary, fill: true))
            LauncherDivider()
            LauncherStep(number: 3, title: "Press Play", detail: "No JIT needed. Singleplayer also works without internet.")
        }
    }

    private var advancedImport: some View {
        LauncherPanel(title: "ADVANCED · IMPORT RESOURCES") {
            LauncherNote("Already have a prepared Horizon resources folder or zip in Files? Import it instead of downloading.")
            Button { model.requestImport(.horizon) } label: { Label("Choose zip or folder", systemImage: "folder.fill") }
                .buttonStyle(.chunky(.secondary, fill: true))
                .disabled(model.working != nil || model.downloading)
        }
    }

    private var installed: some View {
        LauncherPanel(title: "DOWNLOADED") {
            if model.horizon.installedVersions.isEmpty {
                LauncherNote("None yet.")
            }
            ForEach(model.horizon.installedVersions, id: \.self) { version in
                HStack(spacing: look.s(12)) {
                    LauncherAssetImage(file: LauncherArt.grassBlock).frame(width: look.s(48), height: look.s(48))
                    Text("Minecraft " + version).font(look.font(20, .bold))
                    Spacer(minLength: 0)
                    Button { model.deleteHorizon(version) } label: { Image(systemName: "trash.fill") }
                        .buttonStyle(.chunkyDestructive)
                        .accessibilityLabel("Delete resources " + version)
                }
            }
            if let profile = model.selectedProfile(for: .java), profile.engine == .horizon {
                Button { model.page = .play } label: { Label("Go to Play", systemImage: "play.fill") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            } else {
                Button("New Horizon installation") { model.sheet = .editor(nil, .horizon) }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
        }
    }

    private var settings: some View {
        LauncherPanel(title: "HORIZON SETTINGS") {
            ChunkyStepper(title: "Render distance", detail: "Lower it if the game stutters or the device runs warm.",
                          value: model.setting(\.horizonRenderDistance), range: 2...32, unit: "chunks")
            LauncherDivider()
            ChunkyToggle(title: "Fullscreen", isOn: model.setting(\.horizonFullscreen))
            LauncherDivider()
            HorizonPowerSaverPicker(choice: model.setting(\.horizonPowerSaver))
        }
    }

    private var classic: some View {
        LauncherPanel(title: "ENGINE #3 · CLASSIC JAVA") {
            EngineBadges(engine: .amethyst)
            LauncherNote(EmbeddedJava.active
                ? "For versions up to 1.21.11, mod loaders included, Classic Java runs right here with the built-in Java. It needs JIT."
                : "For versions up to 1.21.11 and mod loaders, play in the Amethyst app. It needs JIT.")
            Button("Set up Classic Java") { model.sheet = .classicHelp }.buttonStyle(.chunky(.secondary, fill: true))
        }
    }

    private var flame: some View {
        LauncherPanel(title: "FLAME · ITS OWN APP") {
            EngineBadges(engine: .flame)
            LauncherNote("FlameLauncher BT plays 1.7 and newer with mod loaders, with JIT or, slowly, without it. Blockintouch starts it for you.")
            Button("Set up Flame") { model.sheet = .flameHelp }.buttonStyle(.chunky(.secondary, fill: true))
        }
    }

    private var geode: some View {
        LauncherPanel(title: "ENGINE #2 · GEODE") {
            EngineBadges(engine: .geode)
            LauncherNote("For every other version, mod loaders and .jar mods. Needs JIT.")
            Button("New Geode installation") { model.sheet = .editor(nil, .geode) }.buttonStyle(.chunky(.secondary, fill: true))
            Button("Geode settings") { model.sheet = .geode }.buttonStyle(.chunky(.secondary, fill: true))
        }
    }
}

/// How the pixel buttons look and where the player aims: shared by both Java engines' settings.
struct TouchAimingOptions: View {
    /// The Java (Web) installation being set up: its panel has the style picker in here.
    var web: GameProfile? = nil
    @ObservedObject private var store = TouchStore.shared
    @ObservedObject private var library = TouchPackStore.shared
    @Environment(\.look) private var look

    var body: some View {
        ChunkyToggle(title: "Crosshair aiming",
                     detail: "Drag anywhere free to look. Tapping the world does nothing: only Attack and Use act, on what the crosshair points at. The Crosshair and Split layouts always aim this way.",
                     isOn: $store.settings.crosshairAim)
        if let web { TouchStylePicker(web: web) }
        ChunkyToggle(title: "Top buttons",
                     detail: "Camera and quick actions in the top bar of the Crosshair and Bedrock layouts. Off: behind More.",
                     isOn: $store.settings.topButtons)
        ChunkyToggle(title: "F1 button",
                     detail: library.style(store.settings.packStyle) != nil
                         ? "Hide HUD, in the top bar. Drawn with the pack’s own F1 button."
                         : "Hide HUD, in the top bar of the Crosshair and Bedrock layouts.",
                     isOn: $store.settings.f1Button)
    }
}

/// The buttons' look: the built-in styles and those of imported Bedrock touch packs.
struct TouchStylePicker: View {
    /// Set for a Java (Web) installation, which has its own layout; nil for Horizon.
    var web: GameProfile? = nil
    @ObservedObject private var store = TouchStore.shared
    @ObservedObject private var library = TouchPackStore.shared
    @Environment(\.look) private var look

    var body: some View {
        Text("Control style").font(look.font(19, .bold))
        LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(140)), spacing: look.s(8))], spacing: look.s(8)) {
            ForEach(TouchPixelStyle.allCases) { style in
                ChunkyChoice(title: style.title,
                             selected: store.settings.buttonStyle == style && !chosenPack) {
                    store.settings.buttonStyle = style
                    store.settings.packStyle = nil
                }
            }
            ForEach(library.packs) { pack in
                ForEach(pack.styles, id: \.folder) { style in
                    let choice = TouchPackChoice(pack: pack.id, style: style.folder)
                    ChunkyChoice(title: pack.title(style), selected: store.settings.packStyle == choice) {
                        store.settings.packStyle = choice
                    }
                }
            }
        }
        if let pack = library.packs.first, let style = pack.styles.first(where: { $0.folder == "ans" }) ?? pack.styles.first {
            let choice = TouchPackChoice(pack: pack.id, style: style.folder)
            let on = store.settings.packStyle?.pack == pack.id && (web.map { store.layoutID(for: $0) } ?? store.layout(store.settings.defaultLayout).id) == "crosshair"
            ChunkyChoice(title: "\(pack.shortName) crosshair", symbol: "plus", selected: on) {
                if let web { store.settings.profileLayouts[web.id.uuidString] = "crosshair" } else { store.choose("crosshair") }
                if store.settings.packStyle?.pack != pack.id { store.settings.packStyle = choice }
            }
            LauncherNote("One tap: the Crosshair layout with this pack’s buttons. Any style above changes how they look.")
        }
        if library.packs.isEmpty {
            LauncherNote("PandaMine’s and other Bedrock touch styles appear here once you import the pack’s .mcaddon or .mcpack file. Blockintouch can’t include them: they belong to their makers.")
        }
        TouchPackOptions()
    }

    private var chosenPack: Bool { library.style(store.settings.packStyle) != nil }
}

/// Import, rename and remove the player's own Bedrock touch packs.
struct TouchPackOptions: View {
    @ObservedObject private var store = TouchStore.shared
    @ObservedObject private var library = TouchPackStore.shared
    @Environment(\.look) private var look
    @State private var picking = false
    @State private var renaming: TouchPack?
    @State private var newName = ""
    @State private var removing: TouchPack?

    private static let types: [UTType] = ["mcaddon", "mcpack"].compactMap { UTType(filenameExtension: $0) } + [.zip, .data] // .data: a file iOS has no type for is never greyed out

    var body: some View {
        VStack(alignment: .leading, spacing: look.s(16)) {
            Button { picking = true } label: {
                Label(library.importing ? "Importing…" : "Import PandaMine or another touch pack",
                      systemImage: "square.and.arrow.down.fill")
            }
            .buttonStyle(.chunky(.secondary, fill: true))
            .disabled(library.importing)
            .fileImporter(isPresented: $picking, allowedContentTypes: Self.types) { result in
                switch result {
                case .success(let url): library.importPack(from: url)
                case .failure(let error): library.message = error.localizedDescription
                }
            }
            LauncherNote("Your own Bedrock touch controls pack: its button textures are copied to this device and used as they are. Buttons it has no texture for keep Blockintouch’s art.")
            if let message = library.message { LauncherNote(message) }
            ForEach(library.packs) { pack in
                HStack(spacing: look.s(12)) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pack.name).font(look.font(17, .bold)).lineLimit(2)
                        LauncherNote("\(pack.styles.count) \(pack.styles.count == 1 ? "style" : "styles")"
                                     + (pack.version.isEmpty ? "" : " · v" + pack.version))
                    }
                    Spacer(minLength: 0)
                    Button { newName = pack.name; renaming = pack } label: { Image(systemName: "pencil") }
                        .buttonStyle(.chunkySecondary)
                        .accessibilityLabel("Rename " + pack.name)
                    Button { removing = pack } label: { Image(systemName: "trash.fill") }
                        .buttonStyle(.chunkyDestructive)
                        .accessibilityLabel("Remove " + pack.name)
                }
            }
            if store.settings.packStyle != nil {
                Button("Reset to built-in") { store.settings.packStyle = nil }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
        }
        .alert("Rename pack", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { pack in
            TextField("Name", text: $newName)
            Button("Rename") { library.rename(pack, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove this touch pack?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { pack in
            Button("Remove \(pack.name)", role: .destructive) { library.remove(pack) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Its textures are deleted from Blockintouch. Your original file stays where it is.") }
    }
}

/// Horizon's built-in touch controls, set up from a Blockintouch layout (written as touch-controls.json
/// when the game starts). Horizon on iOS has no in-game touch editor: the layout is chosen here.
struct HorizonTouchPanel: View {
    @ObservedObject private var store = TouchStore.shared
    @Environment(\.look) private var look

    var body: some View {
        let chosen = store.layout(store.settings.defaultLayout)
        LauncherPanel(title: "TOUCH CONTROLS") {
            LauncherNote("For Horizon, Classic Java and Geode. Java (Web) keeps a layout for each installation.")
            JavaTouchChoice()
            LauncherDivider()
            TouchStylePicker()
            LauncherDivider()
            Text("Layout").font(look.font(19, .bold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(140)), spacing: look.s(8))], spacing: look.s(8)) {
                ForEach(store.layouts) { layout in
                    ChunkyChoice(title: layout.name, selected: chosen.id == layout.id) {
                        store.choose(layout.id)
                    }
                }
            }
            Text(chosen.name + " · " + chosen.effectiveScheme.title).font(look.font(17, .bold))
            LauncherNote(chosen.detail)
            LauncherNote((store.settings.aims(chosen)
                          ? "Drag to look; only Attack and Use act. Drag from either to turn while you hold it."
                          : chosen.tapAim
                          ? "Drag to look. Tap a block or creature to use or hit it, hold to mine it (or to eat or draw what you hold)."
                          : "Tap the world to use or place, hold a finger still on it to mine, drag to look. Both act where the crosshair points.")
                         + " Hold a hotbar slot to drop its item (keep holding to drop the stack); slide along the hotbar to change slot. Controls a layout has no room for are behind its More button.")
            LauncherNote("Switching: the layout picked here is used the next time you press Play. To switch while playing, close Blockintouch from the app switcher, open it again, pick a layout here and press Play.")
            LauncherDivider()
            TouchAimingOptions()
            LauncherDivider()
            ChunkyToggle(title: "Left-handed", detail: "Mirror every control.", isOn: $store.settings.leftHanded)
            Text("Joystick sprint").font(look.font(17, .bold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(140)), spacing: look.s(8))], spacing: look.s(8)) {
                ChunkyChoice(title: "Dragged far", selected: store.settings.sprintLock && store.settings.sprintFar) {
                    store.settings.sprintLock = true
                    store.settings.sprintFar = true
                }
                ChunkyChoice(title: "Past the ring", selected: store.settings.sprintLock && !store.settings.sprintFar) {
                    store.settings.sprintLock = true
                    store.settings.sprintFar = false
                }
                ChunkyChoice(title: "Off", selected: !store.settings.sprintLock) { store.settings.sprintLock = false }
            }
            LauncherNote(!store.settings.sprintLock
                         ? "The joystick only walks. Sprint with the Sprint button."
                         : (store.settings.sprintFar
                            ? "Drag the joystick most of the way forward and you always sprint; a smaller push walks."
                            : "Drag the joystick forward past its ring to sprint; inside the ring you walk.")
                         + " A double tap forward sprints too. It lasts until you let go, and the joystick turns green.")
            Text("Sneak").font(look.font(17, .bold))
            HStack(spacing: look.s(8)) {
                ChunkyChoice(title: "Hold", selected: !store.settings.sneakToggles) { store.settings.sneakToggles = false }
                ChunkyChoice(title: "Toggle", selected: store.settings.sneakToggles) { store.settings.sneakToggles = true }
            }
            LauncherNote(store.settings.sneakToggles
                         ? "One tap starts sneaking, the next stops. This is the game's own Toggle Crouch option."
                         : "Sneak while you hold the button. Double-tap it to stay sneaking; double-tap again to stop.")
            Text("Sprint").font(look.font(17, .bold))
            HStack(spacing: look.s(8)) {
                ChunkyChoice(title: "Hold", selected: !store.settings.sprintToggles) { store.settings.sprintToggles = false }
                ChunkyChoice(title: "Toggle", selected: store.settings.sprintToggles) { store.settings.sprintToggles = true }
            }
            ChunkyToggle(title: "Toggle sneak and sprint in Bedrock layouts",
                         detail: "As Bedrock’s buttons do, whatever the two choices above say.",
                         isOn: $store.settings.bedrockToggles)
            LauncherDivider()
            ChunkyStepper(title: "Button size", value: percent(\.buttonScale), range: 50...200, step: 10, unit: "%")
            ChunkyStepper(title: "Look speed", value: percent(\.sensitivity), range: 10...300, step: 10, unit: "%")
            ChunkyStepper(title: "Button opacity", value: percent(\.opacity), range: 10...100, step: 5, unit: "%")
            LauncherDivider()
            ChunkyToggle(title: "Blockintouch overlay",
                         detail: "The overlay isn’t available. Horizon’s own controls are used.",
                         isOn: .constant(false))
                .disabled(true)
                .opacity(0.5)
        }
    }

    private func percent(_ key: WritableKeyPath<TouchSettings, Double>) -> Binding<Int> {
        Binding(get: { Int((store.settings[keyPath: key] * 100).rounded()) },
                set: { store.settings[keyPath: key] = Double($0) / 100 })
    }
}
