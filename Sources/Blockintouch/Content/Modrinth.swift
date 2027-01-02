// Modrinth, API v2.

import Foundation

enum Modrinth {
    static let pageSize = 20
    private static let base = "https://api.modrinth.com/v2"

    static func url(_ path: String, _ query: [String: String] = [:]) throws -> URL {
        var components = URLComponents(string: base + path)
        if !query.isEmpty {
            components?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else { throw BlockintouchError.message("That search couldn't be made.") }
        return url
    }

    private static func json(_ value: [Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: value)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    /// Ids and slugs go into paths: nothing else does.
    private static func safe(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_!@$()`.+,\"".contains($0)) } && !id.contains("..")
    }

    static func projectType(_ kind: ContentKind) -> String {
        switch kind {
        case .mod: "mod"
        case .modpack: "modpack"
        case .resourcePack: "resourcepack"
        case .shaderPack: "shader"
        case .dataPack: "datapack"
        case .world: "world" // Modrinth has none
        }
    }

    /// The loaders a version of this kind is listed under: a Java installation's own for mods and
    /// modpacks, Modrinth's fixed names for the rest.
    static func versionLoaders(_ kind: ContentKind, mods: [String]) -> [String] {
        switch kind {
        case .mod, .modpack: mods
        case .resourcePack: ["minecraft"]
        case .shaderPack: ["iris", "optifine", "canvas", "vanilla"]
        case .dataPack: ["datapack"]
        case .world: []
        }
    }

    // MARK: Search

    private struct Search: Decodable {
        struct Hit: Decodable {
            var project_id: String
            var slug: String?
            var title: String
            var description: String
            var author: String
            var downloads: Int
            var icon_url: String?
        }
        var hits: [Hit]
        var total_hits: Int
    }

    static func facets(_ kind: ContentKind, _ filter: ContentFilter) -> [[String]] {
        var facets = [["project_type:" + projectType(kind)]]
        if (kind == .mod || kind == .modpack) && !filter.loaders.isEmpty {
            facets.append(filter.loaders.map { "categories:" + $0 })
        }
        if !filter.gameVersions.isEmpty { facets.append(filter.gameVersions.map { "versions:" + $0 }) }
        if let category = filter.category { facets.append(["categories:" + category]) }
        return facets
    }

    static func search(_ kind: ContentKind, query: String, filter: ContentFilter,
                       offset: Int) async throws -> (hits: [ContentHit], total: Int) {
        let index = switch filter.sort {
        case .relevance: query.isEmpty ? "downloads" : "relevance"
        case .downloads: "downloads"
        case .newest: "newest"
        }
        let data = try await ContentWeb.get(url("/search", [
            "query": query, "facets": json(facets(kind, filter)), "offset": String(offset), "limit": String(pageSize),
            "index": index,
        ]))
        let found = try JSONDecoder().decode(Search.self, from: data)
        let hits = found.hits.map {
            ContentHit(source: .modrinth, projectID: $0.project_id, title: $0.title, author: $0.author,
                       summary: $0.description, downloads: $0.downloads,
                       iconURL: $0.icon_url.flatMap { URL(string: $0) }, slug: $0.slug ?? "",
                       pageURL: URL(string: "https://modrinth.com/\(projectType(kind))/\($0.slug ?? $0.project_id)"))
        }
        return (hits, found.total_hits)
    }

    // MARK: Versions

    private struct Version: Decodable {
        struct File: Decodable {
            struct Hashes: Decodable {
                var sha1: String?
                var sha512: String?
            }
            var url: String
            var filename: String
            var primary: Bool
            var size: Int64
            var hashes: Hashes
        }
        struct Dependency: Decodable {
            var project_id: String?
            var version_id: String?
            var dependency_type: String
        }
        var id: String
        var project_id: String
        var version_number: String
        var version_type: String?
        var date_published: String?
        var game_versions: [String]
        var loaders: [String]
        var files: [File]
        var dependencies: [Dependency]?
    }

    /// `hash` picks the file a lookup by checksum asked about; else the primary one.
    private static func release(_ version: Version, sha1: String? = nil) -> ContentRelease? {
        guard let file = version.files.first(where: { sha1 != nil && $0.hashes.sha1 == sha1 })
                ?? version.files.first(where: \.primary) ?? version.files.first,
              let address = URL(string: file.url) else { return nil }
        let required = (version.dependencies ?? []).filter { $0.dependency_type == "required" }
        return ContentRelease(versionID: version.id, version: version.version_number,
                              fileName: Files.safeName(file.filename, fallback: version.project_id + ".zip"),
                              url: address, size: file.size,
                              checksum: file.hashes.sha512 ?? file.hashes.sha1 ?? "",
                              hash: file.hashes.sha512 != nil ? .sha512 : .sha1,
                              needs: required.compactMap(\.project_id),
                              needVersions: required.filter { $0.project_id == nil }.compactMap(\.version_id),
                              projectID: version.project_id, gameVersions: version.game_versions, loaders: version.loaders,
                              releaseType: version.version_type ?? "release",
                              published: ContentWeb.date(version.date_published))
    }

    /// A project's versions for these loaders and Minecraft versions (any when empty), newest first.
    static func versions(_ projectID: String, loaders: [String], gameVersions: [String]) async throws -> [ContentRelease] {
        guard safe(projectID) else { return [] }
        var query: [String: String] = [:]
        if !loaders.isEmpty { query["loaders"] = json(loaders) }
        if !gameVersions.isEmpty { query["game_versions"] = json(gameVersions) }
        let data = try await ContentWeb.get(url("/project/\(projectID)/version", query))
        return try JSONDecoder().decode([Version].self, from: data)
            .compactMap { release($0) }
            .sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
    }

    static func version(_ id: String) async throws -> ContentRelease? {
        guard safe(id) else { return nil }
        let data = try await ContentWeb.get(url("/version/\(id)"))
        return release(try JSONDecoder().decode(Version.self, from: data))
    }

    /// Which versions files with these SHA-1s are.
    static func files(sha1: [String]) async throws -> [String: ContentRelease] {
        guard !sha1.isEmpty else { return [:] }
        let data = try await ContentWeb.post(url("/version_files"), json: ["hashes": sha1, "algorithm": "sha1"])
        return try byHash(data)
    }

    /// The newest version, for these loaders and Minecraft versions, of each file's project.
    static func updates(sha1: [String], loaders: [String], gameVersions: [String]) async throws -> [String: ContentRelease] {
        guard !sha1.isEmpty, !loaders.isEmpty else { return [:] }
        let data = try await ContentWeb.post(url("/version_files/update"), json: [
            "hashes": sha1, "algorithm": "sha1", "loaders": loaders, "game_versions": gameVersions,
        ])
        let found = try JSONDecoder().decode([String: Version].self, from: data)
        return found.compactMapValues { release($0) }
    }

    private static func byHash(_ data: Data) throws -> [String: ContentRelease] {
        let found = try JSONDecoder().decode([String: Version].self, from: data)
        var releases: [String: ContentRelease] = [:]
        for (hash, version) in found { releases[hash] = release(version, sha1: hash) }
        return releases
    }

    // MARK: Projects and categories

    private struct Project: Decodable {
        var id: String
        var slug: String?
        var title: String
        var description: String
        var downloads: Int
        var icon_url: String?
    }

    static func projects(_ ids: [String]) async throws -> [ContentHit] {
        let ids = ids.filter(safe)
        guard !ids.isEmpty else { return [] }
        let data = try await ContentWeb.get(url("/projects", ["ids": json(ids)]))
        return try JSONDecoder().decode([Project].self, from: data).map {
            ContentHit(source: .modrinth, projectID: $0.id, title: $0.title, author: "", summary: $0.description,
                       downloads: $0.downloads, iconURL: $0.icon_url.flatMap { URL(string: $0) }, slug: $0.slug ?? "")
        }
    }

    private struct Tag: Decodable {
        var name: String
        var project_type: String
        var header: String
    }

    static func categories(_ kind: ContentKind) async throws -> [ContentCategory] {
        let data = try await ContentWeb.get(url("/tag/category"))
        // data packs are tagged with the mod categories
        let type = kind == .dataPack ? "mod" : projectType(kind)
        return try JSONDecoder().decode([Tag].self, from: data)
            .filter { $0.project_type == type && $0.header == "categories" }
            .map { ContentCategory(id: $0.name, name: $0.name.split(separator: "-").map(\.capitalized).joined(separator: " ")) }
            .sorted { $0.name < $1.name }
    }
}
