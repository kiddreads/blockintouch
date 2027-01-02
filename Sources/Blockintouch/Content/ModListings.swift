// What Modrinth says about mod files, found by their checksum: which project each is and which
// Minecraft and loaders it is listed for. Remembered, so it is asked once and still known offline.

import Foundation

struct ModListing: Codable, Sendable, Equatable {
    var projectID: String
    var versionID: String
    var version: String
    var gameVersions: [String]
    var loaders: [String]
    var asked = Date()

    init(projectID: String, versionID: String, version: String, gameVersions: [String], loaders: [String]) {
        (self.projectID, self.versionID, self.version) = (projectID, versionID, version)
        (self.gameVersions, self.loaders) = (gameVersions, loaders)
    }

    init(_ release: ContentRelease) {
        self.init(projectID: release.projectID, versionID: release.versionID, version: release.version,
                  gameVersions: release.gameVersions, loaders: release.loaders)
    }
}

actor ModListings {
    static let shared = ModListings(file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("blockintouch-mod-listings.json"))

    private let file: URL?
    private var found: [String: ModListing] = [:]
    /// Not on Modrinth, as far as this run knows.
    private var absent: Set<String> = []

    init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: ModListing].self, from: data) {
            found = saved
        }
    }

    /// What is already known, by SHA-1. Never asks.
    func cached(_ hashes: [String]) -> [String: ModListing] {
        var known: [String: ModListing] = [:]
        for hash in hashes { known[hash] = found[hash] }
        return known
    }

    func remember(_ releases: [String: ContentRelease]) {
        guard !releases.isEmpty else { return }
        for (hash, release) in releases { found[hash] = ModListing(release) }
        save()
    }

    /// Asks about the files not asked about today. Offline or slow, it answers with what it knew.
    func lookUp(_ hashes: [String], within seconds: Double = 8) async -> [String: ModListing] {
        let stale = Date().addingTimeInterval(-24 * 3600)
        // authors add versions to a file later, so an old answer is asked again
        let unknown = Set(hashes).filter { !absent.contains($0) && (found[$0].map { $0.asked < stale } ?? true) }
        if !unknown.isEmpty, let answers = await Self.ask(Array(unknown), within: seconds) {
            absent.formUnion(unknown.subtracting(answers.keys))
            for hash in unknown where answers[hash] == nil { found[hash] = nil }
            remember(answers)
        }
        return cached(hashes)
    }

    private nonisolated static func ask(_ hashes: [String], within seconds: Double) async -> [String: ContentRelease]? {
        await withTaskGroup(of: [String: ContentRelease]?.self) { group in
            group.addTask { try? await Modrinth.files(sha1: hashes) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(found) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
