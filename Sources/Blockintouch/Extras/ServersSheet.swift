// An installation's server list (the game's own servers.dat) with live answers from each server.

import SwiftUI

struct ServersSheet: View {
    let profile: GameProfile
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var list: ServerList?
    @State private var answers: [String: Answer] = [:]
    @State private var message: String?
    /// Being added (id nil) or edited.
    @State private var editing: Draft?
    @State private var name = ""
    @State private var address = ""
    @State private var removing: SavedServer?
    @State private var asking: Task<Void, Never>?

    private enum Answer: Equatable {
        case asking
        case silent
        case status(ServerStatus)
    }

    private struct Draft: Identifiable {
        var server: SavedServer?
        var id: Int { server?.id ?? -1 }
    }

    private var instance: URL { AppPaths.instance(profile) }
    private var canJoin: Bool { QuickPlay.supports(profile.engine, minecraft: profile.version, world: false) }
    private var offlineAccount: Bool { model.accounts.account(for: profile)?.isOffline == true }

    var body: some View {
        LauncherSheetScaffold(title: "Servers", subtitle: profile.name + " · " + profile.launcherVersionText,
                              close: { model.sheet = nil }) {
            ExtrasMessage(text: message)
            AmethystAppNote(profile: profile)
            if offlineAccount { LauncherNote(AccountService.serversNeedMicrosoft) }
            if !canJoin {
                LauncherNote("This list is the game’s own. \(profile.engine.title) can’t join a server at launch: pick it in Multiplayer.")
            }
            if let list, list.servers.isEmpty {
                LauncherEmpty(title: "No servers yet", message: "Add a server’s address here, or in the game.",
                              symbol: "server.rack")
            }
            ForEach(list?.servers ?? []) { server in card(server, first: server.id == list?.servers.first?.id) }
        } footer: {
            HStack(spacing: look.s(12)) {
                Button { ask() } label: { Label("REFRESH", systemImage: "arrow.clockwise") }
                    .buttonStyle(.chunky(.secondary, fill: true, height: 64))
                Button {
                    name = ""
                    address = ""
                    editing = Draft(server: nil)
                } label: { Label("ADD SERVER", systemImage: "plus.circle.fill") }
                    .buttonStyle(.chunky(.primary, fill: true, height: 64))
                    .disabled(list == nil)
            }
        }
        .task { load() }
        .onDisappear { asking?.cancel() }
        .alert(editing?.server == nil ? "Add server" : "Edit server",
               isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { draft in
            TextField("Address, like play.example.org", text: $address)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            TextField("Name", text: $name)
            Button("Save") { save(draft) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove this server?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { server in
            Button("Remove", role: .destructive) { change { $0.remove(server.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { server in Text(server.name) }
    }

    private func card(_ server: SavedServer, first: Bool) -> some View {
        let answer = answers[server.address]
        var live: ServerStatus?
        if case .status(let status) = answer { live = status }
        return LauncherPanel(title: "") {
            HStack(alignment: .top, spacing: look.s(14)) {
                Group {
                    if let data = live?.icon ?? server.icon, let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
                    } else {
                        Image(systemName: "server.rack").font(look.font(28, .bold)).foregroundStyle(look.mint)
                    }
                }
                .frame(width: look.s(64), height: look.s(64))
                .background(look.surface, in: RoundedRectangle(cornerRadius: look.radius(14)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(ServerPingProtocol.plain(server.name)).font(look.font(20, .heavy)).lineLimit(2)
                    Text(server.address).font(look.font(15)).foregroundStyle(look.muted).lineLimit(1)
                    if let live {
                        if !live.motd.isEmpty { Text(live.motd).font(look.font(15)).lineLimit(2) }
                        Text(summary(live)).font(look.font(15, .bold)).foregroundStyle(look.mint)
                    } else {
                        Text(answer == .silent ? "No answer" : "Asking…")
                            .font(look.font(15, .bold)).foregroundStyle(look.muted)
                    }
                }
                Spacer(minLength: 0)
            }
            LauncherFlow(spacing: look.s(8)) {
                if canJoin {
                    Button { model.play(profile, opening: .server(server.address)) } label: {
                        Label("PLAY HERE", systemImage: "play.fill")
                    }
                    .buttonStyle(.chunky(.primary))
                    .disabled(offlineAccount || model.launch != nil)
                }
                Button {
                    name = server.name
                    address = server.address
                    editing = Draft(server: server)
                } label: { Label("Edit", systemImage: "pencil") }
                    .buttonStyle(.chunky(.secondary))
                if !first {
                    Button { change { $0.moveUp(server.id) } } label: { Image(systemName: "arrow.up") }
                        .buttonStyle(.chunky(.secondary))
                        .accessibilityLabel("Move " + server.name + " up")
                }
                Button { removing = server } label: { Image(systemName: "trash.fill") }
                    .buttonStyle(.chunkyDestructive)
                    .accessibilityLabel("Remove " + server.name)
            }
        }
    }

    private func summary(_ status: ServerStatus) -> String {
        var parts = ["\(status.online) / \(status.max) players"]
        if !status.version.isEmpty { parts.append(status.version) }
        if let latency = status.latency { parts.append("\(latency) ms") }
        return parts.joined(separator: " · ")
    }

    private func load() {
        do {
            list = try ServerList(instance: instance)
            ask()
        } catch {
            list = nil
            message = "servers.dat couldn’t be read, so it was left as it is. The game may still open it."
        }
    }

    private func save(_ draft: Draft) {
        guard let clean = ServerAddress.clean(address) else {
            message = "That address can’t be used. It looks like play.example.org or 192.168.1.5:25565."
            return
        }
        let title = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        change { list in
            if let server = draft.server {
                list.update(server.id, name: title, address: clean)
            } else {
                list.add(name: title, address: clean)
            }
        }
    }

    private func change(_ edit: (inout ServerList) -> Void) {
        guard var changed = list else { return }
        message = nil
        edit(&changed)
        do {
            try changed.save(instance: instance)
            list = changed
            ask()
        } catch {
            message = error.localizedDescription
        }
    }

    /// Asks every server, a few at a time.
    private func ask() {
        asking?.cancel()
        let addresses = Array(Set((list?.servers ?? []).map(\.address)))
        for address in addresses { answers[address] = .asking }
        asking = Task {
            await withTaskGroup(of: (String, Answer).self) { group in
                var waiting = addresses[...]
                func next() {
                    guard let address = waiting.popFirst() else { return }
                    group.addTask {
                        let status = try? await ServerPing.status(of: address)
                        return (address, status.map(Answer.status) ?? .silent)
                    }
                }
                for _ in 0..<5 { next() }
                for await (address, answer) in group {
                    if Task.isCancelled { break }
                    answers[address] = answer
                    next()
                }
            }
        }
    }
}
