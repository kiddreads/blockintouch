// Which content works for which installation, and which download to take. Pure logic.

import Foundation

enum ContentRules {
    /// The loaders Blockintouch installs for Classic Java and Geode.
    static let classicLoaders = ["fabric", "quilt", "forge", "neoforge"]
    static let modLoaderNames = ["fabric", "quilt", "forge", "neoforge"]

    /// What an installation's page offers. Flame, Java (Web) and Bedrock keep their content their own way.
    static func kinds(engine: EngineKind, loader: String?) -> [ContentKind] {
        switch engine {
        case .horizon: [.mod, .resourcePack, .shaderPack, .dataPack]
        case .geode, .amethyst:
            (modLoaders(loader).isEmpty ? [] : [.mod]) + [.modpack, .resourcePack, .shaderPack, .dataPack, .world]
        case .flame, .web, .bedrockIPA: []
        }
    }

    static func sources(engine: EngineKind, kind: ContentKind) -> [ContentSource] {
        switch engine {
        case .horizon: kind == .resourcePack || kind == .dataPack ? [.modrinth, .horizon] : [.horizon]
        case .geode, .amethyst: kind == .world ? [.curseforge] : [.modrinth, .curseforge]
        case .flame, .web, .bedrockIPA: []
        }
    }

    /// The loaders whose mods this installation loads: Quilt also takes Fabric's. Empty for vanilla
    /// and anything that isn't a mod loader (OptiFine).
    static func modLoaders(_ loader: String?) -> [String] {
        switch loader {
        case "fabric": ["fabric"]
        case "quilt": ["quilt", "fabric"]
        case "forge": ["forge"]
        case "neoforge": ["neoforge"]
        default: []
        }
    }

    /// The newest release among versions listed newest first; else the newest beta or alpha.
    static func best(_ releases: [ContentRelease]) -> ContentRelease? {
        releases.first { $0.releaseType == "release" } ?? releases.first
    }

    /// Whether `candidate` is worth offering over what is installed.
    static func offersUpdate(installed: ContentRelease?, installedID: String, published: Date?,
                             candidate: ContentRelease, minecraft: String, loaders: [String]) -> Bool {
        guard candidate.versionID != installedID else { return false }
        if let installed {
            let fits = (installed.gameVersions.isEmpty || installed.gameVersions.contains(minecraft))
                && (loaders.isEmpty || installed.loaders.isEmpty || !Set(installed.loaders).isDisjoint(with: loaders))
            // Made for something else: any version that fits is better.
            if !fits { return true }
            if installed.releaseType == "release" && candidate.releaseType != "release" { return false }
        }
        guard let have = installed?.published ?? published, let new = candidate.published else { return true }
        return new > have
    }

    // MARK: Engines for a modpack

    /// Classic Java runs up to `newestClassic`. `classic` is Mojang's list of those versions, when known.
    static func fitsClassic(_ minecraft: String, newestClassic: String, classic: [String] = []) -> Bool {
        if classic.contains(minecraft) { return true }
        guard let version = MinecraftVersion(minecraft), let limit = MinecraftVersion(newestClassic) else { return false }
        return version <= limit
    }

    /// The engines that can play a pack, Classic Java first. Geode plays every version and loader.
    static func packEngines(minecraft: String, loader: String?, newestClassic: String, classic: [String],
                            geodeAvailable: Bool, classicAvailable: Bool) -> [EngineKind] {
        var engines: [EngineKind] = []
        if classicAvailable && fitsClassic(minecraft, newestClassic: newestClassic, classic: classic)
            && (loader == nil || classicLoaders.contains(loader ?? "")) {
            engines.append(.amethyst)
        }
        if geodeAvailable { engines.append(.geode) }
        return engines
    }

    // MARK: Crystall Metal

    /// Mods that change OpenGL drawing, which Crystall Metal replaces.
    static func changesOpenGL(_ names: [String]) -> Bool {
        let all = ["sodium", "iris", "indium", "embeddium", "rubidium", "oculus", "vulkanmod", "nvidium"]
        return names.contains { name in all.contains { name.lowercased() == $0 || name.lowercased().hasPrefix($0 + "-") } }
    }

    /// Whether Geode will move such mods aside (EmbeddedGeode.chooseRenderer): Crystall Metal draws on
    /// 26.1 and later, and on 1.21.6 to 1.21.11 with Fabric; Automatic picks it from 26.4.
    static func metalSetsModsAside(minecraft: String, loader: String?, renderer: String?) -> Bool {
        guard let version = MinecraftVersion(minecraft) else { return false }
        func at(_ text: String) -> MinecraftVersion { MinecraftVersion(text)! }
        let chosen = renderer == "crystall_metal"
        let automatic = (renderer ?? "").isEmpty
        guard chosen || automatic && version >= at("26.4") else { return false }
        if version >= at("26.1") { return true }
        return version >= at("1.21.6") && version <= at("1.21.11") && loader == "fabric"
    }

    // MARK: Paths

    /// A relative path from a downloaded list that stays inside its folder, cleaned; else nil.
    static func safeRelativePath(_ path: String) -> String? {
        guard let clean = Zip.safePath(path), clean.utf8.count < 512,
              clean.range(of: #"^[A-Za-z]:"#, options: .regularExpression) == nil else { return nil }
        return clean
    }

    /// A version or loader version from a pack, fit to go into an address and a folder name.
    static func safeVersion(_ text: String) -> Bool {
        !text.isEmpty && text.count < 64 && !text.contains("..")
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_+ ".contains($0)) }
    }
}
