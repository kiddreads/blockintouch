// An installation's worlds: open, back up, restore, copy, rename, share, delete and import.

import SwiftUI
import UniformTypeIdentifiers

struct WorldsSheet: View {
    let profile: GameProfile
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var worlds: [WorldInfo] = []
    @State private var backups: [WorldBackup] = []
    @State private var loaded = false
    @State private var busy: String?
    @State private var message: String?
    @State private var renaming: WorldInfo?
    @State private var newName = ""
    @State private var deleting: WorldInfo?
    @State private var restoring: WorldBackup?
    @State private var removing: WorldBackup?
    @State private var shared: LauncherShareItem?
    @State private var importing = false

    private var instance: URL { AppPaths.instance(profile) }
    private var backupsFolder: URL { WorldStore.backupsFolder(in: AppPaths.documents, name: profile.name, id: profile.id) }
    private var locked: Bool { busy != nil || model.launch != nil }

    var body: some View {
        LauncherSheetScaffold(title: "Worlds", subtitle: profile.name + " · " + profile.launcherVersionText,
                              close: { model.sheet = nil }) {
            if let busy { LauncherProgressCard(progress: TaskProgress(title: busy)) }
            ExtrasMessage(text: message)
            AmethystAppNote(profile: profile)
            if loaded && worlds.isEmpty {
                LauncherEmpty(title: "No worlds yet",
                              message: "Worlds you make in the game appear here. You can also import a world’s zip.",
                              art: LauncherArt.worldsBlock)
            }
            ForEach(worlds) { world in card(world) }
            if !backups.isEmpty {
                LauncherPanel(title: "BACKUPS") {
                    ForEach(backups) { backup in row(backup) }
                    LauncherNote("In the Files app under Blockintouch → World Backups. Deleting the installation keeps them.")
                }
            }
        } footer: {
            HStack(spacing: look.s(12)) {
                Button { importing = true } label: { Label("IMPORT ZIP", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.chunky(.secondary, fill: true, height: 64))
                    .disabled(locked)
                Button("DONE") { model.sheet = nil }.buttonStyle(.chunky(.primary, fill: true, height: 64))
            }
        }
        .task { await reload() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
            guard case .success(let file) = result else { return }
            let saves = WorldStore.saves(instance)
            run("Importing the world") {
                try Files.reading(file) { _ = try WorldStore.restore($0, into: saves) }
            }
        }
        .sheet(item: $shared) { item in LauncherShareSheet(items: [item.url]).ignoresSafeArea() }
        .alert("Rename world", isPresented: present($renaming), presenting: renaming) { world in
            TextField("Name", text: $newName)
            Button("Rename") {
                let name = newName, folder = world.folder
                run("Renaming") { try WorldStore.rename(folder, to: name) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this world?", isPresented: present($deleting), titleVisibility: .visible,
                            presenting: deleting) { world in
            Button("Back up, then delete", role: .destructive) { delete(world, backingUp: true) }
            Button("Delete without a backup", role: .destructive) { delete(world, backingUp: false) }
            Button("Cancel", role: .cancel) {}
        } message: { world in Text("“\(world.name)” is removed from this installation.") }
        .confirmationDialog("Restore this backup?", isPresented: present($restoring), titleVisibility: .visible,
                            presenting: restoring) { backup in
            Button("Put it back") { restore(backup, replacing: true) }
            Button("Add it as a copy") { restore(backup, replacing: false) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("“Put it back” keeps the world you have now as “(before restore)”.") }
        .confirmationDialog("Delete this backup?", isPresented: present($removing), titleVisibility: .visible,
                            presenting: removing) { backup in
            Button("Delete backup", role: .destructive) {
                let file = backup.file
                run("Deleting") { try FileManager.default.removeItem(at: file) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { backup in Text(backup.file.lastPathComponent) }
    }

    private func card(_ world: WorldInfo) -> some View {
        LauncherPanel(title: "") {
            HStack(spacing: look.s(14)) {
                Group {
                    if let icon = world.icon, let image = UIImage(contentsOfFile: icon.path) {
                        Image(uiImage: image).resizable().interpolation(.none).scaledToFill()
                    } else {
                        LauncherAssetImage(file: LauncherArt.worldsBlock).padding(look.s(8))
                    }
                }
                .frame(width: look.s(64), height: look.s(64))
                .background(look.surface)
                .clipShape(RoundedRectangle(cornerRadius: look.radius(14)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(world.name).font(look.font(20, .heavy)).lineLimit(2)
                    Text(details(world)).font(look.font(15)).foregroundStyle(look.muted)
                    if world.damaged {
                        Text("level.dat can’t be read. Restore a backup if the game can’t open it.")
                            .font(look.font(15)).foregroundStyle(LauncherLook.sand)
                    }
                }
                Spacer(minLength: 0)
            }
            if QuickPlay.supports(profile.engine, minecraft: profile.version, world: true), !world.damaged {
                Button { model.play(profile, opening: .world(world.folderName)) } label: {
                    Label("PLAY THIS WORLD", systemImage: "play.fill")
                }
                .buttonStyle(.chunky(.primary, fill: true, height: 60))
                .disabled(locked)
            }
            LauncherFlow(spacing: look.s(8)) {
                action("Back up", "archivebox.fill") {
                    let folder = world.folder, into = backupsFolder
                    run("Backing up " + world.name) { _ = try WorldStore.backup(folder, into: into) }
                }
                action("Copy", "plus.square.on.square") {
                    let folder = world.folder
                    run("Copying " + world.name) { try WorldStore.duplicate(folder) }
                }
                if !world.damaged {
                    action("Rename", "pencil") {
                        newName = world.name
                        renaming = world
                    }
                }
                action("Share", "square.and.arrow.up") { share(world) }
                Button { deleting = world } label: { Image(systemName: "trash.fill") }
                    .buttonStyle(.chunkyDestructive)
                    .disabled(locked)
                    .accessibilityLabel("Delete " + world.name)
            }
        }
    }

    private func action(_ title: String, _ symbol: String, run: @escaping () -> Void) -> some View {
        Button(action: run) { Label(title, systemImage: symbol) }
            .buttonStyle(.chunky(.secondary))
            .disabled(locked)
    }

    private func row(_ backup: WorldBackup) -> some View {
        HStack(spacing: look.s(10)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(backup.file.deletingPathExtension().lastPathComponent).font(look.font(17, .bold)).lineLimit(2)
                Text(LauncherFormat.bytes(backup.bytes)).font(look.font(15)).foregroundStyle(look.muted)
            }
            Spacer(minLength: 0)
            Button("Restore") { restoring = backup }.buttonStyle(.chunky(.secondary)).disabled(locked)
            Button { shared = LauncherShareItem(url: backup.file) } label: { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(.chunky(.secondary))
                .accessibilityLabel("Share this backup")
            Button { removing = backup } label: { Image(systemName: "trash.fill") }
                .buttonStyle(.chunkyDestructive).disabled(locked)
                .accessibilityLabel("Delete this backup")
        }
    }

    private func details(_ world: WorldInfo) -> String {
        var parts: [String] = []
        if !world.mode.isEmpty { parts.append(world.mode + (world.cheats ? " · cheats" : "")) }
        if let version = world.version { parts.append(version) }
        if let played = world.lastPlayed { parts.append(LauncherFormat.lastPlayed(played)) }
        parts.append(LauncherFormat.bytes(world.bytes))
        return parts.joined(separator: " · ")
    }

    private func delete(_ world: WorldInfo, backingUp: Bool) {
        let folder = world.folder, into = backupsFolder, saves = WorldStore.saves(instance)
        run("Deleting " + world.name) {
            // no backup, no delete
            if backingUp { _ = try WorldStore.backup(folder, into: into) }
            try WorldStore.delete(folder, in: saves)
        }
    }

    private func restore(_ backup: WorldBackup, replacing: Bool) {
        let file = backup.file, saves = WorldStore.saves(instance)
        run("Restoring the backup") { try WorldStore.restore(file, into: saves, replacing: replacing) }
    }

    private func share(_ world: WorldInfo) {
        let folder = world.folder
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        run("Zipping " + world.name) {
            try? FileManager.default.removeItem(at: temporary)
            return try WorldStore.backup(folder, into: temporary)
        } then: { zip in
            shared = LauncherShareItem(url: zip)
        }
    }

    private func run<T: Sendable>(_ title: String, _ work: @escaping @Sendable () throws -> T,
                                  then: ((T) -> Void)? = nil) {
        guard busy == nil else { return }
        busy = title
        message = nil
        Task {
            do {
                let result = try await offMain(work)
                then?(result)
            } catch {
                Log.error(.launcher, "Worlds: \(title): \(error.localizedDescription)")
                message = error.localizedDescription
            }
            await reload()
            model.revision += 1
            busy = nil
        }
    }

    private func reload() async {
        let instance = instance, folder = backupsFolder
        let found = try? await offMain { (WorldStore.list(instance), WorldStore.backups(in: folder)) }
        (worlds, backups) = found ?? ([], [])
        loaded = true
    }

    private func present<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}
