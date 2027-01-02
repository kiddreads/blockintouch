import Foundation
import SwiftUI

/// Java versions and loaders for the classic (JVM) engine, from Mojang/Modrinth metadata.
@MainActor
final class JavaCatalog: ObservableObject {
    struct Version: Identifiable, Hashable, Sendable {
        var id: String
        var type: String  // release, snapshot, old_beta, old_alpha
        var released: Date
    }
    @Published var versions: [Version] = []
    /// Why the last refresh failed, nil after a good one.
    @Published var lastError: String?

    private static let manifest = "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"

    private struct Manifest: Codable {
        struct Entry: Codable {
            var id: String
            var type: String
            var releaseTime: String
        }
        var versions: [Entry]
    }

    /// The newest version Classic Java can run: later ones need LWJGL 3.4 (ClassicDownloader.checkEngine).
    static let newestClassic = "1.21.11"

    /// The versions Classic Java can run, so no others are offered.
    var classicVersions: [Version] {
        guard let limit = versions.first(where: { $0.id == Self.newestClassic })?.released else { return versions }
        return versions.filter { $0.released <= limit }
    }

    private static let cacheFile = "java-versions.json"

    init() {}

    /// Shows the cached list at once, then replaces it with Mojang's current one.
    func refresh() async {
        if versions.isEmpty, let cached = JSONStore.read(Manifest.self, from: Self.cacheFile) {
            versions = Self.list(cached)
        }
        guard let url = URL(string: Self.manifest) else { return }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let manifest = try JSONDecoder().decode(Manifest.self, from: data)
            versions = Self.list(manifest)
            lastError = nil
            JSONStore.write(manifest, to: Self.cacheFile)
        } catch {
            lastError = "Couldn't load Mojang's version list. Check your connection."
        }
    }

    private static func list(_ manifest: Manifest) -> [Version] {
        let dates = ISO8601DateFormatter()
        return manifest.versions.map {
            Version(id: $0.id, type: $0.type, released: dates.date(from: $0.releaseTime) ?? .distantPast)
        }
    }
}
