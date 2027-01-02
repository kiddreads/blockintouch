// Which touch controls Classic Java and Geode play: the ones chosen in Blockintouch, or each
// engine's own. Chosen in the TOUCH CONTROLS panel; the two engines' sheets lead there.

import SwiftUI

struct JavaTouchChoice: View {
    @ObservedObject private var store = TouchStore.shared
    @Environment(\.look) private var look

    var body: some View {
        Text("In Classic Java and Geode").font(look.font(17, .bold))
        HStack(spacing: look.s(8)) {
            ChunkyChoice(title: "Blockintouch controls", selected: !store.settings.engineOwnControls) {
                store.settings.engineOwnControls = false
            }
            ChunkyChoice(title: "Engine’s own", selected: store.settings.engineOwnControls) {
                store.settings.engineOwnControls = true
            }
        }
        LauncherNote(store.settings.engineOwnControls
                     ? "Each plays the layout made in it. What you pick here is then for Horizon only."
                     : "The same layout, style and choices as in Horizon. Two differences: tapping acts at the crosshair, not under your finger, and a pack’s buttons don’t change when you fly or swim. Not in the separate Amethyst app.")
    }
}

/// In an engine's own sheet: what its games will use, and the way to change it.
struct JavaTouchShortcut: View {
    @EnvironmentObject private var model: LauncherModel
    @ObservedObject private var store = TouchStore.shared
    @Environment(\.look) private var look

    var body: some View {
        LauncherNote(store.settings.engineOwnControls
                     ? "Games use the engine’s own touch layout."
                     : "Games use your Blockintouch layout: \(store.layout(store.settings.defaultLayout).name).")
        Button {
            model.sheet = nil
            model.edition = .java
            model.page = .horizon
        } label: { Label("Blockintouch touch controls", systemImage: "hand.tap.fill") }
            .buttonStyle(.chunky(.secondary, fill: true))
    }
}
