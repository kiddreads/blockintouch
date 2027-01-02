// CurseForge, API v1, with the player's own key (CurseForgeKey). The key goes only to
// api.curseforge.com, in a header, and is never logged.

import Foundation

struct CurseForge: Sendable {
    let key: String

    static let gameID = 432
    static let pageSize = 20
    private static let base = "https://api.curseforge.com/v1"

    static func classID(_ kind: ContentKind) -> Int {
        switch kind {
        case .mod: 6
        case .resourcePack: 12
        case .modpack: 4471
        case .world: 17
        case .shaderPack: 6552
        case .dataPack: 6945
        }
    }

    static func loaderType(_ loader: String) -> Int? {
        switch loader {
        case "forge": 1
        case "fabric": 4
        case "quilt": 5
        case "neoforge": 6
        default: nil
        }
    }

    private var headers: [String: String] { ["x-api-key": key, "Accept": "application/json"] }

    private func url(_ path: String, _ query: [String: String] = [:]) throws -> URL {
        var components = URLComponents(string: Self.base + path)
        if !query.isEmpty {
            components?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else { throw BlockintouchError.message("That search couldn't be made.") }
        return url
    }

    private struct Answer<Value: Decodable>: Decodable {
        var data: Value
        var pagination: Pagination?
    }
    private struct Pagination: Decodable { var totalCount: Int }

    private func get<Value: Decodable>(_ type: Value.Type, _ url: URL) async throws -> Answer<Value> {
        try JSONDecoder().decode(Answer<Value>.self, from: await ContentWeb.get(url, headers: headers))
    }

    private func post<Value: Decodable>(_ type: Value.Type, _ path: String, _ body: [String: Any]) async throws -> Value {
        try JSONDecoder().decode(Answer<Value>.self, from: await ContentWeb.post(url(path), json: body, headers: headers)).data
    }

    // MARK: Projects

    struct Mod: Decodable, Sendable {
        struct Links: Decodable, Sendable { var websiteUrl: String? }
        struct Author: Decodable, Sendable { var name: String }
        struct Logo: Decodable, Sendable { var thumbnailUrl: String? }
        var id: Int
        var name: String
        var slug: String?
        var summary: String?
        var classId: Int?
        var downloadCount: Double?
        var links: Links?
        var authors: [Author]?
        var logo: Logo?

        /// Its page on curseforge.com, and nowhere else.
        var page: URL? {
            guard let url = links?.websiteUrl.flatMap(URL.init(string:)), url.scheme == "https",
                  ContentWeb.isHost(url.host?.lowercased() ?? "", under: "curseforge.com") else { return nil }
            return url
        }

        var hit: ContentHit {
            ContentHit(source: .curseforge, projectID: String(id), title: name,
                       author: (authors ?? []).map(\.name).joined(separator: ", "), summary: summary ?? "",
                       downloads: Int(downloadCount ?? 0), iconURL: logo?.thumbnailUrl.flatMap(URL.init(string:)),
                       slug: slug ?? "", pageURL: page)
        }
    }

    /// `loader` only for mods and modpacks. Quilt loads Fabric mods, which is what is searched.
    func search(_ kind: ContentKind, query: String, gameVersion: String?, loader: String?, category: String?,
                sort: ContentSort, offset: Int) async throws -> (hits: [ContentHit], total: Int) {
        var items = [
            "gameId": String(Self.gameID), "classId": String(Self.classID(kind)),
            "index": String(offset), "pageSize": String(Self.pageSize), "sortOrder": "desc",
            // 2 popularity, 6 total downloads, 11 release date
            "sortField": sort == .downloads ? "6" : sort == .newest ? "11" : "2",
        ]
        if !query.isEmpty { items["searchFilter"] = query }
        if let gameVersion { items["gameVersion"] = gameVersion }
        if let category { items["categoryId"] = category }
        if let loader, gameVersion != nil, kind == .mod || kind == .modpack,
           let type = Self.loaderType(loader == "quilt" ? "fabric" : loader) {
            items["modLoaderType"] = String(type)
        }
        let answer = try await get([Mod].self, url("/mods/search", items))
        // index + pageSize can't go past 10,000
        return (answer.data.map(\.hit), min(answer.pagination?.totalCount ?? answer.data.count, 10_000 - Self.pageSize))
    }

    func mods(_ ids: [Int]) async throws -> [Int: Mod] {
        guard !ids.isEmpty else { return [:] }
        let found = try await post([Mod].self, "/mods", ["modIds": ids])
        return Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Files

    struct File: Decodable, Sendable {
        struct Hash: Decodable, Sendable {
            var value: String
            var algo: Int
        }
        struct Dependency: Decodable, Sendable {
            var modId: Int
            var relationType: Int
        }
        var id: Int
        var modId: Int
        var displayName: String?
        var fileName: String
        var releaseType: Int?
        var fileDate: String?
        var fileLength: Int64?
        var downloadUrl: String?
        var hashes: [Hash]?
        var gameVersions: [String]?
        var dependencies: [Dependency]?
        var isServerPack: Bool?

        var release: ContentRelease {
            // gameVersions mixes Minecraft versions with "Fabric", "Client" and the like
            let tags = gameVersions ?? []
            return ContentRelease(
                versionID: String(id), version: displayName ?? fileName,
                fileName: Files.safeName(fileName, fallback: "\(modId)-\(id).jar"),
                url: downloadUrl.flatMap(URL.init(string:)), size: fileLength ?? 0,
                checksum: hashes?.first { $0.algo == 1 }?.value.lowercased() ?? "", hash: .sha1,
                needs: (dependencies ?? []).filter { $0.relationType == 3 }.map { String($0.modId) },
                projectID: String(modId),
                gameVersions: tags.filter { $0.first?.isNumber == true },
                loaders: tags.map { $0.lowercased() }.filter { ["fabric", "quilt", "forge", "neoforge"].contains($0) },
                releaseType: releaseType == 2 ? "beta" : releaseType == 3 ? "alpha" : "release",
                published: ContentWeb.date(fileDate))
        }
    }

    /// A project's files for this Minecraft and loader (any when nil), newest first.
    func files(_ modID: String, gameVersion: String?, loader: String?) async throws -> [ContentRelease] {
        guard let modID = Int(modID) else { return [] }
        var items = ["pageSize": "50"]
        if let gameVersion { items["gameVersion"] = gameVersion }
        // Quilt takes Fabric's files too: filtered here, as the server takes one loader
        if let loader, loader != "quilt", let type = Self.loaderType(loader) { items["modLoaderType"] = String(type) }
        var found = try await get([File].self, url("/mods/\(modID)/files", items)).data
            .filter { $0.isServerPack != true }.map(\.release)
        if loader == "quilt" { found = found.filter { $0.loaders.contains("quilt") || $0.loaders.contains("fabric") } }
        return found.sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
    }

    func files(ids: [Int]) async throws -> [Int: File] {
        guard !ids.isEmpty else { return [:] }
        let found = try await post([File].self, "/mods/files", ["fileIds": ids])
        return Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The page a blocked file can be downloaded from by hand.
    static func page(of mod: Mod?, fileID: String) -> URL? {
        mod?.page?.appendingPathComponent("files").appendingPathComponent(fileID)
    }

    // MARK: Categories

    private struct Category: Decodable {
        var id: Int
        var name: String
        var isClass: Bool?
    }

    func categories(_ kind: ContentKind) async throws -> [ContentCategory] {
        let found = try await get([Category].self, url("/categories", [
            "gameId": String(Self.gameID), "classId": String(Self.classID(kind)),
        ])).data
        return found.filter { $0.isClass != true }.map { ContentCategory(id: String($0.id), name: $0.name) }
            .sorted { $0.name < $1.name }
    }
}
