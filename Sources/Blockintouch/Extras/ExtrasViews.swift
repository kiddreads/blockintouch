// The entry points to the installation tools (worlds, servers, screenshots, game settings, crash help)
// and skins, and what their sheets share.

import SwiftUI

enum ExtrasSheet: Identifiable, Hashable {
    case worlds(UUID), servers(UUID), screenshots(UUID), gameSettings(UUID), crash(UUID)
    /// The account's id.
    case skins(String)

    var id: String {
        switch self {
        case .worlds(let id): "worlds:" + id.uuidString
        case .servers(let id): "servers:" + id.uuidString
        case .screenshots(let id): "screenshots:" + id.uuidString
        case .gameSettings(let id): "settings:" + id.uuidString
        case .crash(let id): "crash:" + id.uuidString
        case .skins(let id): "skins:" + id
        }
    }
}

struct ExtrasSheetView: View {
    let sheet: ExtrasSheet
    @EnvironmentObject private var model: LauncherModel

    var body: some View {
        switch sheet {
        case .worlds(let id): with(id) { WorldsSheet(profile: $0) }
        case .servers(let id): with(id) { ServersSheet(profile: $0) }
        case .screenshots(let id): with(id) { ScreenshotsSheet(profile: $0) }
        case .gameSettings(let id): with(id) { GameSettingsSheet(profile: $0) }
        case .crash(let id): with(id) { CrashHelpSheet(profile: $0) }
        case .skins(let id):
            if let account = model.accounts.accounts.first(where: { $0.id == id }) { SkinsSheet(account: account) }
        }
    }

    @ViewBuilder private func with<Content: View>(_ id: UUID, @ViewBuilder _ content: (GameProfile) -> Content) -> some View {
        if let profile = model.profiles.first(where: { $0.id == id }) { content(profile) }
    }
}

extension LauncherModel {
    func open(_ extra: ExtrasSheet) { sheet = .extras(extra) }

    /// Starts the installation straight into a world or a server, from one of the tool sheets.
    func play(_ profile: GameProfile, opening target: QuickPlay.Target) {
        sheet = nil
        page = .play
        let once = QuickPlay.profile(profile, opening: target)
        // after the sheet has gone: the game takes the window
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.play(once) }
    }
}

extension GameProfile {
    /// The tools work on a Java installation's own game folder (Horizon, Geode, Classic Java).
    var hasTools: Bool { engine == .horizon || engine == .geode || engine == .amethyst }
}

/// The row of buttons on Play and on each installation card.
struct InstallationTools: View {
    let profile: GameProfile
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(96)), spacing: look.s(8))], spacing: look.s(8)) {
            button("Worlds", "globe.americas.fill", .worlds(profile.id))
            button("Servers", "server.rack", .servers(profile.id))
            button("Screenshots", "photo.fill", .screenshots(profile.id))
            button("Game settings", "slider.horizontal.3", .gameSettings(profile.id))
            button("Crash help", "stethoscope", .crash(profile.id))
        }
    }

    private func button(_ title: String, _ symbol: String, _ sheet: ExtrasSheet) -> some View {
        Button { model.open(sheet) } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(look.font(18, .bold))
                Text(title).font(look.font(13, .heavy)).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.chunky(.secondary, fill: true, height: 60))
    }
}

/// A sheet's line about what just happened or went wrong.
struct ExtrasMessage: View {
    let text: String?
    @Environment(\.look) private var look

    var body: some View {
        if let text {
            Text(text).font(look.font(16, .semibold)).foregroundStyle(LauncherLook.sand)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Without built-in Java, Classic Java is the separate Amethyst app, which keeps its own files.
struct AmethystAppNote: View {
    let profile: GameProfile

    var body: some View {
        if profile.engine == .amethyst && !EmbeddedJava.active {
            LauncherNote("Classic Java runs in the Amethyst app here, which has its own files. This is Blockintouch’s folder for the installation.")
        }
    }
}

/// Runs file work off the main thread.
func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .userInitiated, operation: work).value
}
