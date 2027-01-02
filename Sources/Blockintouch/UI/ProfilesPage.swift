// Installations: each one a name, an engine, a version, a loader and an icon.

import SwiftUI

struct ProfilesPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        let list = model.profiles(for: model.edition)
        LauncherPageShell(title: "Installations",
                          subtitle: model.edition == .bedrock
                              ? "Bedrock Edition · builds are shared between installations"
                              : "Java Edition · each with its own worlds, packs and mods") {
            Button {
                model.sheet = .editor(nil, model.edition == .bedrock ? .bedrockIPA : .horizon)
            } label: { Label("NEW INSTALLATION", systemImage: "plus.circle.fill") }
                .buttonStyle(.chunky(.primary, height: 64))
        } content: {
            if list.isEmpty {
                LauncherPanel(title: "") {
                    LauncherEmpty(title: "No \(model.edition.title) installations yet",
                                  message: "Make one, pick how it runs, and press Play.",
                                  art: model.edition.launcherArt)
                }
            } else {
                LazyVGrid(columns: look.columns(330), spacing: look.s(14)) {
                    ForEach(list) { profile in card(profile) }
                }
            }
        }
    }

    private func card(_ profile: GameProfile) -> some View {
        let selected = profile.id == model.selectedProfile?.id
        return LauncherPanel(title: "", selected: selected) {
            Button { model.select(profile) } label: {
                HStack(spacing: look.s(14)) {
                    LauncherProfileIcon(icon: profile.icon, size: look.s(72))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(profile.name).font(look.font(22, .heavy)).lineLimit(2)
                        Text(profile.launcherSubtitle).font(look.font(15)).foregroundStyle(look.muted).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if selected { Image(systemName: "checkmark.circle.fill").font(look.font(24)).foregroundStyle(look.mint) }
                }
            }
            .buttonStyle(ChunkyTileStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])
            EngineBadges(engine: profile.engine)
            LauncherDetail(title: LauncherFormat.lastPlayed(profile.lastPlayed), value: LauncherFormat.playtime(profile.playSeconds))
            Button {
                model.select(profile)
                model.page = .play
                model.play(profile)
            } label: { Label("PLAY", systemImage: "play.fill") }
                .buttonStyle(.chunky(.primary, fill: true, height: 68))
                .disabled(model.launch != nil)
            HStack(spacing: look.s(10)) {
                action("Edit", "slider.horizontal.3") { model.sheet = .editor(profile, profile.engine) }
                action("Copy", "plus.square.on.square") { model.duplicate(profile) }
                if !profile.hasTools && profile.engine != .flame {
                    action("Worlds", "globe.americas.fill") {
                        model.select(profile)
                        model.page = .content
                    }
                }
                Button { model.confirmDelete(profile) } label: {
                    LauncherAssetImage(file: LauncherArt.trash, pixel: true, fallback: "trash.fill")
                        .frame(width: look.s(22), height: look.s(22))
                }
                .buttonStyle(.chunkyDestructive)
                .accessibilityLabel("Delete " + profile.name)
            }
            if profile.hasTools { InstallationTools(profile: profile) }
        }
    }

    private func action(_ title: String, _ symbol: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(look.font(18, .bold))
                Text(title).font(look.font(13, .heavy)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.chunky(.secondary, fill: true, height: 60))
    }
}

/// The Play bar's installation picker.
struct ProfilePickerSheet: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        LauncherSheetScaffold(title: "Choose an installation", subtitle: model.edition.title, close: { model.sheet = nil }) {
            ForEach(model.profiles(for: model.edition)) { profile in
                let selected = profile.id == model.selectedProfile?.id
                Button {
                    model.select(profile)
                    model.sheet = nil
                } label: {
                    HStack(spacing: look.s(14)) {
                        LauncherProfileIcon(icon: profile.icon, size: look.s(60))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(profile.name).font(look.font(20, .heavy)).lineLimit(1)
                            Text(profile.launcherSubtitle).font(look.font(15)).foregroundStyle(look.muted).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        if selected { Image(systemName: "checkmark.circle.fill").font(look.font(26)).foregroundStyle(look.mint) }
                    }
                    .padding(look.s(14))
                    .background(look.panel, in: RoundedRectangle(cornerRadius: look.radius(22)))
                    .overlay(RoundedRectangle(cornerRadius: look.radius(22))
                        .strokeBorder(selected ? look.mint : look.border, lineWidth: selected ? 3 : 1.5))
                }
                .buttonStyle(ChunkyTileStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        } footer: {
            HStack(spacing: look.s(12)) {
                Button("Manage") {
                    model.sheet = nil
                    model.page = .installations
                }
                .buttonStyle(.chunky(.secondary, fill: true))
                Button("New installation") {
                    model.sheet = .editor(nil, model.edition == .bedrock ? .bedrockIPA : .horizon)
                }
                .buttonStyle(.chunky(.primary, fill: true))
            }
        }
    }
}
