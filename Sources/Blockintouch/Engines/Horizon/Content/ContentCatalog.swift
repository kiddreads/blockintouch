// Where mods and packs come from online: Modrinth (API v2) for resource and data packs, and Horizon's
// registry (horizon-rust/horizon-mods) for what is made for Horizon. Every download is checked against
// the size and checksum its source lists.

import CryptoKit
import Foundation

struct ContentHit: Identifiable, Hashable, Sendable {
    var id: String { source.rawValue + ":" + projectID }
    var source: ContentSource
    var projectID: String
    var title: String
    var author: String
    var summary: String
    var downloads: Int
    var iconURL: URL?
}

struct ContentRelease: Sendable {
    var versionID: String
    var version: String
    var fileName: String
    var url: URL
    var size: Int64
    var checksum: String
    var sha512: Bool
    /// Project ids this needs, from the same source.
    var needs: [String] = []
    /// Made for an earlier Minecraft than Horizon plays.
    var older = false
}

enum ContentWeb {
    /// The versions Horizon takes, best first.
    static let gameVersions = [HorizonResources.minecraftVersion, "26.4", "26.3"]

    static func get(_ url: URL, limit: Int = 32 << 20) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request(url))
        try check(response)
        guard data.count <= limit else { throw BlockintouchError.message("The server sent too much. Try again later.") }
        return data
    }

    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        // Modrinth asks clients to name themselves.
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        request.setValue("Blockintouch/" + version, forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func check(_ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw BlockintouchError.message(code == 429 ? "Too many requests. Wait a minute and try again."
                                                        : "The server answered \(code). Try again later.")
        }
    }

    /// The file, in the temporary folder, only when its size and checksum are the listed ones.
    static func download(_ release: ContentRelease) async throws -> URL {
        let host = release.url.host ?? ""
        let allowed = release.url.scheme == "https"
            && (host == "cdn.modrinth.com" || host == "dl.playhorizon.dev"
                || host == "github.com" && release.url.path.contains("/releases/download/"))
        guard allowed else { throw BlockintouchError.message("This download points somewhere unexpected, so it was skipped.") }
        try Files.requireSpace(release.size)
        let (downloaded, response) = try await URLSession.shared.download(for: request(release.url))
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("content-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: downloaded, to: target)
        do {
            try check(response)
            guard Files.size(target) == release.size, try checksum(target, sha512: release.sha512) == release.checksum.lowercased() else {
                throw BlockintouchError.message("The download didn’t match its checksum. Try again.")
            }
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        return target
    }

    private static func checksum(_ file: URL, sha512: Bool) throws -> String {
        func hash<H: HashFunction>(_ hasher: H) throws -> String {
            var hasher = hasher
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        return sha512 ? try hash(SHA512()) : try hash(SHA256())
    }
}

// MARK: - Modrinth

enum Modrinth {
    static let pageSize = 20
    private static let base = "https://api.modrinth.com/v2"

    private static func url(_ path: String, _ query: [String: String]) throws -> URL {
        var components = URLComponents(string: base + path)
        components?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components?.url else { throw BlockintouchError.message("That search couldn't be made.") }
        return url
    }

    private static func json(_ value: [Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: value)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    private struct Search: Decodable {
        struct Hit: Decodable {
            var project_id: String
            var title: String
            var description: String
            var author: String
            var downloads: Int
            var icon_url: String?
        }
        var hits: [Hit]
        var total_hits: Int
    }

    static func search(_ kind: ContentKind, query: String, offset: Int) async throws -> (hits: [ContentHit], total: Int) {
        let type = kind == .dataPack ? "datapack" : "resourcepack"
        let facets: [Any] = [["project_type:" + type], ContentWeb.gameVersions.map { "versions:" + $0 }]
        let data = try await ContentWeb.get(url("/search", [
            "query": query, "facets": json(facets), "offset": String(offset), "limit": String(pageSize),
            "index": query.isEmpty ? "downloads" : "relevance",
        ]))
        let found = try JSONDecoder().decode(Search.self, from: data)
        let hits = found.hits.map {
            ContentHit(source: .modrinth, projectID: $0.project_id, title: $0.title, author: $0.author,
                       summary: $0.description, downloads: $0.downloads,
                       iconURL: $0.icon_url.flatMap { URL(string: $0) })
        }
        return (hits, found.total_hits)
    }

    private struct Version: Decodable {
        struct File: Decodable {
            struct Hashes: Decodable { var sha512: String }
            var url: String
            var filename: String
            var primary: Bool
            var size: Int64
            var hashes: Hashes
        }
        struct Dependency: Decodable {
            var project_id: String?
            var dependency_type: String
        }
        var id: String
        var version_number: String
        var game_versions: [String]
        var files: [File]
        var dependencies: [Dependency]
    }

    /// The newest version made for the best Minecraft Horizon takes; nil when there is none.
    static func latest(_ projectID: String, kind: ContentKind) async throws -> ContentRelease? {
        guard projectID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }) else { return nil }
        let loader = kind == .dataPack ? "datapack" : "minecraft"
        let data = try await ContentWeb.get(url("/project/\(projectID)/version", [
            "loaders": json([loader]), "game_versions": json(ContentWeb.gameVersions),
        ]))
        let versions = try JSONDecoder().decode([Version].self, from: data) // newest first
        for game in ContentWeb.gameVersions {
            guard let version = versions.first(where: { $0.game_versions.contains(game) }),
                  let file = version.files.first(where: \.primary) ?? version.files.first,
                  let address = URL(string: file.url) else { continue }
            return ContentRelease(versionID: version.id, version: version.version_number,
                                  fileName: Files.safeName(file.filename, fallback: projectID + ".zip"),
                                  url: address, size: file.size, checksum: file.hashes.sha512, sha512: true,
                                  needs: version.dependencies.filter { $0.dependency_type == "required" }.compactMap(\.project_id),
                                  older: game != HorizonResources.minecraftVersion)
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
        }
    }

    /// The newest version this iPad can load: for mods, content only (no native or WebAssembly code),
    /// and only when what it needs can be installed too.
    func release(of project: Project) -> ContentRelease? { release(of: project, asking: []) }

    private func release(of project: Project, asking: Set<String>) -> ContentRelease? {
        for version in project.versions {
            guard let game = version.game, ContentWeb.gameVersions.contains(game),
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
                                  url: url, size: version.file.size, checksum: version.file.sha256, sha512: false,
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

    /// Everything of a kind that runs here and matches the words, most downloaded first.
    func search(_ kind: ContentKind, query: String) -> [ContentHit] {
        let words = query.lowercased().split(separator: " ")
        return projects.filter { project in
            guard Self.kinds(kind).contains(project.kind), release(of: project) != nil else { return false }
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
