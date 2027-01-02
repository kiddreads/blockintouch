import Foundation

/// The Geode shader: the shader pack of Geode's source (mods/crystall-shader, "the Crystall shader",
/// GPL-3.0), built by tools/crystall/build.sh into Geode/Geode shader.zip. Who can draw it follows
/// what Geode's own code does (Natives/JavaLauncher.m: metalWay, useMetalMod; crystall-metal-26/build.py).
enum GeodeShader {
    /// "on" in GameProfile.options. The key is the one of the old "Built-in shader" switch.
    static let option = "geodeShader"
    static let levelOption = "geodeShaderLevel"
    static let pack = "Geode shader.zip"

    enum Level: String, CaseIterable, Identifiable {
        case fast = "FAST", normal = "NORMAL", beautiful = "BEAUTIFUL"
        var id: String { rawValue }
        var title: String { rawValue.capitalized }

        /// The profile of this level in the pack's shaders.properties.
        var settings: [(String, String)] {
            let (fancy, best) = (self != .fast, self == .beautiful)
            return [("SHINY_BLOCKS", "true"), ("RAIN_PUDDLES", "\(fancy)"), ("GODRAYS", "\(fancy)"), ("AO", "\(fancy)"),
                    ("WATER_CAUSTICS", "\(fancy)"), ("COLORED_SHADOWS", "\(best)"),
                    ("WATER_REFLECTION", fancy ? "2" : "1"), ("CLOUDS", fancy ? "2" : "1"),
                    ("SHADOW_SOFT", best ? "2" : fancy ? "1" : "0"),
                    ("shadowMapResolution", best ? "3072" : fancy ? "1536" : "1024"),
                    ("shadowDistance", best ? "160.0" : fancy ? "96.0" : "64.0")]
        }
    }

    enum Support: Equatable {
        /// Before 1.17: the copy built into Crystall Metal's OpenGL library. One level, no file.
        case builtIn
        /// 1.18 to 1.21.5 with Fabric: Iris draws the file, Crystall Metal draws Iris's OpenGL.
        case iris
        /// 1.21.6 to 1.21.11 with Fabric, and 26.1 to 26.3: Crystall Metal draws the file itself.
        case metal
        /// Would be `iris`, but Iris isn't in the installation.
        case missingIris
        case unavailable(String)
    }

    /// `renderer` is the installation's GeodeRenderer value; `instance` nil for one not made yet.
    static func support(minecraft: String, loader: String?, renderer: String, instance: URL?) -> Support {
        let drawn = drawnBy(minecraft: minecraft, fabric: loader == "fabric", instance: instance)
        if case .unavailable = drawn { return drawn }
        guard renderer == GeodeRenderer.automatic.rawValue || renderer == GeodeRenderer.metal.rawValue else {
            return .unavailable("This renderer can’t draw it. Choose Automatic or Crystall Metal.")
        }
        return drawn
    }

    private static func drawnBy(minecraft: String, fabric: Bool, instance: URL?) -> Support {
        // Classic, Infdev, Alpha and Beta
        if ["rd-", "c0.", "inf-", "a1.", "b1."].contains(where: minecraft.hasPrefix) { return .builtIn }
        let numbers = minecraft.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard numbers.count >= 2, !numbers.contains(nil) else { return .unavailable("Only for full releases of Minecraft.") }
        let (major, minor, patch) = (numbers[0]!, numbers[1]!, numbers.count > 2 ? numbers[2]! : 0)
        let notYet = Support.unavailable("Geode can’t draw it in Minecraft \(minecraft) yet.")
        if major == 26 { return (1...3).contains(minor) ? .metal : notYet }
        guard major == 1 else { return notYet }
        if minor < 17 { return .builtIn }
        guard (18...21).contains(minor) else { return notYet }
        let ownMetal = minor == 21 && (6...11).contains(patch)
        if minor == 21 && patch > 11 { return notYet }
        guard fabric else {
            return .unavailable("Minecraft \(minecraft) needs Fabric\(ownMetal ? "" : " with Iris") for it. Choose Fabric under Mod loader.")
        }
        if ownMetal { return .metal }
        return instance.map(hasIris) == true ? .iris : .missingIris
    }

    /// An Iris jar in mods, or waiting beside it (it comes back for the versions Iris draws).
    static func hasIris(_ instance: URL) -> Bool {
        ["mods", "mods/crystall-metal-off"].contains { folder in
            let files = (try? FileManager.default.contentsOfDirectory(atPath: instance.appendingPathComponent(folder).path)) ?? []
            return files.contains {
                let name = $0.lowercased()
                return name.hasSuffix(".jar") && (name.hasPrefix("iris-") || name.hasPrefix("iris_") || name == "iris.jar")
            }
        }
    }

    static func support(_ profile: GameProfile) -> Support {
        support(minecraft: profile.version, loader: profile.loader, renderer: profile.options[GeodeRenderer.option] ?? "",
                instance: AppPaths.instance(profile))
    }

    private static func draws(_ profile: GameProfile) -> Support? {
        guard profile.options[option] == "on" else { return nil }
        let support = support(profile)
        return support == .builtIn || support == .iris || support == .metal ? support : nil
    }

    /// The renderer to start with: Automatic becomes Crystall Metal when the shader needs it.
    static func renderer(_ profile: GameProfile) -> String {
        let chosen = profile.options[GeodeRenderer.option] ?? ""
        return chosen.isEmpty && draws(profile) != nil ? GeodeRenderer.metal.rawValue : chosen
    }

    /// The value for Geode's own `crystallShader` profile key.
    static func builtIn(_ profile: GameProfile) -> String {
        draws(profile) == .builtIn ? "on" : ""
    }

    // MARK: The installation's files

    private static func metalConfig(_ instance: URL) -> URL { instance.appendingPathComponent("config/crystall-metal.properties") }
    private static func irisConfig(_ instance: URL) -> URL { instance.appendingPathComponent("config/iris.properties") }
    /// What Blockintouch selected here, so only its own choice is ever undone.
    private static func marker(_ instance: URL) -> URL { instance.appendingPathComponent("config/geode-shader.properties") }

    /// Before Play: selects the pack for whoever draws it, or takes Blockintouch's selection back.
    /// `source` is the pack in the app.
    static func apply(_ profile: GameProfile, source: URL) {
        let instance = AppPaths.instance(profile)
        let support = draws(profile)
        guard support == .iris || support == .metal else { return clear(instance) }
        let iris = support == .iris
        do {
            let packs = AppPaths.ensure(instance.appendingPathComponent("shaderpacks", isDirectory: true))
            _ = AppPaths.ensure(instance.appendingPathComponent("config", isDirectory: true))
            let file = packs.appendingPathComponent(pack)
            let bytes = try Data(contentsOf: source)
            if (try? Data(contentsOf: file)) != bytes { try bytes.write(to: file, options: .atomic) }

            var applied = try Properties(marker(instance))
            // The level's settings only when the level changes: what is set in the game stays
            let level = Level(rawValue: profile.options[levelOption] ?? "") ?? .normal
            let options = packs.appendingPathComponent(pack + ".txt")
            if applied["level"] != level.rawValue || !Files.exists(options) {
                var settings = try Properties(options)
                for (name, value) in level.settings { settings[name] = value }
                try settings.save()
                applied["level"] = level.rawValue
            }

            // Another pack picked in the game since the switch went on is left alone
            let key = iris ? "iris" : "metal"
            var config = try Properties(iris ? irisConfig(instance) : metalConfig(instance))
            let current = config["shaderPack"] ?? ""
            if applied[key] != "on" || current.isEmpty || current == pack {
                config["shaderPack"] = pack
                if iris { config["enableShaders"] = "true" }
                try config.save()
            }
            applied[key] = "on"
            try applied.save()
        } catch {
            Log.error(.engines, "Geode shader couldn't be set up: \(error.localizedDescription)")
        }
    }

    /// The switch is off, or nothing here can draw it: deselects the pack if it is still the chosen one.
    static func clear(_ instance: URL) {
        guard Files.exists(marker(instance)) else { return }
        do {
            for (url, iris) in [(metalConfig(instance), false), (irisConfig(instance), true)] where Files.exists(url) {
                var config = try Properties(url)
                guard config["shaderPack"] == pack else { continue }
                config["shaderPack"] = ""
                if iris { config["enableShaders"] = "false" }
                try config.save()
            }
            try FileManager.default.removeItem(at: marker(instance))
        } catch {
            Log.error(.engines, "Geode shader couldn't be turned off: \(error.localizedDescription)")
        }
    }

    /// A Java .properties file, changed line by line so that everything else in it stays.
    private struct Properties {
        let url: URL
        private var lines: [String] = []

        /// Empty when there is no file; throws when there is one that can't be read.
        init(_ url: URL) throws {
            self.url = url
            guard Files.exists(url) else { return }
            lines = try String(contentsOf: url, encoding: .isoLatin1).split(whereSeparator: \.isNewline).map(String.init)
        }

        private func index(_ key: String) -> Int? {
            lines.lastIndex { line in
                line.prefix { $0 != "=" && $0 != ":" }.trimmingCharacters(in: .whitespaces) == key
            }
        }

        subscript(key: String) -> String? {
            get {
                guard let at = index(key), let split = lines[at].firstIndex(where: { $0 == "=" || $0 == ":" }) else { return nil }
                return lines[at][lines[at].index(after: split)...].trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: "\\", with: "")
            }
            set {
                let line = key + "=" + (newValue ?? "")
                if let at = index(key) { lines[at] = line } else { lines.append(line) }
            }
        }

        func save() throws {
            try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .isoLatin1)
        }
    }
}
