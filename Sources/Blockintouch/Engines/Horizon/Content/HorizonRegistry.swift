// What is made for Horizon online: its registry (horizon-rust/horizon-mods), and which of
// Modrinth's versions it takes.

import CryptoKit
import Foundation

/// The versions Horizon takes, best first.
enum HorizonVersions {
    static let accepted = [HorizonResources.minecraftVersion, "26.4", "26.3"]
}

extension Modrinth {
    /// The newest version made for the best Minecraft Horizon takes; nil when there is none.
    static func horizonLatest(_ projectID: String, kind: ContentKind) async throws -> ContentRelease? {
        let loader = kind == .dataPack ? "datapack" : "minecraft"
        let versions = try await versions(projectID, loaders: [loader], gameVersions: HorizonVersions.accepted) // newest first
        for game in HorizonVersions.accepted {
            guard var release = versions.first(where: { $0.gameVersions.contains(game) }) else { continue }
            release.older = game != HorizonResources.minecraftVersion
            return release
        }
        return nil
    }
}

// MARK: - Horizon's registry

struct RegistryIndex: Sendable {
    struct Project: Decodable, Sendable {
        var id: String
        var kind: String
        var name: String
        var summary: String
        var authors: [String]
        var tags: [String]?
        var icon: String?
        var downloads: Int?
        var versions: [Version]
    }
    struct Version: Decodable, Sendable {
        struct File: Decodable, Sendable {
            var name: String
            var url: String
            var size: Int64
            var sha256: String
        }
        struct Need: Decodable, Sendable { var id: String }
        struct Present: Decodable, Sendable { init(from decoder: Decoder) throws {} }
        var version: String
        var api: String?
        var game: String?
        var capabilities: [String]?
        var wasm: Present?
        var dependencies: [Need]?
        var file: File
    }
    struct Revoked: Decodable, Sendable {
        var id: String
        var sha256: String?
        var reason: String
    }

    var projects: [Project]
    var revoked: [Revoked]

    private struct Stored: Decodable {
        var schema: Int
        var projects: LossyArray<Project>
        var revoked: [Revoked]?
    }

    static func decode(_ data: Data) throws -> RegistryIndex {
        let stored = try JSONDecoder().decode(Stored.self, from: data)
        guard stored.schema == 1 else { throw BlockintouchError.message("Horizon’s registry changed. Update Blockintouch.") }
        return RegistryIndex(projects: stored.projects.elements, revoked: stored.revoked ?? [])
    }

    private static func kinds(_ kind: ContentKind) -> [String] {
        switch kind {
        case .mod: ["mod"]
        case .resourcePack: ["resourcepack"]
        case .shaderPack: ["shader", "shaderpack"]
        case .dataPack: ["datapack"]
        case .modpack, .world: []
        }
    }

    /// The newest version this iPad can load: for mods, content only (no native or WebAssembly code),
    /// and only when what it needs can be installed too.
    func release(of project: Project) -> ContentRelease? { release(of: project, asking: []) }

    private func release(of project: Project, asking: Set<String>) -> ContentRelease? {
        for version in project.versions {
            guard let game = version.game, HorizonVersions.accepted.contains(game),
                  let url = URL(string: version.file.url),
                  reason(project.id, sha256: version.file.sha256) == nil else { continue }
            if project.kind == "mod" {
                guard version.wasm == nil, version.api == HorizonFormats.modAPI,
                      (version.capabilities ?? []).allSatisfy({ $0 == "registries" }),
                      HorizonFormats.isModID(project.id) else { continue }
            }
            let needs = (version.dependencies ?? []).map(\.id)
            if project.kind == "mod" {
                let asking = asking.union([project.id])
                let met = needs.allSatisfy { need in
                    asking.contains(need) || self.project(need, kind: .mod).flatMap { release(of: $0, asking: asking) } != nil
                }
                if !met { continue }
            }
            // A mod is kept as <id>.hmod; a shader pack of Horizon's is only read under .hshader.
            let fileName = project.kind == "mod" ? project.id + ".hmod"
                : Files.safeName(version.file.name, fallback: project.id + ".zip")
            return ContentRelease(versionID: version.file.sha256, version: version.version, fileName: fileName,
                                  url: url, size: version.file.size, checksum: version.file.sha256, hash: .sha256,
                                  needs: needs, older: game != HorizonResources.minecraftVersion)
        }
        return nil
    }

    /// Why this file (or everything under this id) was taken down.
    func reason(_ id: String, sha256: String) -> String? {
        revoked.first { $0.id == id && ($0.sha256 == nil || $0.sha256 == sha256) }?.reason
    }

    func project(_ id: String, kind: ContentKind) -> Project? {
        projects.first { $0.id == id && Self.kinds(kind).contains($0.kind) }
    }

    /// The tags of what runs here.
    func categories(_ kind: ContentKind) -> [ContentCategory] {
        let tags = projects.filter { Self.kinds(kind).contains($0.kind) && release(of: $0) != nil }.flatMap { $0.tags ?? [] }
        return Set(tags).sorted().map { ContentCategory(id: $0, name: $0.capitalized) }
    }

    /// Everything of a kind that runs here and matches the words, most downloaded first.
    func search(_ kind: ContentKind, query: String, category: String? = nil) -> [ContentHit] {
        let words = query.lowercased().split(separator: " ")
        return projects.filter { project in
            guard Self.kinds(kind).contains(project.kind), release(of: project) != nil,
                  category == nil || project.tags?.contains(category ?? "") == true else { return false }
            let text = ([project.id, project.name, project.summary] + (project.tags ?? [])).joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        .sorted { ($0.downloads ?? 0) > ($1.downloads ?? 0) }
        .map {
            ContentHit(source: .horizon, projectID: $0.id, title: $0.name, author: $0.authors.joined(separator: ", "),
                       summary: $0.summary, downloads: $0.downloads ?? 0, iconURL: $0.icon.flatMap { URL(string: $0) })
        }
    }
}

/// Fetches the index the way Horizon's launcher finds it: the registry list names its checksum.
actor HorizonRegistry {
    static let shared = HorizonRegistry()

    private static let list = URL(string: "https://dl.playhorizon.dev/dist/registry.json")!
    private var index: RegistryIndex?
    private var fetched = Date.distantPast

    /// Kept for when there is no internet.
    private static var saved: URL { AppPaths.ensure(AppPaths.support).appendingPathComponent("horizon-registry.json") }

    private struct Envelope: Decodable { var payload: String }
    private struct Payload: Decodable {
        struct Index: Decodable {
            var sha256: String
            var size: Int
        }
        var bases: [String]
        var index: Index
    }

    func load() async throws -> RegistryIndex {
        if let index, Date().timeIntervalSince(fetched) < 600 { return index }
        do {
            let data = try await fetch()
            let decoded = try RegistryIndex.decode(data)
            try? data.write(to: Self.saved, options: .atomic)
            index = decoded
            fetched = Date()
            return decoded
        } catch {
            if let index { return index }
            guard let data = try? Data(contentsOf: Self.saved), let decoded = try? RegistryIndex.decode(data) else { throw error }
            index = decoded
            return decoded
        }
    }

    private func fetch() async throws -> Data {
        let envelope = try JSONDecoder().decode(Envelope.self, from: await ContentWeb.get(Self.list, limit: 4 << 20))
        guard let bytes = Data(base64Encoded: envelope.payload) else {
            throw BlockintouchError.message("Horizon’s registry list can't be read.")
        }
        let payload = try JSONDecoder().decode(Payload.self, from: bytes)
        if let kept = try? Data(contentsOf: Self.saved), Self.sha256(kept) == payload.index.sha256 { return kept }
        for base in payload.bases {
            let address = base.replacingOccurrences(of: "{tag}", with: "objects")
                .replacingOccurrences(of: "{file}", with: payload.index.sha256)
            guard address.hasPrefix("https://"), let url = URL(string: address),
                  let data = try? await ContentWeb.get(url, limit: 64 << 20),
                  data.count == payload.index.size, Self.sha256(data) == payload.index.sha256 else { continue }
            return data
        }
        throw BlockintouchError.message("Horizon’s registry can't be reached. Try again later.")
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
