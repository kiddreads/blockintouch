// What a failed run's log or crash report says, in plain words, with what to do about it.
// Pure text in, answer out. The patterns are the messages of Java, Fabric, Quilt, Forge, NeoForge
// and Minecraft; the order matters, causes before their symptoms.

import Foundation

struct CrashDiagnosis: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case wrongVersion, missingMod, oldMod, duplicate, conflict, memory, memoryTooHigh, java, renderer
        case mixin, modFailed, damagedFile, diskFull, nativeLibrary, world, crash
    }

    var kind: Kind
    var title: String
    var message: String
    var advice: String
    /// Mod ids that turning off may help with.
    var turnOff: [String] = []
}

enum CrashAnalyzer {
    /// Parts of the game itself: switching them off is no answer.
    private static let game: Set<String> = ["minecraft", "java", "fabricloader", "fabric-loader", "quilt_loader",
                                            "forge", "neoforge", "mixinextras"]
    private static let most = 3 << 20

    private struct Need {
        var mod: String
        var modName: String
        var on: String
        var onName: String
        var present: String?
        var missing: Bool
    }

    /// `log` is what the game printed, `report` Minecraft's crash report. Nil when neither names a
    /// cause we know and there is no report.
    static func diagnose(log: String, report: String?, engine: EngineKind) -> CrashDiagnosis? {
        let report = report.map { String($0.prefix(most)) }
        var text = String(log.suffix(most))
        if let report { text += "\n" + report }
        // NeoForge colours its messages
        text = text.replacingOccurrences(of: "§.", with: "", options: .regularExpression)

        let ending = report ?? lastReport(in: text)
        let checks: [() -> CrashDiagnosis?] = [
            { dependencies(text) },
            { duplicate(text) },
            { conflict(text) },
            { files(text) },
            { memory(text, engine) },
            { java(text) },
            { wrongLoader(text) },
            { brokenMod(text) },
            { renderer(text, engine) },
            { lateCauses(ending ?? "") },
            { generic(ending) },
        ]
        for check in checks {
            if let diagnosis = check() { return diagnosis }
        }
        return nil
    }

    // MARK: Mods that need something else

    private static func needs(_ text: String) -> [Need] {
        var needs: [Need] = []
        // Fabric and Quilt: "Mod 'Mod Menu' (modmenu) 17.0.0 requires version 0.140 or later of mod
        // 'Fabric API' (fabric-api), which is missing!"
        for g in matches(#"Mod '([^'\n]+)' \(([\w-]+)\) \S+ (?:requires|depends on) [^\n]*? of (?:mod )?(?:'([^'\n]*)' \()?([\w-]+)\)?, (which is missing|but only the wrong versions? (?:is|are) present)(?:: ([^\n!]+))?"#, in: text) {
            needs.append(Need(mod: g[1], modName: g[0], on: g[3], onName: g[2].isEmpty ? g[3] : g[2],
                              present: g[5].isEmpty ? nil : g[5], missing: g[4].hasPrefix("which")))
        }
        // Forge and NeoForge: "Mod ID: 'geckolib', Requested by: 'x', Expected range: '[4,)',
        // Actual version: '[MISSING]'"
        for g in matches(#"Mod ID: '([\w-]+)', Requested by: '([\w-]+)', Expected range: '[^'\n]*', Actual version: '([^'\n]*)'"#, in: text) {
            needs.append(Need(mod: g[1], modName: g[1], on: g[0], onName: g[0],
                              present: g[2] == "[MISSING]" ? nil : g[2], missing: g[2] == "[MISSING]"))
        }
        // NeoForge: "Mod x requires y 1.2 or above" then "Currently, y is not installed"
        for g in matches(#"Mod ([\w-]+) requires ([\w-]+) [^\n]*\n\s*(?:[^\n]*?\s)?Currently, [\w-]+ is ([^\n]+)"#, in: text) {
            let missing = g[2].contains("not installed")
            needs.append(Need(mod: g[0], modName: g[0], on: g[1], onName: g[1],
                              present: missing ? nil : g[2].trimmingCharacters(in: .whitespaces), missing: missing))
        }
        // Forge before 1.13
        for g in matches(#"MissingModsException: Mod ([\w-]+) \(([^)\n]*)\) requires \[([\w-]+)"#, in: text) {
            needs.append(Need(mod: g[0], modName: g[1], on: g[2], onName: g[2], present: nil, missing: true))
        }
        return needs
    }

    private static func dependencies(_ text: String) -> CrashDiagnosis? {
        let all = needs(text)
        if all.isEmpty { return nil }

        let wrong = all.filter { $0.on == "minecraft" }
        if !wrong.isEmpty {
            let names = unique(wrong.map(\.modName))
            let running = wrong.compactMap(\.present).first
            return CrashDiagnosis(
                kind: .wrongVersion,
                title: "A mod is for another Minecraft version",
                message: list(names) + (names.count == 1 ? " wasn’t" : " weren’t") + " made for "
                    + (running.map { "Minecraft " + $0 } ?? "this Minecraft version") + ".",
                advice: "Get the version of the mod made for " + (running ?? "this Minecraft") + ", or turn it off.",
                turnOff: unique(wrong.map(\.mod)))
        }
        if let old = all.first(where: { $0.on == "java" }) {
            return CrashDiagnosis(
                kind: .java, title: "A mod needs a newer Java",
                message: old.modName + " needs a newer Java than this Minecraft version runs on.",
                advice: "Get the mod’s version for this Minecraft, or turn it off.", turnOff: [old.mod])
        }
        // the loader itself is not something to add as a mod
        let loaders: Set<String> = ["fabricloader", "fabric-loader", "quilt_loader", "forge", "neoforge"]
        if let need = all.first(where: { loaders.contains($0.on) }) {
            return CrashDiagnosis(
                kind: .oldMod, title: "A mod needs another loader version",
                message: need.modName + " needs another version of the mod loader.",
                advice: "Choose another loader version in this installation’s settings, or turn the mod off.",
                turnOff: [need.mod])
        }
        let missing = all.filter(\.missing)
        let chosen = missing.isEmpty ? all : missing
        let wanted = unique(chosen.map(\.onName))
        let users = unique(chosen.map(\.modName))
        if !missing.isEmpty {
            return CrashDiagnosis(
                kind: .missingMod, title: "A mod is missing",
                message: list(users) + (users.count == 1 ? " needs " : " need ") + list(wanted)
                    + ", which " + (wanted.count == 1 ? "isn’t" : "aren’t") + " installed.",
                advice: "Add " + list(wanted) + " for this Minecraft version, or turn off " + list(users) + ".",
                turnOff: unique(chosen.map(\.mod)))
        }
        return CrashDiagnosis(
            kind: .oldMod, title: "Two mods don’t match",
            message: list(users) + (users.count == 1 ? " needs" : " need") + " another version of " + list(wanted) + ".",
            advice: "Update " + list(wanted) + " and " + list(users) + " to versions for this Minecraft, or turn one off.",
            turnOff: unique(chosen.map(\.mod)))
    }

    private static func duplicate(_ text: String) -> CrashDiagnosis? {
        let named = matches(#"Mod ID: '([\w-]+)' from mod files: [^\n]+"#, in: text).map { $0[0] }
            + matches(#"Mod ([\w-]+) is present in multiple files"#, in: text).map { $0[0] }
            + matches(#"[Dd]uplicate (?:versions of )?mods? (?:ID )?'([\w-]+)'"#, in: text).map { $0[0] }
        let mods = unique(named)
        guard !mods.isEmpty || text.range(of: #"(?i)found duplicate mods|DuplicateModsFoundException|duplicate mods found"#,
                                          options: .regularExpression) != nil else { return nil }
        return CrashDiagnosis(
            kind: .duplicate, title: "A mod is there twice",
            message: mods.isEmpty ? "The mods folder holds two copies of the same mod."
                : "The mods folder holds two copies of " + list(mods) + ".",
            advice: "Remove the older copy on Mods, or in Files.")
    }

    private static func conflict(_ text: String) -> CrashDiagnosis? {
        guard let g = matches(#"Mod '([^'\n]+)' \(([\w-]+)\) \S+ (?:is incompatible with|breaks|conflicts with) [^\n]*? of (?:mod )?'([^'\n]*)' \(([\w-]+)\)"#, in: text).first else { return nil }
        return CrashDiagnosis(
            kind: .conflict, title: "Two mods don’t work together",
            message: g[0] + " can’t run with " + g[2] + ".",
            advice: "Turn one of them off.", turnOff: game.contains(g[1]) ? [] : [g[1]])
    }

    // MARK: The device and its files

    private static func files(_ text: String) -> CrashDiagnosis? {
        if text.contains("No space left on device") {
            return CrashDiagnosis(kind: .diskFull, title: "No free space",
                                  message: "The device ran out of storage while Minecraft was running.",
                                  advice: "Free some space (Settings → Storage shows what Blockintouch uses), then play again.")
        }
        if let g = matches(#"(?:ZipException|ZipError|Error opening|Invalid or corrupt|Error analyzing|zip END header)[^\n]*?([^/\\\n:'" ]+\.jar)"#, in: text).first {
            return CrashDiagnosis(kind: .damagedFile, title: "A file is damaged",
                                  message: g[0] + " couldn’t be opened.",
                                  advice: "Delete it and add it again. If it is part of the game, press Play again to re-download it.")
        }
        return nil
    }

    private static func memory(_ text: String, _ engine: EngineKind) -> CrashDiagnosis? {
        if found(#"There is insufficient memory for the Java Runtime|Could not reserve enough space|OutOfMemoryError: unable to create (?:new )?native thread"#, in: text) {
            return CrashDiagnosis(kind: .memoryTooHigh, title: "Java asked for too much memory",
                                  message: "iOS didn’t give Java the memory it wanted.",
                                  advice: engine == .geode ? "In Geode settings, set memory to Automatic or lower it."
                                      : "Close other apps and restart the device, then play again.")
        }
        if found(#"java\.lang\.OutOfMemoryError|Out of memory!"#, in: text) {
            return CrashDiagnosis(kind: .memory, title: "Out of memory",
                                  message: "Minecraft needed more memory than it had.",
                                  advice: "Lower the render distance, use fewer mods or a smaller resource pack"
                                      + (engine == .geode ? ", or give Java more memory in Geode settings." : "."))
        }
        return nil
    }

    private static func java(_ text: String) -> CrashDiagnosis? {
        guard let g = matches(#"UnsupportedClassVersionError: (\S+) has been compiled by a more recent version of the Java Runtime \(class file version (\d+)"#, in: text).first,
              let version = Int(g[1]) else { return nil }
        return CrashDiagnosis(kind: .java, title: "Wrong Java version",
                              message: "Something here needs Java \(version - 44), newer than this Minecraft version runs on.",
                              advice: "Use mods made for this Minecraft version. Minecraft 1.20.5 and newer runs on Java 21.")
    }

    private static func wrongLoader(_ text: String) -> CrashDiagnosis? {
        guard let g = matches(#"([^/\\\n:'" ]+\.jar)[^\n]*(?:is a Fabric mod and cannot be loaded|is for Fabric|is not a valid mod file)"#, in: text).first,
              found(#"(?i)fabric"#, in: text) else { return nil }
        return CrashDiagnosis(kind: .modFailed, title: "A mod is for another loader",
                              message: g[0] + " isn’t made for this installation’s mod loader.",
                              advice: "Get the version for this loader, or remove it.")
    }

    // MARK: One mod that fails

    private static func brokenMod(_ text: String) -> CrashDiagnosis? {
        var mixin = false
        var mod = matches(#"Could not execute entrypoint stage '[^'\n]*' due to errors, provided by '([\w-]+)'"#, in: text).last?[0]
            ?? matches(#"Failed to create mod instance\. ModID: ([\w-]+)"#, in: text).last?[0]
            ?? matches(#"\(([\w-]+)\) (?:has failed to load correctly|encountered an error)"#, in: text).last?[0]
        if mod == nil {
            mod = matches(#"Mixin apply for mod ([\w-]+) failed"#, in: text).last?[0]
                ?? matches(#"(?m)^(?=[^\n]*(?:InvalidInjectionException|InjectionError|MixinApplyError|MixinTransformerError|InvalidMixinException|Critical injection failure))[^\n]*\.json:[^\n]*? from mod ([\w-]+)"#, in: text).last?[0]
            mixin = mod != nil
        }
        guard let mod, !game.contains(mod) else { return nil }
        return CrashDiagnosis(
            kind: mixin ? .mixin : .modFailed, title: "A mod stopped the game",
            message: mixin ? "The mod “\(mod)” couldn’t make its changes to Minecraft (a mixin failed)."
                : "The mod “\(mod)” failed while starting.",
            advice: "Update it to a version for this Minecraft, or turn it off.", turnOff: [mod])
    }

    private static func renderer(_ text: String, _ engine: EngineKind) -> CrashDiagnosis? {
        guard found(#"GLFW error (?:65542|65543)|Failed to create (?:the )?window|Pixel format not accelerated|Failed to load render pipeline|Couldn't compile (?:vertex|fragment|pipeline)|Failed to initialize (?:the )?(?:graphics|renderer|render backend)|OpenGL [34]\.\d (?:is )?(?:not supported|required)|UnsupportedBackendException"#, in: text) else { return nil }
        return CrashDiagnosis(
            kind: .renderer, title: "The graphics renderer couldn’t draw",
            message: "The renderer can’t draw this Minecraft version on this device.",
            advice: engine == .geode ? "In this installation’s settings, set the renderer to Automatic (Metal)."
                : "Play this version with Geode, which draws it with Metal. Classic Java can’t draw Minecraft 26.")
    }

    /// Only in the report of what ended the game: many mods try such a thing and go on without it.
    private static func lateCauses(_ report: String) -> CrashDiagnosis? {
        if found(#"UnsatisfiedLinkError: [^\n]*(?:\.so|\.dylib|\.dll|incompatible platform|java\.library\.path)"#, in: report) {
            return CrashDiagnosis(kind: .nativeLibrary, title: "A mod can’t run on this device",
                                  message: "A mod uses code made for computers.",
                                  advice: "Turn off the mod you added last, then try again.")
        }
        if found(#"Exception reading [^\n]*level\.dat"#, in: report) {
            return CrashDiagnosis(kind: .world, title: "A world is damaged",
                                  message: "Minecraft couldn’t read a world’s level.dat.",
                                  advice: "Restore a backup of it in Worlds.")
        }
        return nil
    }

    private static func lastReport(in text: String) -> String? {
        text.range(of: "---- Minecraft Crash Report ----", options: .backwards).map { String(text[$0.lowerBound...]) }
    }

    private static func generic(_ report: String?) -> CrashDiagnosis? {
        guard let report else { return nil }
        let doing = matches(#"(?m)^Description: ([^\n]+)"#, in: report).first?[0]
        let error = matches(#"(?m)^((?:[\w$]+\.)+[\w$]*(?:Exception|Error)[^\n]*)"#, in: report).first?[0]
        let suspect = matches(#"Suspected Mods?: ([^\n]+)"#, in: report).first?[0]
        var message = doing.map { "It crashed while: " + $0 + "." } ?? "Minecraft wrote a crash report."
        if let error { message += "\n" + String(error.prefix(200)) }
        if let suspect, !suspect.lowercased().hasPrefix("none") { message += "\nThe report suspects: " + String(suspect.prefix(120)) }
        return CrashDiagnosis(kind: .crash, title: "Minecraft crashed", message: message,
                              advice: "If it began after adding a mod or pack, turn that off. Share the log if you ask for help.")
    }

    // MARK: Helpers

    private static func found(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Every match's groups ("" for one that didn't take part).
    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let whole = NSRange(text.startIndex..., in: text)
        return expression.matches(in: text, range: whole).prefix(50).map { match in
            (1..<max(match.numberOfRanges, 1)).map { i in
                Range(match.range(at: i), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }

    private static func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func list(_ items: [String]) -> String {
        let shown = Array(items.prefix(3))
        if items.count > 3 { return shown.joined(separator: ", ") + " and others" }
        guard shown.count > 1, let last = shown.last else { return shown.first ?? "" }
        return shown.dropLast().joined(separator: ", ") + " and " + last
    }
}
