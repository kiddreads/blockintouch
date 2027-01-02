import Foundation

/// Forge and NeoForge. Unlike Fabric and Quilt they come as an installer that is a Java program, so
/// Crystall's Java window runs it. Java starts once per app run: Blockintouch closes afterwards,
/// and the next start says how it went.
enum GeodeLoaders {
    static let choices = ["fabric", "quilt", "neoforge", "forge"]

    static func title(_ loader: String) -> String { loader == "neoforge" ? "NeoForge" : loader.capitalized }

    /// The newest installed version id of a loader for `minecraft`, by the names the installers use.
    static func installed(_ loader: String, minecraft: String, in store: URL) -> String? {
        guard let prefix = idPrefix(loader, minecraft) else { return nil }
        let versions = store.appendingPathComponent("versions", isDirectory: true).resolvingSymlinksInPath()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && Files.exists(versions.appendingPathComponent("\($0)/\($0).json")) }
            .max { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    private static func idPrefix(_ loader: String, _ minecraft: String) -> String? {
        loader == "forge" ? minecraft + "-forge-" : neoForgePrefix(minecraft).map { "neoforge-" + $0 }
    }

    /// NeoForge names its versions after Minecraft's: 1.21.1 is 21.1.x, 1.21 is 21.0.x, 26.1 is 26.1.0.x.
    static func neoForgePrefix(_ minecraft: String) -> String? {
        let parts = minecraft.split(separator: ".").map { Int($0) }
        guard parts.count >= 2, parts.count <= 3, !parts.contains(nil) else { return nil }
        let numbers = parts.compactMap { $0 }
        let last = numbers.count == 3 ? numbers[2] : 0
        return numbers[0] == 1 ? "\(numbers[1]).\(last)." : "\(numbers[0]).\(numbers[1]).\(last)."
    }

    /// Downloads the newest installer for `minecraft`, checked against the SHA-1 next to it.
    static func installer(_ loader: String, minecraft: String) async throws -> URL {
        let base: String, artifact: String, prefix: String
        if loader == "forge" {
            guard minecraft.compare("1.12.2", options: .numeric) != .orderedAscending else {
                throw BlockintouchError.message("Forge for Minecraft \(minecraft) installs differently. Install it in Geode’s own launcher (Geode setup).")
            }
            (base, artifact, prefix) = ("https://maven.minecraftforge.net/net/minecraftforge/forge", "forge", minecraft + "-")
        } else {
            guard let own = neoForgePrefix(minecraft) else {
                throw BlockintouchError.message("NeoForge isn’t available for Minecraft \(minecraft).")
            }
            (base, artifact, prefix) = ("https://maven.neoforged.net/releases/net/neoforged/neoforge", "neoforge", own)
        }
        let list = String(decoding: try await ClassicDownloader.data(from: URL(string: base + "/maven-metadata.xml")!), as: UTF8.self)
        guard let version = newest(in: list, prefix: prefix) else {
            throw BlockintouchError.message("\(title(loader)) isn’t available for Minecraft \(minecraft).")
        }
        let address = "\(base)/\(version)/\(artifact)-\(version)-installer.jar"
        guard let url = URL(string: address), let sumURL = URL(string: address + ".sha1") else {
            throw BlockintouchError.message("\(title(loader))’s version list looks wrong. Try again later.")
        }
        let jar = FileManager.default.temporaryDirectory.appendingPathComponent("\(artifact)-\(version)-installer.jar")
        try (try await ClassicDownloader.data(from: url)).write(to: jar, options: .atomic)
        let sum = String(decoding: try await ClassicDownloader.data(from: sumURL).prefix(40), as: UTF8.self).lowercased()
        guard try ClassicDownloader.sha1(of: jar) == sum else {
            try? FileManager.default.removeItem(at: jar)
            throw BlockintouchError.message("\(title(loader))’s installer arrived damaged. Press Play again.")
        }
        Log.info(.downloads, "Got \(jar.lastPathComponent)")
        return jar
    }

    /// The newest finished version with this prefix in a maven-metadata.xml, or the newest beta.
    static func newest(in metadata: String, prefix: String) -> String? {
        let all = metadata.matches(of: #/<version>([0-9A-Za-z.+_-]+)</version>/#).map { String($0.1) }.filter { $0.hasPrefix(prefix) }
        let finished = all.filter { !$0.contains("beta") && !$0.contains("alpha") && !$0.contains("snapshot") }
        return (finished.isEmpty ? all : finished).max { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    // MARK: Across the restart

    struct Pending: Codable {
        var profile: UUID
        var name: String
        var loader: String
        var minecraft: String
    }

    private static let key = "geode.installing"

    static func remember(_ pending: Pending?) {
        UserDefaults.standard.set(pending.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }

    /// Once, after the installer closed Blockintouch: what was being installed.
    static func takePending() -> Pending? {
        let data = UserDefaults.standard.data(forKey: key)
        remember(nil)
        return data.flatMap { try? JSONDecoder().decode(Pending.self, from: $0) }
    }
}
