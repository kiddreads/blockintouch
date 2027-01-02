import Foundation
import ZIPFoundation

/// Getting a loader into a game store, for both engines. Fabric and Quilt are a version JSON from
/// their meta servers. Forge up to 1.12.2 and OptiFine are files put in place. Newer Forge and
/// NeoForge patch the game with Java, so their own installer runs in the engine's Java window; Java
/// starts once per app run, so Blockintouch closes afterwards and the next start says how it went.
extension JavaLoaders {
    /// Play found no OptiFine to use. Only its own site hands it out, so the player fetches it.
    struct NeedsOptiFine: LocalizedError {
        var minecraft: String
        /// The chosen edition, nil for any.
        var edition: String?
        var errorDescription: String? { "OptiFine for Minecraft \(minecraft) has to come from optifine.net first." }
    }

    /// Play opened a loader's installer instead of the game.
    @MainActor static var installing = false

    // MARK: Play

    /// The version id to launch for the installation, installing its loader where that can be done
    /// here. Nil when the loader's installer took over the screen.
    @MainActor
    static func ready(_ profile: GameProfile, in store: URL, selectVanilla: () throws -> Void,
                      runInstaller: (_ jar: URL, _ java: Int) throws -> Void) async throws -> String? {
        installing = false
        let minecraft = profile.version
        guard let loader = profile.loader, !loader.isEmpty else { return minecraft }
        let chosen = profile.options["loaderVersion"].flatMap {
            $0.isEmpty ? nil : normalized($0, loader: loader, minecraft: minecraft)
        }
        if loader == "fabric" || loader == "quilt" {
            return try await install(loader, version: chosen, minecraft: minecraft, into: store)
        }
        guard choices.contains(loader) else {
            throw BlockintouchError.message("\(title(loader)) isn’t a loader Blockintouch can install.")
        }
        if let id = installed(loader, version: chosen, minecraft: minecraft, in: store) { return id }
        if loader == "optifine" { throw NeedsOptiFine(minecraft: minecraft, edition: chosen) }

        let (jar, version) = try await installer(loader, version: chosen, minecraft: minecraft)
        switch try await open(jar, loader: loader, version: version, minecraft: minecraft, into: store) {
        case .done(let id):
            try? FileManager.default.removeItem(at: jar)
            return id
        case .run(let java):
            try Task.checkCancellation()
            // the installer adds itself next to the selected installation
            try selectVanilla()
            remember(.init(profile: profile.id, name: profile.name, loader: loader, minecraft: minecraft,
                           version: version, engine: profile.engine))
            do {
                try runInstaller(jar, java)
            } catch {
                remember(nil)
                throw error
            }
            installing = true
            return nil
        }
    }

    // MARK: Lists

    private actor Lists {
        static let shared = Lists()
        private var kept: [String: (listing: Listing, names: [String: String])] = [:]

        func get(_ loader: String) async throws -> (listing: Listing, names: [String: String]) {
            if let found = kept[loader] { return found }
            func text(_ address: String) async throws -> String {
                String(decoding: try await ClassicDownloader.data(from: URL(string: address)!, attempts: 3), as: UTF8.self)
            }
            let found: (listing: Listing, names: [String: String])
            switch loader {
            case "forge":
                let metadata = try await text("https://maven.minecraftforge.net/net/minecraftforge/forge/maven-metadata.xml")
                // only marks the recommended builds: the list is good without it
                let slim = try? await text("https://files.minecraftforge.net/net/minecraftforge/forge/promotions_slim.json")
                let promotions = slim.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
                found = JavaLoaders.forge(metadata: metadata, promotions: promotions?["promos"] as? [String: String] ?? [:])
            case "neoforge":
                found = (JavaLoaders.neoForge(metadata: try await text("https://maven.neoforged.net/releases/net/neoforged/neoforge/maven-metadata.xml")), [:])
            default:
                found = (JavaLoaders.optiFine(page: try await text("https://optifine.net/downloads")), [:])
            }
            guard !found.listing.isEmpty else {
                throw BlockintouchError.message("\(JavaLoaders.title(loader))’s version list looks wrong. Try again later.")
            }
            kept[loader] = found
            return found
        }
    }

    private static func base(_ loader: String) throws -> String {
        switch loader {
        case "fabric": return "https://meta.fabricmc.net/v2"
        case "quilt": return "https://meta.quiltmc.org/v3"
        default: throw BlockintouchError.message("\(title(loader)) isn’t a loader Blockintouch can install.")
        }
    }

    private static func escaped(_ text: String) throws -> String {
        guard !text.contains("/"), let value = text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw BlockintouchError.message("That version name can't be used.")
        }
        return value
    }

    private static func notAvailable(_ loader: String, _ minecraft: String) -> BlockintouchError {
        .message("\(title(loader)) isn’t available for Minecraft \(minecraft).")
    }

    /// The loader's versions for `minecraft`, best first.
    static func versions(_ loader: String, minecraft: String) async throws -> [Version] {
        if loader == "forge" && !canExist(loader, minecraft: minecraft) {
            throw BlockintouchError.message("Forge for Minecraft \(minecraft) can’t be installed here. It works from \(oldestForge).")
        }
        if loader != "fabric" && loader != "quilt" {
            guard let found = try await Lists.shared.get(loader).listing[minecraft] else { throw notAvailable(loader, minecraft) }
            return found
        }
        // Sorted here: Quilt's list isn't in order, and doesn't say which are stable.
        let list = try await json(URL(string: "\(try base(loader))/versions/loader/\(try escaped(minecraft))")!)
        let found = (list as? [[String: Any]] ?? []).compactMap { entry -> Version? in
            guard let item = entry["loader"] as? [String: Any], let id = item["version"] as? String else { return nil }
            return Version(id: id, stable: item["stable"] as? Bool ?? !id.contains("-"), beta: id.contains("-"))
        }
        guard !found.isEmpty else { throw notAvailable(loader, minecraft) }
        return found.sorted { isNewer($0.id, than: $1.id) }
    }

    /// The Minecraft versions the loader exists for.
    static func games(_ loader: String) async throws -> Set<String> {
        if loader != "fabric" && loader != "quilt" { return Set(try await Lists.shared.get(loader).listing.keys) }
        let list = try await json(URL(string: "\(try base(loader))/versions/game")!) as? [[String: Any]] ?? []
        let games = Set(list.compactMap { $0["version"] as? String })
        guard !games.isEmpty else { throw BlockintouchError.message("\(title(loader))’s version list looks wrong.") }
        return games
    }

    private static func json(_ url: URL) async throws -> Any {
        try JSONSerialization.jsonObject(with: try await ClassicDownloader.data(from: url))
    }

    // MARK: What is there

    /// The id in the store of this loader for `minecraft`: the chosen version, or the newest for nil.
    static func installed(_ loader: String, version: String?, minecraft: String, in store: URL) -> String? {
        let wanted = version.flatMap { $0.isEmpty ? nil : normalized($0, loader: loader, minecraft: minecraft) }
        let versions = store.appendingPathComponent("versions", isDirectory: true).resolvingSymlinksInPath()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? []
        let found = names.compactMap { name -> (id: String, version: String)? in
            guard let own = loaderVersion(ofID: name, loader: loader, minecraft: minecraft),
                  wanted == nil || wanted == own, isComplete(name, in: store) else { return nil }
            // OptiFine's previews come before the finished one of the same name
            return (name, own.replacingOccurrences(of: "_pre", with: "-pre"))
        }
        return found.max { isNewer($1.version, than: $0.version) }?.id
    }

    /// Files an installer has to make, written before it runs: a version JSON alone can be what a
    /// failed run left.
    private static let outputsFile = "blockintouch-outputs.json"

    private static func isComplete(_ id: String, in store: URL) -> Bool {
        let folder = store.appendingPathComponent("versions/\(id)", isDirectory: true)
        guard Files.exists(folder.appendingPathComponent("\(id).json")) else { return false }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(outputsFile)),
              let outputs = try? JSONDecoder().decode([String].self, from: data) else { return true }
        return outputs.allSatisfy { Files.exists(store.appendingPathComponent("libraries/" + $0)) }
    }

    // MARK: Fabric and Quilt

    /// Installs `version` of the loader for `minecraft`, or its newest stable one for nil, and
    /// returns the id it has in the game store.
    static func install(_ loader: String, version: String?, minecraft: String, into store: URL) async throws -> String {
        let loaderVersion: String
        if let version, !version.isEmpty {
            loaderVersion = version
        } else {
            let all = try await versions(loader, minecraft: minecraft)
            loaderVersion = (all.first(where: \.stable) ?? all[0]).id
        }
        let (base, mc, encoded) = (try base(loader), try escaped(minecraft), try escaped(loaderVersion))
        let profileURL = URL(string: "\(base)/versions/loader/\(mc)/\(encoded)/profile/json")!
        let data = try await ClassicDownloader.data(from: profileURL)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = object["id"] as? String, isSafeName(id) else {
            throw BlockintouchError.message("\(title(loader)) \(loaderVersion) for Minecraft \(minecraft) couldn't be downloaded.")
        }
        try write(data, to: store.appendingPathComponent("versions/\(id)/\(id).json"))
        Log.info(.downloads, "Installed \(id)")
        return id
    }

    // MARK: Forge and NeoForge

    private enum Opened {
        case done(String)
        /// Its installer has to run, on at least this Java.
        case run(java: Int)
    }

    /// Downloads the installer for the chosen or recommended version, checked against the SHA-1 next to it.
    private static func installer(_ loader: String, version chosen: String?, minecraft: String) async throws -> (URL, String) {
        let name = title(loader)
        let list = try await versions(loader, minecraft: minecraft)
        guard let version = chosen ?? automatic(list)?.id, list.contains(where: { $0.id == version }) else {
            throw BlockintouchError.message("\(name) \(chosen ?? "") isn’t available for Minecraft \(minecraft). "
                                            + "Choose another version in this installation’s settings.")
        }
        let address: String
        if loader == "forge" {
            let full = try await Lists.shared.get(loader).names[minecraft + "-" + version] ?? minecraft + "-" + version
            address = "https://maven.minecraftforge.net/net/minecraftforge/forge/\(full)/forge-\(full)-installer.jar"
        } else {
            address = "https://maven.neoforged.net/releases/net/neoforged/neoforge/\(version)/neoforge-\(version)-installer.jar"
        }
        guard let url = URL(string: address), let sumURL = URL(string: address + ".sha1") else { throw notAvailable(loader, minecraft) }
        let data = try await ClassicDownloader.data(from: url)
        let jar = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
        try data.write(to: jar, options: .atomic)
        let sum = String(decoding: try await ClassicDownloader.data(from: sumURL).prefix(40), as: UTF8.self).lowercased()
        guard try ClassicDownloader.sha1(of: jar) == sum else {
            try? FileManager.default.removeItem(at: jar)
            throw BlockintouchError.message("\(name)’s installer arrived damaged. Press Play again.")
        }
        Log.info(.downloads, "Got \(jar.lastPathComponent)")
        return (jar, version)
    }

    /// Installs what needs no Java right away; says so when the installer has to run.
    private static func open(_ jar: URL, loader: String, version: String, minecraft: String, into store: URL) async throws -> Opened {
        let archive = try Zip.open(jar)
        let profile = try object(in: archive, "install_profile.json")
        if let install = profile["install"] as? [String: Any], let info = profile["versionInfo"] as? [String: Any] {
            return .done(try await installOld(install, info, from: archive, build: version, minecraft: minecraft, into: store))
        }
        var json = try object(in: archive, (profile["json"] as? String ?? "version.json").trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        guard let id = json["id"] as? String, isSafeName(id) else { throw damaged(loader) }
        let vanilla = try await vanillaJSON(minecraft, in: store)
        let processors = (profile["processors"] as? [[String: Any]] ?? [])
            .filter { ($0["sides"] as? [String])?.contains("client") ?? true }

        if processors.isEmpty {
            // 1.12.2's last builds: the loader's own jar is inside the installer, the rest is downloaded at Play
            for library in json["libraries"] as? [[String: Any]] ?? [] {
                guard let artifact = (library["downloads"] as? [String: Any])?["artifact"] as? [String: Any],
                      (artifact["url"] as? String ?? "").isEmpty, let path = artifact["path"] as? String else { continue }
                let target = try libraryFile(path, in: store)
                try write(try data(in: archive, "maven/" + path), to: target)
                if let expected = artifact["sha1"] as? String, try ClassicDownloader.sha1(of: target) != expected.lowercased() {
                    throw damaged(loader)
                }
            }
            json["releaseTime"] = vanilla["releaseTime"]
            json["time"] = vanilla["time"]
            try writeVersion(json, id: id, into: store)
            return .done(id)
        }

        // every installer names its patched game PATCHED
        let patched = ((profile["data"] as? [String: Any])?["PATCHED"] as? [String: Any])?["client"] as? String
        let outputs = [patched].compactMap { $0 }
            .compactMap { mavenPath($0.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))) }
        try write(try JSONEncoder().encode(outputs), to: store.appendingPathComponent("versions/\(id)/\(outputsFile)"))
        return .run(java: (vanilla["javaVersion"] as? [String: Any])?["majorVersion"] as? Int ?? 8)
    }

    /// Forge up to 1.12.2: the installer's profile is the version JSON, its universal jar a library.
    private static func installOld(_ install: [String: Any], _ info: [String: Any], from archive: Archive,
                                   build: String, minecraft: String, into store: URL) async throws -> String {
        guard let own = install["path"] as? String, let file = install["filePath"] as? String else { throw damaged("forge") }
        let vanilla = try await vanillaJSON(minecraft, in: store)
        // 1.6's profile lists Minecraft's own libraries too, and doesn't say what it builds on
        let standalone = info["inheritsFrom"] == nil
        let games = Set((vanilla["libraries"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })

        var libraries: [[String: Any]] = []
        for entry in info["libraries"] as? [[String: Any]] ?? [] {
            try Task.checkCancellation()
            guard let name = entry["name"] as? String, let path = mavenPath(name) else { throw damaged("forge") }
            var library = entry
            for key in ["url", "checksums", "clientreq", "serverreq"] { library[key] = nil }
            let target = try libraryFile(path, in: store)
            var address = ""
            if name == own {
                try write(try data(in: archive, file), to: target)
            } else if standalone && games.contains(name) {
                continue
            } else if let repository = entry["url"] as? String {
                address = try await fetch(path, from: repository, to: target)
            } else {
                libraries.append(library) // Mojang's own repository, as the downloaders work out from the name
                continue
            }
            library["downloads"] = ["artifact": ["path": path, "url": address, "sha1": try ClassicDownloader.sha1(of: target)]]
            libraries.append(library)
        }

        let id = "\(minecraft)-forge-\(build)"
        var json = info
        json["id"] = id
        json["inheritsFrom"] = minecraft
        json["libraries"] = libraries
        json["jar"] = nil
        json["logging"] = nil
        json["releaseTime"] = vanilla["releaseTime"]
        json["time"] = vanilla["time"]
        try writeVersion(json, id: id, into: store)
        return id
    }

    /// A library of an old Forge, from the repository it names, else Mojang's or Maven Central.
    /// Returns where it came from.
    private static func fetch(_ path: String, from repository: String, to target: URL) async throws -> String {
        // files.minecraftforge.net/maven is the old name of Forge's maven
        let named = repository.replacingOccurrences(of: "http://", with: "https://")
            .replacingOccurrences(of: "https://files.minecraftforge.net/maven/", with: "https://maven.minecraftforge.net/")
        let places = [named.hasSuffix("/") ? named : named + "/",
                      "https://libraries.minecraft.net/", "https://repo1.maven.org/maven2/"]
        var problem: Error = damaged("forge")
        for place in places {
            guard let url = URL(string: place + path) else { continue }
            if Files.exists(target) { return url.absoluteString }
            do {
                let data = try await ClassicDownloader.data(from: url, attempts: 2)
                try write(data, to: target)
                if let sumURL = URL(string: place + path + ".sha1"),
                   let sum = try? await ClassicDownloader.data(from: sumURL, attempts: 1),
                   try ClassicDownloader.sha1(of: target) != String(decoding: sum.prefix(40), as: UTF8.self).lowercased() {
                    try FileManager.default.removeItem(at: target)
                    throw BlockintouchError.message("\(target.lastPathComponent) arrived damaged. Press Play again.")
                }
                return url.absoluteString
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problem = error
            }
        }
        throw problem
    }

    // MARK: OptiFine

    /// Puts the player's OptiFine jar in place, the way Crystall does: the jar is the library that
    /// LaunchWrapper starts. `name` is the file's name, which says the versions. Returns the edition.
    static func installOptiFine(_ jar: URL, name: String, minecraft: String, into store: URL) async throws -> String {
        let wrong = BlockintouchError.message("That file isn’t OptiFine. Download OptiFine_…​.jar from optifine.net and leave its name as it is.")
        guard let match = name.firstMatch(of: #/OptiFine_([0-9]+(?:\.[0-9]+)+)_([A-Za-z0-9_]+)/#) else { throw wrong }
        let archive = try Zip.open(jar)
        guard archive["optifine/OptiFineTweaker.class"] != nil else { throw wrong }
        var made = String(match.1)
        if made.hasSuffix(".0") { made = String(made.dropLast(2)) }
        guard made == minecraft else {
            throw BlockintouchError.message("That OptiFine is for Minecraft \(made). This installation needs the one for \(minecraft).")
        }
        let edition = String(match.2), full = "\(minecraft)_\(edition)", id = "\(minecraft)-OptiFine_\(edition)"
        let vanilla = try await vanillaJSON(minecraft, in: store)

        func place(_ artifact: String, _ version: String, _ contents: Data) throws -> [String: Any] {
            let path = "optifine/\(artifact)/\(version)/\(artifact)-\(version).jar"
            try write(contents, to: try libraryFile(path, in: store))
            // no address and no SHA-1: the file is the player's, and Geode rewrites it once when it patches the game
            return ["name": "optifine:\(artifact):\(version)", "downloads": ["artifact": ["path": path, "url": ""]]]
        }
        let library = try place("OptiFine", full, try Data(contentsOf: jar))
        // newer ones bring what starts them along
        var wrapper: [String: Any] = ["name": "net.minecraft:launchwrapper:1.12"]
        if archive["launchwrapper-of.txt"] != nil {
            let number = String(decoding: try data(in: archive, "launchwrapper-of.txt"), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !number.isEmpty && number.allSatisfy({ $0.isNumber || $0 == "." }) && isSafeName(number) {
                wrapper = try place("launchwrapper-of", number, try data(in: archive, "launchwrapper-of-\(number).jar"))
            }
        }

        var json: [String: Any] = ["id": id, "inheritsFrom": minecraft, "type": "release",
                                   "mainClass": "net.minecraft.launchwrapper.Launch", "libraries": [library, wrapper]]
        json["releaseTime"] = vanilla["releaseTime"]
        json["time"] = vanilla["time"]
        let tweak = ["--tweakClass", "optifine.OptiFineTweaker"]
        if let old = vanilla["minecraftArguments"] as? String {
            json["minecraftArguments"] = old + " " + tweak.joined(separator: " ") // before 1.13 it is one text
        } else {
            json["arguments"] = ["game": tweak]
        }
        try writeVersion(json, id: id, into: store)
        return edition
    }

    // MARK: Files

    /// Mojang's version JSON, from the store or fetched into it.
    private static func vanillaJSON(_ minecraft: String, in store: URL) async throws -> [String: Any] {
        guard isSafeName(minecraft) else { throw BlockintouchError.message("That version name can't be used.") }
        let file = store.appendingPathComponent("versions/\(minecraft)/\(minecraft).json")
        if let data = try? Data(contentsOf: file), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return object
        }
        let list = try await json(ClassicDownloader.manifestURL) as? [String: Any]
        guard let entry = (list?["versions"] as? [[String: Any]])?.first(where: { $0["id"] as? String == minecraft }),
              let url = (entry["url"] as? String).flatMap(URL.init(string:)) else {
            throw BlockintouchError.message("Mojang’s version list has no version “\(minecraft)”.")
        }
        let data = try await ClassicDownloader.data(from: url)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw BlockintouchError.message("Minecraft \(minecraft)’s file list arrived damaged. Try again.")
        }
        try write(data, to: file)
        return object
    }

    private static func damaged(_ loader: String) -> BlockintouchError {
        .message("\(title(loader))’s installer doesn’t look right. Choose another version.")
    }

    private static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("..") && name != "."
    }

    private static func libraryFile(_ path: String, in store: URL) throws -> URL {
        guard Zip.safePath(path) == path else { throw BlockintouchError.message("A loader file has a bad path.") }
        return store.appendingPathComponent("libraries/" + path)
    }

    private static func data(in archive: Archive, _ path: String) throws -> Data {
        guard let entry = archive[path] else { throw BlockintouchError.message("The loader’s file is missing \(path).") }
        var data = Data()
        _ = try archive.extract(entry) { data.append($0) }
        return data
    }

    private static func object(in archive: Archive, _ path: String) throws -> [String: Any] {
        guard let object = (try? JSONSerialization.jsonObject(with: try data(in: archive, path))) as? [String: Any] else {
            throw BlockintouchError.message("The loader’s installer can’t be read.")
        }
        return object
    }

    private static func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    private static func writeVersion(_ json: [String: Any], id: String, into store: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .withoutEscapingSlashes])
        try write(data, to: store.appendingPathComponent("versions/\(id)/\(id).json"))
        Log.info(.downloads, "Installed \(id)")
    }

    // MARK: Across the restart

    struct Pending: Codable {
        var profile: UUID
        var name: String
        var loader: String
        var minecraft: String
        var version: String
        var engine: EngineKind
    }

    private static let pendingKey = "java.installing"

    static func remember(_ pending: Pending?) {
        UserDefaults.standard.set(pending.flatMap { try? JSONEncoder().encode($0) }, forKey: pendingKey)
    }

    /// Once, after the installer closed Blockintouch: what was being installed.
    static func takePending() -> Pending? {
        let data = UserDefaults.standard.data(forKey: pendingKey)
        remember(nil)
        return data.flatMap { try? JSONDecoder().decode(Pending.self, from: $0) }
    }
}
