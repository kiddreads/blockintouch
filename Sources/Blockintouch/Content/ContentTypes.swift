// What the content pages work with, whatever the engine: kinds, sources, search hits, downloads,
// installed things. Foundation only, so it can be checked outside the app.

import Foundation

enum ContentKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case mod, modpack, resourcePack, shaderPack, dataPack, world
    var id: String { rawValue }

    var title: String {
        switch self {
        case .mod: "Mods"
        case .modpack: "Modpacks"
        case .resourcePack: "Resource Packs"
        case .shaderPack: "Shaders"
        case .dataPack: "Data Packs"
        case .world: "Worlds"
        }
    }

    var singular: String {
        switch self {
        case .mod: "Mod"
        case .modpack: "Modpack"
        case .resourcePack: "Resource pack"
        case .shaderPack: "Shader pack"
        case .dataPack: "Data pack"
        case .world: "World"
        }
    }

    var symbol: String {
        switch self {
        case .mod: "hammer.fill"
        case .modpack: "square.stack.3d.up.fill"
        case .resourcePack: "paintpalette.fill"
        case .shaderPack: "sparkles"
        case .dataPack: "shippingbox.fill"
        case .world: "globe.americas.fill"
        }
    }
}

enum ContentSource: String, Codable, Sendable {
    case modrinth, curseforge, horizon

    var title: String {
        switch self {
        case .modrinth: "Modrinth"
        case .curseforge: "CurseForge"
        case .horizon: "Horizon"
        }
    }
}

enum ContentSort: String, CaseIterable, Identifiable, Sendable {
    case relevance, downloads, newest
    var id: String { rawValue }
    var title: String {
        switch self {
        case .relevance: "Relevance"
        case .downloads: "Downloads"
        case .newest: "Newest"
        }
    }
}

struct ContentCategory: Identifiable, Hashable, Sendable {
    /// The source's own id for it.
    var id: String
    var name: String
}

/// What a search is narrowed to.
struct ContentFilter: Sendable, Equatable {
    var gameVersions: [String] = []
    /// Mod loaders, by Modrinth's names. Empty for anything that isn't a mod or modpack.
    var loaders: [String] = []
    var category: String? = nil
    var sort: ContentSort = .relevance
}

struct ContentHit: Identifiable, Hashable, Sendable {
    var id: String { source.rawValue + ":" + projectID }
    var source: ContentSource
    var projectID: String
    var title: String
    var author: String
    var summary: String
    var downloads: Int
    var iconURL: URL?
    var slug = ""
    var pageURL: URL? = nil
}

enum ContentHash: String, Sendable {
    case sha1, sha256, sha512
}

/// One downloadable version of a project.
struct ContentRelease: Sendable {
    var versionID: String
    var version: String
    var fileName: String
    /// Nil when the author lets only the source's own site and app download it.
    var url: URL?
    var size: Int64
    var checksum: String
    var hash: ContentHash = .sha512
    /// Project ids this needs, from the same source.
    var needs: [String] = []
    /// Needed versions that don't name their project.
    var needVersions: [String] = []
    /// Made for an earlier Minecraft than Horizon plays.
    var older = false
    var projectID = ""
    var gameVersions: [String] = []
    var loaders: [String] = []
    /// "release", "beta" or "alpha".
    var releaseType = "release"
    var published: Date? = nil
}

/// Something installed from online.
struct ContentRecord: Codable, Sendable {
    var kind: ContentKind
    /// The data pack's world.
    var world: String?
    var fileName: String
    var source: ContentSource
    var projectID: String
    var title: String
    var versionID: String
    var version: String
    var published: Date? = nil
}

struct ContentItem: Identifiable, Sendable {
    var id: String { url.path }
    var url: URL
    var kind: ContentKind
    var world: String?
    var name: String
    var version = ""
    var bytes: Int64 = 0
    var enabled = false
    /// Why the engine can't load it; it can't be turned on.
    var blocked: String?
    /// Worth knowing, but it can be turned on.
    var warning: String?
    var record: ContentRecord?
    /// Horizon's own mods only.
    var manifest: HorizonFormats.ModManifest?
    /// A Java mod's ids, from its jar.
    var modIDs: [String] = []
    /// Moved aside by Geode while Crystall Metal draws.
    var waiting = false
}

/// A file only the source's own site may hand out.
struct ContentBlocked: LocalizedError, Sendable {
    struct File: Sendable {
        var name: String
        var page: URL?
    }
    var files: [File]
    var errorDescription: String? {
        let names = files.map(\.name).joined(separator: "\n")
        return (files.count == 1 ? "Its author doesn’t let other apps download this file:\n\n"
                                 : "Their authors don’t let other apps download these files:\n\n") + names
    }
}
