import Foundation

/// The Java mod loaders, the same for both engines (Geode and Classic Java). An installation says
/// which with `profile.loader` ("fabric", "quilt", "forge", "neoforge", "optifine") and may pin a
/// version in `profile.options["loaderVersion"]`: the loader's own number ("0.16.10", "47.3.0",
/// "21.1.90", "HD_U_J9"). Without one, Play picks. Installing is Play's job (JavaLoaders.ready).
///
/// This file only reads version lists and names: nothing here touches the network or the disk.
enum JavaLoaders {
    static let choices = ["fabric", "quilt", "neoforge", "forge", "optifine"]

    static func title(_ loader: String) -> String {
        switch loader.lowercased() {
        case "neoforge": "NeoForge"
        case "optifine": "OptiFine"
        default: loader.capitalized
        }
    }

    struct Version: Identifiable, Hashable, Sendable {
        var id: String
        var stable: Bool
        var beta = false
        /// "Recommended", "Latest" or nil.
        var note: String?
    }

    /// Minecraft version to the loader's versions for it, best first.
    typealias Listing = [String: [Version]]

    /// Whether the loader can exist for `minecraft` at all, for when its list isn't here.
    static func canExist(_ loader: String, minecraft: String) -> Bool {
        switch loader {
        case "forge": !isBefore(minecraft, oldestForge)
        case "neoforge": !isBefore(minecraft, "1.20.2")
        case "optifine": !isBefore(minecraft, oldestOptiFine)
        default: true
        }
    }

    /// Before these, the loader changes Minecraft's own jar, which neither engine does.
    static let oldestForge = "1.6.4"
    static let oldestOptiFine = "1.7.2"

    /// Up to 1.12.2 Forge only needs files put in place; later ones, and NeoForge, run their installer.
    static func mayNeedInstaller(_ loader: String, minecraft: String) -> Bool {
        loader == "neoforge" || loader == "forge" && isBefore("1.12.2", minecraft)
    }

    static func isBefore(_ a: String, _ b: String) -> Bool { a.compare(b, options: .numeric) == .orderedAscending }

    /// 0.24.0 before 0.24.0-beta.2, before 0.20.1.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func split(_ text: String) -> (String, String?) {
            let parts = text.split(separator: "-", maxSplits: 1).map(String.init)
            return (parts.first ?? "", parts.count > 1 ? parts[1] : nil)
        }
        let (x, y) = (split(a), split(b))
        let order = x.0.compare(y.0, options: .numeric)
        if order != .orderedSame { return order == .orderedDescending }
        guard let early = x.1 else { return y.1 != nil }
        guard let other = y.1 else { return false }
        return early.compare(other, options: .numeric) == .orderedDescending
    }

    // MARK: Lists

    static func mavenVersions(_ metadata: String) -> [String] {
        metadata.matches(of: #/<version>([0-9A-Za-z.+_-]+)</version>/#).map { String($0.1) }
    }

    /// Forge's maven names are "<minecraft>-<forge>", some with a branch after them
    /// ("1.7.10-10.13.4.1614-1.7.10"). `names` gives the full one back for a download.
    static func forge(metadata: String, promotions: [String: String]) -> (listing: Listing, names: [String: String]) {
        var builds: [String: [String]] = [:]
        var names: [String: String] = [:]
        for full in mavenVersions(metadata) {
            let parts = full.split(separator: "-").map(String.init)
            guard parts.count >= 2, isNumbers(parts[0]), isNumbers(parts[1]), !isBefore(parts[0], oldestForge),
                  names[parts[0] + "-" + parts[1]] == nil else { continue }
            names[parts[0] + "-" + parts[1]] = full
            builds[parts[0], default: []].append(parts[1])
        }
        var listing: Listing = [:]
        for (minecraft, list) in builds {
            let recommended = promotions[minecraft + "-recommended"], latest = promotions[minecraft + "-latest"]
            listing[minecraft] = list.sorted { isNewer($0, than: $1) }.map { build in
                Version(id: build, stable: true,
                        note: build == recommended ? "Recommended" : build == latest ? "Latest" : nil)
            }
        }
        return (listing, names)
    }

    /// NeoForge names its versions after Minecraft's: 1.21.1 is 21.1.x, 1.21 is 21.0.x, 26.1 is 26.1.0.x.
    static func neoForgeMinecraft(_ version: String) -> String? {
        // "+" marks builds for snapshots
        guard !version.contains("+") else { return nil }
        let parts = version.prefix { $0 != "-" }.split(separator: ".").map { Int($0) }
        guard parts.count >= 3, !parts.contains(nil) else { return nil }
        let numbers = parts.compactMap { $0 }
        if numbers[0] >= 26 {
            guard numbers.count >= 4 else { return nil }
            return "\(numbers[0]).\(numbers[1])" + (numbers[2] > 0 ? ".\(numbers[2])" : "")
        }
        guard numbers[0] >= 20 else { return nil }
        return "1.\(numbers[0])" + (numbers[1] > 0 ? ".\(numbers[1])" : "")
    }

    static func neoForge(metadata: String) -> Listing {
        var grouped: [String: [String]] = [:]
        for version in mavenVersions(metadata) {
            if let minecraft = neoForgeMinecraft(version) { grouped[minecraft, default: []].append(version) }
        }
        return grouped.mapValues { list in
            var latestMarked = false
            return list.sorted { isNewer($0, than: $1) }.map { id in
                let beta = id.contains("beta") || id.contains("alpha")
                var item = Version(id: id, stable: !beta, beta: beta)
                if !beta && !latestMarked {
                    item.note = "Latest"
                    latestMarked = true
                }
                return item
            }
        }
    }

    /// optifine.net/downloads, which lists newest first, previews above the finished ones.
    static func optiFine(page: String) -> Listing {
        var listing: Listing = [:]
        var seen: Set<String> = []
        for match in page.matches(of: #/adloadx\?f=(preview_)?OptiFine_([0-9.]+)_([A-Za-z0-9_]+)\.jar/#) {
            var minecraft = String(match.2)
            if minecraft.hasSuffix(".0") { minecraft = String(minecraft.dropLast(2)) } // "1.9.0" is 1.9
            let edition = String(match.3), preview = match.1 != nil
            guard !isBefore(minecraft, oldestOptiFine), seen.insert(minecraft + "_" + edition).inserted else { continue }
            listing[minecraft, default: []].append(Version(id: edition, stable: !preview, beta: preview))
        }
        return listing.mapValues { list in
            var list = list
            if let first = list.firstIndex(where: \.stable) { list[first].note = "Latest" }
            return list
        }
    }

    /// What Play takes when no version is pinned.
    static func automatic(_ versions: [Version]) -> Version? {
        versions.first { $0.note == "Recommended" } ?? versions.first(where: \.stable) ?? versions.first
    }

    // MARK: Names

    /// The loader's own number from what a modpack or an old profile may say ("forge-47.3.0",
    /// "1.20.1-47.3.0", "OptiFine_HD_U_J9").
    static func normalized(_ chosen: String, loader: String, minecraft: String) -> String {
        var text = chosen.trimmingCharacters(in: .whitespacesAndNewlines)
        func drop(_ prefix: String) {
            if text.lowercased().hasPrefix(prefix.lowercased()) { text.removeFirst(prefix.count) }
        }
        switch loader {
        case "forge":
            drop("forge-")
            drop(minecraft + "-")
            drop("forge-")
            text = String(text.prefix { $0 != "-" })
        case "neoforge":
            drop("neoforge-")
        case "optifine":
            drop(minecraft + "-")
            drop("OptiFine_")
            drop(minecraft + "_")
        default:
            break
        }
        return text
    }

    /// The loader version that a version id in the game store is, or nil when it is something else.
    /// The ids are the installers' own, old and new, and OptiFine's.
    static func loaderVersion(ofID id: String, loader: String, minecraft: String) -> String? {
        switch loader {
        case "forge":
            // 1.20.1-forge-47.3.0, 1.8.9-forge1.8.9-11.15.1.2318-1.8.9, 1.7.10-Forge10.13.4.1614-1.7.10
            guard id.hasPrefix(minecraft + "-") else { return nil }
            var rest = id.dropFirst(minecraft.count + 1)
            guard rest.lowercased().hasPrefix("forge") else { return nil }
            rest = rest.dropFirst(5)
            if rest.hasPrefix("-") { rest = rest.dropFirst() }
            if rest.hasPrefix(minecraft + "-") { rest = rest.dropFirst(minecraft.count + 1) }
            let build = String(rest.prefix { $0 != "-" })
            return isNumbers(build) ? build : nil
        case "neoforge":
            guard id.hasPrefix("neoforge-") else { return nil }
            let version = String(id.dropFirst(9))
            return neoForgeMinecraft(version) == minecraft ? version : nil
        case "optifine":
            let prefix = minecraft + "-OptiFine_"
            return id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : nil
        default:
            let prefix = loader + "-loader-", suffix = "-" + minecraft
            guard id.hasPrefix(prefix), id.hasSuffix(suffix), id.count > prefix.count + suffix.count else { return nil }
            return String(id.dropFirst(prefix.count).dropLast(suffix.count))
        }
    }

    private static func isNumbers(_ text: String) -> Bool {
        text.contains(".") && text.allSatisfy { $0.isNumber || $0 == "." } && text.first?.isNumber == true
    }

    /// "group:artifact:version[:classifier][@ext]" to where a maven keeps it.
    static func mavenPath(_ coordinate: String) -> String? {
        let typed = coordinate.split(separator: "@").map(String.init)
        let parts = (typed.first ?? "").split(separator: ":").map(String.init)
        guard parts.count >= 3, !coordinate.contains(".."), !coordinate.contains("/") else { return nil }
        let file = parts[1] + "-" + parts[2] + (parts.count > 3 ? "-" + parts[3] : "") + "." + (typed.count > 1 ? typed[1] : "jar")
        return parts[0].replacingOccurrences(of: ".", with: "/") + "/" + parts[1] + "/" + parts[2] + "/" + file
    }
}

/// The name from when only Geode had Forge and NeoForge.
typealias GeodeLoaders = JavaLoaders
