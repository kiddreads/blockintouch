// Horizon Setup's "Client features" section: Ultimate Client's HUDs, crosshair and zoom, built into
// the Horizon engine. Edits ultimate-client.json of the selected Horizon profile; the game's pause
// menu (Ultimate Client) changes the same settings in play.

import SwiftUI

struct HorizonClientPanel: View {
    @EnvironmentObject private var model: LauncherModel
    @StateObject private var features = HorizonClientFeatures()
    @Environment(\.look) private var look

    private var profile: GameProfile? {
        guard let profile = model.selectedProfile(for: .java), profile.engine == .horizon else { return nil }
        return profile
    }

    var body: some View {
        LauncherPanel(title: "CLIENT FEATURES") {
            if let profile {
                LauncherNote("Ultimate Client, built into Horizon. Everything is off until you turn it on. In the game: pause, then Ultimate Client.")
                Text(profile.name).font(look.font(17, .bold)).foregroundStyle(look.muted)
                content
            } else {
                LauncherNote("Make or pick a Horizon installation to set up its client features.")
            }
        }
        .onAppear { features.load(profile.map(AppPaths.instance)) }
        .onChange(of: profile?.id) { _ in features.load(profile.map(AppPaths.instance)) }
    }

    @ViewBuilder private var content: some View {
        Text("HUD").font(look.font(19, .bold))
        ForEach(HorizonClientFeatures.huds) { hud in
            hudRow(hud)
        }
        ChunkyToggle(title: "Direction (compass)", isOn: flag("hud.direction", false))
        ChunkyToggle(title: "Cooldown bar", detail: "Under the crosshair while your attack charges.",
                     isOn: flag("hud.cooldown_bar", false))
        LauncherDivider()
        Text("HUD style").font(look.font(19, .bold))
        ChunkyToggle(title: "Liquid Glass", detail: "Frosted HUD panels.", isOn: flag("style.glass", false))
        ChunkyStepper(title: "Background", value: number("style.opacity", 47), range: 0...100, step: 5, unit: "%")
        colorPicker("Text colour", key: "style.text_color")
        ChunkyToggle(title: "Text shadow", isOn: flag("style.shadow", true))
        LauncherDivider()
        ChunkyToggle(title: "Custom crosshair", isOn: flag("crosshair.enabled", false))
        if features.bool("crosshair.enabled", false) {
            choices(HorizonClientFeatures.shapes, selected: features.string("crosshair.shape", "cross")) {
                features.set("crosshair.shape", $0)
            }
            ChunkyStepper(title: "Size", value: number("crosshair.size", 5), range: 1...20)
            ChunkyStepper(title: "Gap", value: number("crosshair.gap", 2), range: 0...10)
            ChunkyStepper(title: "Thickness", value: number("crosshair.thickness", 1), range: 1...4)
            colorPicker("Colour", key: "crosshair.color")
            ChunkyToggle(title: "Outline", isOn: flag("crosshair.outline", true))
            ChunkyToggle(title: "Centre dot", isOn: flag("crosshair.dot", false))
        }
        LauncherDivider()
        ChunkyToggle(title: "Zoom", detail: "Hold C on a keyboard, or the Zoom touch button.", isOn: flag("zoom.enabled", false))
        if features.bool("zoom.enabled", false) {
            Text("Zoom level").font(look.font(19, .bold))
            choices(Self.levels, selected: zoomLevel) { features.set("zoom.level", Double($0) ?? 4) }
            ChunkyToggle(title: "Tap to toggle", detail: "A tap zooms in, the next zooms out.", isOn: flag("zoom.toggle", false))
            ChunkyToggle(title: "Zoom touch button", isOn: flag("zoom.touch_button", true))
            ChunkyToggle(title: "Smooth zoom", isOn: flag("zoom.smooth", true))
            ChunkyToggle(title: "Scroll changes level", isOn: flag("zoom.scroll", true))
            ChunkyToggle(title: "Slower turning while zoomed", isOn: flag("zoom.sensitivity", true))
        }
        LauncherDivider()
        LauncherNote("Every other module (PvP, visual, utility, performance and module HUDs) is in the game: Right Shift, the Mods touch button, or pause → Ultimate Client → Open click GUI. The HUD editor is there too.")
        LauncherDivider()
        Text("ANARCHY").font(look.font(14, .heavy)).tracking(1.2).foregroundStyle(look.muted)
        ChunkyToggle(title: "Anarchy mode",
                     detail: "Shows the hack modules (movement, combat, render, world) for anarchy servers where hacks are allowed, and single player. Hacks get you banned on most servers: on any server not in your list below they stay off until you confirm it in the game.",
                     isOn: flag("anarchy.mode", false))
        if features.bool("anarchy.mode", false) {
            Text("Anarchy servers").font(look.font(19, .bold))
            LauncherNote("Addresses where hacks are allowed, separated by commas. Single player and LAN are always allowed.")
            ChunkyField(placeholder: "play.example.net, 2b2t.org", text: Binding(
                get: { features.string("anarchy.servers", "") },
                set: { features.set("anarchy.servers", $0) }))
        }
    }

    private func hudRow(_ hud: HorizonClientFeatures.Hud) -> some View {
        let place = features.place(hud)
        return VStack(alignment: .leading, spacing: look.s(8)) {
            ChunkyToggle(title: hud.title, isOn: Binding(
                get: { place != "off" },
                set: { features.setPlace(hud, $0 ? hud.home : "off") }))
            if place != "off" {
                choices(HorizonClientFeatures.corners, selected: place) { features.setPlace(hud, $0) }
            }
        }
    }

    private func choices(_ options: [(key: String, title: String)], selected: String,
                         pick: @escaping (String) -> Void) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(110)), spacing: look.s(8))], spacing: look.s(8)) {
            ForEach(options, id: \.key) { option in
                ChunkyChoice(title: option.title, selected: option.key == selected) { pick(option.key) }
            }
        }
    }

    private func colorPicker(_ title: String, key: String) -> some View {
        let selected = features.int(key, 0)
        let options = HorizonClientFeatures.colors.enumerated().map { (key: String($0.offset), title: $0.element) }
        return VStack(alignment: .leading, spacing: look.s(8)) {
            Text(title).font(look.font(19, .bold))
            choices(options, selected: String(selected)) { features.set(key, Int($0) ?? 0) }
        }
    }

    private func flag(_ key: String, _ fallback: Bool) -> Binding<Bool> {
        Binding(get: { features.bool(key, fallback) }, set: { features.set(key, $0) })
    }

    private func number(_ key: String, _ fallback: Int) -> Binding<Int> {
        Binding(get: { features.int(key, fallback) }, set: { features.set(key, $0) })
    }

    private static let levels: [(key: String, title: String)] =
        [2.0, 3, 4, 6, 8, 10, 15, 30].map { (key: String($0), title: String(format: "%gx", $0)) }

    /// The saved level as one of the choices' keys (the game's slider can set any half step).
    private var zoomLevel: String {
        let level = features.double("zoom.level", 4)
        let nearest = Self.levels.min { abs((Double($0.key) ?? 0) - level) < abs((Double($1.key) ?? 0) - level) }
        return nearest?.key ?? "4.0"
    }
}
