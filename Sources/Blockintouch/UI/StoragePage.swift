// Settings → Storage: what takes up space, deleting it, and a backup of worlds and settings.
// Nothing here is removed except by these buttons (and their twins on the other pages).

import SwiftUI
import ZIPFoundation

/// Sizes of everything Blockintouch keeps. `measure` walks the disk: call it off the main thread.
private struct StorageReport: Sendable {
    struct Folder: Identifiable, Sendable {
        var id: URL { url }
        var url: URL
        var bytes: Int64
        var worlds: [Folder] = []
    }

    var versions: [Folder] = []
    var download: Int64 = 0
    var builds: [String: Int64] = [:]
    var instances: [Folder] = []
    var logs: Int64 = 0
    var temporary: Int64 = 0
    var imports: Int64 = 0
    var unfinished: [URL] = []
    var unfinishedBytes: Int64 = 0
    /// Java (Web): imported clients, each installation's browser storage, and copies in Files.
    var webClients: [String: Int64] = [:]
    var webSaves: [UUID: Int64] = [:]
    var webBackups: Int64 = 0
    var webExports: Int64 = 0
    var webDownloads: Int64 = 0

    var total: Int64 {
        let folders = (versions + instances).reduce(0) { $0 + $1.bytes }
        let web = webClients.values.reduce(0, +) + webSaves.values.reduce(0, +) + webBackups + webExports + webDownloads
        return folders + builds.values.reduce(0, +) + download + logs + temporary + imports + unfinishedBytes + web
    }

    static var temporaryFolders: [URL] {
        let manager = FileManager.default
        return [manager.temporaryDirectory] + manager.urls(for: .cachesDirectory, in: .userDomainMask)
    }

    static func contents(_ folder: URL, hidden: Bool = false) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                      options: hidden ? [] : .skipsHiddenFiles)) ?? []
    }

    static func measure(builds: [(id: String, file: URL)]) -> StorageReport {
        func folder(_ url: URL) -> Folder { Folder(url: url, bytes: Files.size(url)) }
        func sorted(_ urls: [URL]) -> [URL] {
            urls.filter(Files.isDirectory).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        var report = StorageReport()
        report.versions = sorted(contents(AppPaths.horizonResources)).map(folder)
        report.download = Files.size(HorizonPreparer.work)
        for build in builds { report.builds[build.id] = Files.size(build.file) }
        let instances = sorted(contents(AppPaths.documents.appendingPathComponent("Instances", isDirectory: true)))
        report.instances = instances.map { url in
            var instance = folder(url)
            instance.worlds = sorted(contents(url.appendingPathComponent("saves", isDirectory: true))).map(folder)
            return instance
        }
        report.logs = Files.size(Log.directory)
        report.temporary = temporaryFolders.reduce(0) { $0 + Files.size($1) }
        report.imports = Files.size(AppPaths.inbox)
        // Staging left behind when the app was closed in the middle of an import or download.
        let staging = [AppPaths.horizonResources, AppPaths.bedrockBuilds]
            + instances.map { $0.appendingPathComponent("saves", isDirectory: true) }
        report.unfinished = staging.flatMap { contents($0, hidden: true) }.filter { url in
            [".import-", ".prepare-", ".old-"].contains { url.lastPathComponent.hasPrefix($0) }
        }
        report.unfinishedBytes = report.unfinished.reduce(0) { $0 + Files.size($1) }
        return report
    }
}

/// Worlds, settings, installations and touch layouts in one zip. Accounts stay out.
private enum Backup {
    private static let stateFiles = ["settings.json", "profiles.json", "touchpad.json"]

    static func zip() throws -> URL {
        let manager = FileManager.default
        var items = stateFiles.map { (path: "state/" + $0, file: AppPaths.state.appendingPathComponent($0)) }
        items.append((path: "touch-controls.json", file: HorizonTouchFile.url))
        items.removeAll { !Files.exists($0.file) }
        for instance in StorageReport.contents(AppPaths.documents.appendingPathComponent("Instances", isDirectory: true)) {
            let saves = instance.appendingPathComponent("saves", isDirectory: true)
            guard let walker = manager.enumerator(atPath: saves.path) else { continue }
            while let path = walker.nextObject() as? String {
                guard walker.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
                items.append((path: "Instances/\(instance.lastPathComponent)/saves/\(path)", file: saves.appendingPathComponent(path)))
            }
        }
        guard !items.isEmpty else { throw BlockintouchError.message("There is nothing to back up yet.") }
        // The same scratch folder as world exports: the last export is cleared first.
        let folder = manager.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        try? manager.removeItem(at: folder)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try Files.requireSpace(items.reduce(0) { $0 + Files.size($1.file) })
        let day = Date().formatted(.iso8601.year().month().day())
        let target = folder.appendingPathComponent("Blockintouch backup \(day).zip")
        let archive = try Archive(url: target, accessMode: .create)
        for item in items {
            try autoreleasepool {
                try archive.addEntry(with: item.path, fileURL: item.file, compressionMethod: .deflate)
            }
        }
        return target
    }
}

extension LauncherModel {
    fileprivate func exportBackup() {
        guard working == nil, launch == nil else { return }
        working = TaskProgress(title: "Packing backup", detail: "Worlds and settings")
        Task {
            do {
                sheet = .share(try await Task.detached(priority: .userInitiated) { try Backup.zip() }.value)
            } catch {
                fail("Couldn’t make the backup", error.localizedDescription)
            }
            working = nil
        }
    }
}

@MainActor
struct StoragePage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var report: StorageReport?
    /// Bumped after this page's own deletes; the others bump the model's revision.
    @State private var cleared = 0

    private var busy: Bool { model.working != nil || model.launch != nil || model.downloading }

    var body: some View {
        LauncherPageShell(title: "Storage",
                          subtitle: report.map { "Blockintouch is using " + LauncherFormat.bytes($0.total) } ?? "Measuring…") {
            if !look.compact {
                Button { model.page = .settings } label: { Label("Settings", systemImage: "chevron.left") }
                    .buttonStyle(.chunkySecondary)
            }
        } content: {
            LauncherColumns {
                if let report {
                    java(report)
                    web(report)
                    bedrock(report)
                    instances(report)
                    other(report)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } aside: {
                keeping
            }
        }
        .task(id: "\(model.revision).\(cleared).\(model.working == nil)") {
            let builds = model.bedrock.builds.map { (id: $0.id, file: model.bedrock.fileURL(for: $0)) }
            var measured = await Task.detached(priority: .utility) { StorageReport.measure(builds: builds) }.value
            let clients = model.webBuilds.builds.map { (id: $0.id, folder: model.webBuilds.folder($0)) }
            let stores = await WebSaves.stored()
            let folders = stores.map { (id: $0, folder: WebSaves.dataFolder($0)) }
            let (backups, exports, downloads) = (WebSaves.backups, WebSaves.exports, WebSaves.downloads)
            measured = await Task.detached(priority: .utility) { [measured] in
                var report = measured
                for client in clients { report.webClients[client.id] = Files.size(client.folder) }
                for store in folders { report.webSaves[store.id] = store.folder.map(Files.size) ?? 0 }
                report.webBackups = Files.size(backups)
                report.webExports = Files.size(exports)
                report.webDownloads = Files.size(downloads)
                return report
            }.value
            if !Task.isCancelled { report = measured }
        }
    }

    private var keeping: some View {
        LauncherPanel(title: "KEEPING YOUR FILES") {
            LauncherNote("Everything stays until you delete it here. Updating or re-signing Blockintouch with the same bundle id keeps it.")
            LauncherNote("Deleting the Blockintouch app deletes all of its data: that is how iOS works. Export a backup first.")
            Button { model.exportBackup() } label: { Label("Export backup to Files", systemImage: "square.and.arrow.up.fill") }
                .buttonStyle(.chunky(.primary, fill: true, height: 64))
                .disabled(busy)
            LauncherNote("Java worlds, settings, installations and touch layouts. No sign-ins, game files or Minecraft for iOS worlds. Java (Web) worlds aren’t in it: export them from their installation’s settings.")
        }
    }

    private func java(_ report: StorageReport) -> some View {
        LauncherPanel(title: "JAVA · HORIZON") {
            if report.versions.isEmpty && report.download == 0 { LauncherNote("No game files downloaded.") }
            ForEach(report.versions) { folder in
                let version = folder.url.lastPathComponent
                StorageRow(title: "Minecraft " + version, detail: "Game files", bytes: folder.bytes, disabled: busy) {
                    model.deleteHorizon(version)
                }
            }
            if report.download > 0 {
                StorageRow(title: "Download store", detail: "Kept for quick repairs", bytes: report.download,
                           action: "Clear", disabled: busy) {
                    confirm("Clear the download store?",
                            "A repair will download those files again.",
                            button: "Clear") { HorizonPreparer.clearDownloads() }
                }
            }
        }
    }

    private func web(_ report: StorageReport) -> some View {
        LauncherPanel(title: "JAVA (WEB)") {
            if model.webBuilds.builds.isEmpty && report.webSaves.isEmpty { LauncherNote("No web clients or saves.") }
            ForEach(model.webBuilds.builds) { build in
                StorageRow(title: build.name, detail: "Imported client", bytes: report.webClients[build.id] ?? build.bytes, disabled: busy) {
                    model.confirmDeleteWebBuild(build)
                }
            }
            ForEach(report.webSaves.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                let profile = model.profiles.first { $0.id == id }
                let name = profile?.name ?? "Deleted installation"
                StorageRow(title: name, detail: "Worlds and game settings", bytes: report.webSaves[id] ?? 0, disabled: busy) {
                    model.alert = LauncherAlert(title: "Delete the saves of \(name)?",
                                                message: "Its web worlds and game settings are deleted. This cannot be undone.",
                                                symbol: "trash.fill", actions: [
                        .init(title: "Delete saves", destructive: true) {
                            Task {
                                do {
                                    try await WebSaves.delete(id)
                                } catch {
                                    model.fail("Couldn’t delete the saves", error.localizedDescription)
                                }
                                cleared += 1
                            }
                        },
                        .init(title: "Cancel")
                    ])
                }
            }
            webFiles("Backups", report.webBackups, WebSaves.backups,
                     "Every backup made on leaving the game is deleted.")
            webFiles("Exported saves", report.webExports, WebSaves.exports, "The .btsave files in Web Exports are deleted.")
            webFiles("Downloads from the game", report.webDownloads, WebSaves.downloads,
                     "Worlds and screenshots the game saved to Web Downloads are deleted.")
        }
    }

    @ViewBuilder private func webFiles(_ title: String, _ bytes: Int64, _ folder: URL, _ warning: String) -> some View {
        if bytes > 0 {
            StorageRow(title: title, detail: "In Files", bytes: bytes, disabled: busy) {
                confirm("Delete " + title.lowercased() + "?", warning, button: "Delete") {
                    try? FileManager.default.removeItem(at: folder)
                }
            }
        }
    }

    private func bedrock(_ report: StorageReport) -> some View {
        LauncherPanel(title: "BEDROCK BUILDS") {
            if model.bedrock.builds.isEmpty { LauncherNote("No builds imported.") }
            ForEach(model.bedrock.builds) { build in
                StorageRow(title: "Minecraft " + build.version, detail: "Build " + build.build,
                           bytes: report.builds[build.id] ?? build.bytes, disabled: busy) {
                    model.deleteBuild(build)
                }
            }
        }
    }

    private func instances(_ report: StorageReport) -> some View {
        LauncherPanel(title: "INSTALLATIONS & WORLDS") {
            if report.instances.isEmpty { LauncherNote("No game folders yet.") }
            ForEach(report.instances) { instance in
                let name = model.profiles.first { $0.id.uuidString == instance.url.lastPathComponent }?.name
                    ?? "Deleted installation"
                StorageRow(title: name, detail: "Whole game folder", bytes: instance.bytes, disabled: busy) {
                    let folder = instance.url
                    confirm("Delete the files of \(name)?",
                            "Its worlds, packs, mods and game settings are deleted. This cannot be undone.",
                            button: "Delete files") { try? FileManager.default.removeItem(at: folder) }
                }
                ForEach(instance.worlds) { world in
                    let title = world.url.lastPathComponent
                    StorageRow(title: title, detail: "World", bytes: world.bytes, disabled: busy) {
                        model.delete(ContentLibrary.Item(url: world.url, name: title, kind: .world,
                                                         bytes: world.bytes, modified: Files.modified(world.url)))
                    }
                    .padding(.leading, look.s(24))
                }
                LauncherDivider()
            }
        }
    }

    private func other(_ report: StorageReport) -> some View {
        LauncherPanel(title: "LOGS, CACHE & IMPORTS") {
            StorageRow(title: "Logs", bytes: report.logs, action: "Clear", disabled: busy || report.logs == 0) {
                confirm("Clear the logs?", "All log files are deleted.", button: "Clear") { Log.clear() }
            }
            StorageRow(title: "Caches and temporary files", bytes: report.temporary, action: "Clear",
                       disabled: busy || report.temporary == 0) {
                confirm("Clear caches and temporary files?", "Only scratch files. Your worlds and games are not touched.",
                        button: "Clear") {
                    for folder in StorageReport.temporaryFolders {
                        for file in StorageReport.contents(folder, hidden: true) { try? FileManager.default.removeItem(at: file) }
                    }
                }
            }
            StorageRow(title: "Import folder", bytes: report.imports, action: "Clear", disabled: busy || report.imports == 0) {
                confirm("Empty the Import folder?",
                        "Files you dropped there, and Bedrock worlds and packs waiting to be opened in Minecraft, are deleted.",
                        button: "Clear") {
                    for file in StorageReport.contents(AppPaths.inbox, hidden: true) { try? FileManager.default.removeItem(at: file) }
                }
            }
            if !report.unfinished.isEmpty {
                StorageRow(title: "Unfinished imports", bytes: report.unfinishedBytes, action: "Clear", disabled: busy) {
                    let files = report.unfinished
                    confirm("Delete unfinished imports?",
                            "Left over from an interrupted import or download. An interrupted IPA import may hold your only copy of that file.",
                            button: "Delete") {
                        for file in files { try? FileManager.default.removeItem(at: file) }
                    }
                }
            }
        }
    }

    /// Asks first, then deletes off the main thread and measures again.
    private func confirm(_ title: String, _ message: String, button: String, delete: @escaping @Sendable () -> Void) {
        model.alert = LauncherAlert(title: title, message: message, symbol: "trash.fill", actions: [
            .init(title: button, destructive: true) {
                Task {
                    await Task.detached(priority: .userInitiated, operation: delete).value
                    cleared += 1
                }
            },
            .init(title: "Cancel")
        ])
    }
}

private struct StorageRow: View {
    let title: String
    var detail: String? = nil
    let bytes: Int64
    var action = "Delete"
    var disabled = false
    let run: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: look.s(12)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(look.font(18, .bold)).lineLimit(2)
                Text((detail.map { $0 + " · " } ?? "") + LauncherFormat.bytes(bytes))
                    .font(look.font(15)).foregroundStyle(look.muted)
            }
            Spacer(minLength: 0)
            Button(action, action: run)
                .buttonStyle(.chunkyDestructive)
                .disabled(disabled)
                .accessibilityLabel(action + " " + title)
        }
    }
}
