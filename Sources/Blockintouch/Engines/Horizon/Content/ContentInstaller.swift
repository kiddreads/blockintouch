// Installs and updates from online. One shared object, so a download goes on when the player leaves
// the Mods page; files arrive in the profile folder only complete and checked.

import Combine
import Foundation

@MainActor
final class ContentInstaller: ObservableObject {
    static let shared = ContentInstaller()

    /// Keys (hit id, or item path) being downloaded.
    @Published private(set) var busy: Set<String> = []
    /// Newer versions found, by item path.
    @Published private(set) var updates: [String: ContentRelease] = [:]
    /// Why an installed item was taken down from Horizon's registry, by item path.
    @Published private(set) var takenDown: [String: String] = [:]
    /// Bumped when files change, so the page looks again.
    @Published private(set) var revision = 0

    func changed() { revision += 1 }

    static func key(_ hit: ContentHit, _ content: HorizonContent, _ world: String?) -> String {
        content.instance.path + "|" + (world ?? "") + "|" + hit.id
    }

    /// Downloads a search result and what it needs, and turns it on. Returns what to tell the player.
    func install(_ hit: ContentHit, kind: ContentKind, world: String?, into content: HorizonContent) async throws -> String? {
        let key = Self.key(hit, content, world)
        guard !busy.contains(key) else { return nil }
        busy.insert(key)
        defer {
            busy.remove(key)
            revision += 1
        }
        var notes: [String] = []
        var visited: Set<String> = []
        try await add(hit.source, hit.projectID, title: hit.title, kind: kind, world: world, content: content,
                      visited: &visited, notes: &notes)
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    private func release(_ source: ContentSource, _ projectID: String, kind: ContentKind) async throws -> (ContentRelease, String)? {
        switch source {
        case .modrinth:
            return try await Modrinth.horizonLatest(projectID, kind: kind).map { ($0, projectID) }
        case .horizon:
            let index = try await HorizonRegistry.shared.load()
            guard let project = index.project(projectID, kind: kind), let release = index.release(of: project) else { return nil }
            return (release, project.name)
        case .curseforge:
            return nil
        }
    }

    private func add(_ source: ContentSource, _ projectID: String, title: String?, kind: ContentKind, world: String?,
                     content: HorizonContent, visited: inout Set<String>, notes: inout [String]) async throws {
        guard visited.insert(projectID).inserted, visited.count <= 16 else { return }
        guard let found = try await self.release(source, projectID, kind: kind) else {
            throw BlockintouchError.message("\(title ?? projectID) has no version that runs on Horizon here.")
        }
        let (release, name) = found
        // Needed things first: Horizon refuses to start on a mod whose needs are missing.
        for need in release.needs {
            let have = content.records().contains { $0.kind == kind && $0.world == world && $0.source == source && $0.projectID == need }
                || kind == .mod && content.items(.mod).contains { $0.manifest?.id == need }
            if have { continue }
            do {
                try await add(source, need, title: nil, kind: kind, world: world, content: content, visited: &visited, notes: &notes)
            } catch where kind != .mod {
                notes.append("It also asks for something that couldn't be added.")
            }
        }
        let file = try await ContentWeb.download(release)
        defer { try? FileManager.default.removeItem(at: file) }
        let replacing = content.items(kind, world: world).first {
            $0.record?.source == source && $0.record?.projectID == projectID
        }
        let record = ContentRecord(kind: kind, world: world, fileName: release.fileName, source: source,
                                   projectID: projectID, title: title ?? name, versionID: release.versionID, version: release.version)
        let note = try await Task.detached(priority: .userInitiated) { () -> String? in
            try Self.check(file, release: release, record: record)
            // Never over a file the player put there themselves.
            var record = record
            let existing = content.folder(kind, world: world).appendingPathComponent(record.fileName)
            if Files.exists(existing) && replacing?.url.lastPathComponent != record.fileName && kind != .mod {
                record.fileName = Files.unused(record.fileName, in: content.folder(kind, world: world)).lastPathComponent
            }
            let anyShader = content.items(.shaderPack).contains { $0.enabled }
            var placed = try content.place(file, as: record.fileName, kind: kind, world: world, move: true, replacing: replacing)
            content.remember(record)
            if replacing != nil { return nil }
            switch kind {
            case .mod, .resourcePack: return content.turnOn(placed)
            case .shaderPack:
                placed.enabled = false
                return anyShader ? nil : content.turnOn(placed)
            case .dataPack: return HorizonContent.dataPackWarning(placed.url)
            case .modpack, .world: return nil
            }
        }.value
        if let note { notes.append(note) }
    }

    /// The content of a download, before it goes into the game folder.
    private nonisolated static func check(_ file: URL, release: ContentRelease, record: ContentRecord) throws {
        // The temporary file has no extension: the listed name says what it is.
        let named = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + "-" + release.fileName)
        try FileManager.default.copyItem(at: file, to: named)
        defer { try? FileManager.default.removeItem(at: named) }
        switch record.kind {
        case .mod:
            guard let manifest = HorizonFormats.manifest(of: named), manifest.id == record.projectID else {
                throw BlockintouchError.message("\(record.title) isn't the mod the registry lists.")
            }
            if let blocked = manifest.blocked { throw BlockintouchError.message(blocked) }
        case .dataPack:
            guard HorizonFormats.paths(in: named).contains(where: { $0.hasPrefix("data/") }) else {
                throw BlockintouchError.message("\(record.title) has no data folder.")
            }
        case .resourcePack, .shaderPack:
            guard !HorizonFormats.paths(in: named).isEmpty else {
                throw BlockintouchError.message("\(record.title) isn't a readable zip.")
            }
        case .modpack, .world:
            break
        }
    }

    /// Looks for newer versions of what came from online, and switches off what the registry took down.
    func checkUpdates(_ items: [ContentItem], in content: HorizonContent) async {
        var index: RegistryIndex?
        if items.contains(where: { $0.record?.source == .horizon }) { index = try? await HorizonRegistry.shared.load() }
        for item in items {
            guard let record = item.record else { continue }
            var latest: ContentRelease?
            switch record.source {
            case .curseforge:
                break
            case .modrinth:
                latest = try? await Modrinth.horizonLatest(record.projectID, kind: item.kind)
            case .horizon:
                if let index, let reason = index.reason(record.projectID, sha256: record.versionID) {
                    takenDown[item.id] = reason
                    if item.enabled && item.kind != .dataPack { _ = try? content.setEnabled(item, false); revision += 1 }
                }
                if let index, let project = index.project(record.projectID, kind: item.kind) { latest = index.release(of: project) }
            }
            if let latest, latest.versionID != record.versionID {
                updates[item.id] = latest
            } else {
                updates[item.id] = nil
            }
        }
    }

    func update(_ item: ContentItem, in content: HorizonContent) async throws -> String? {
        guard let record = item.record, !busy.contains(item.id) else { return nil }
        busy.insert(item.id)
        defer {
            busy.remove(item.id)
            revision += 1
        }
        var notes: [String] = []
        var visited: Set<String> = []
        try await add(record.source, record.projectID, title: record.title, kind: record.kind, world: record.world,
                      content: content, visited: &visited, notes: &notes)
        updates[item.id] = nil
        takenDown[item.id] = nil
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}
