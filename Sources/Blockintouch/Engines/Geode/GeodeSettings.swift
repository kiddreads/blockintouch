import Foundation

/// Geode's own settings file (Documents/Geode/launcher_preferences_v2.plist, sections of keys), so
/// what is chosen here and on Geode's own settings page is the same. While the engine is loaded it
/// keeps the file in memory: changes then go through it.
@MainActor
final class GeodeSettings: ObservableObject {
    static let shared = GeodeSettings()

    private var file: URL { EmbeddedGeode.home.appendingPathComponent("launcher_preferences_v2.plist") }
    private var stored: [String: Any] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
    }

    private func value<T>(_ key: String, _ fallback: T) -> T {
        let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
        return (stored[parts[0]] as? [String: Any])?[parts[1]] as? T ?? fallback
    }

    private func set(_ key: String, _ value: Any) {
        objectWillChange.send()
        if EmbeddedGeode.started {
            EmbeddedGeode.setPreference(key, value)
            return
        }
        // a file that is there but can't be read isn't replaced
        if Files.exists(file) && stored.isEmpty { return }
        let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
        var all = stored
        var section = all[parts[0]] as? [String: Any] ?? [:]
        section[parts[1]] = value
        all[parts[0]] = section // Crystall adds the keys that are missing when it starts
        _ = AppPaths.ensure(EmbeddedGeode.home)
        if let data = try? PropertyListSerialization.data(fromPropertyList: all, format: .xml, options: 0) {
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: What Blockintouch shows

    /// Percent of the screen's pixels the game draws.
    var resolution: Int {
        get { value("video.resolution", NSNumber(value: 100)).intValue }
        set { set("video.resolution", newValue) }
    }
    /// 120 Hz on ProMotion screens.
    var highFrameRate: Bool {
        get { value("video.max_framerate", true) }
        set { set("video.max_framerate", newValue) }
    }
    var performanceHUD: Bool {
        get { value("video.performance_hud", false) }
        set { set("video.performance_hud", newValue) }
    }
    /// Crystall picks Java's memory for the device.
    var automaticMemory: Bool {
        get { value("java.auto_ram", true) }
        set { set("java.auto_ram", newValue) }
    }
    static let memoryStep = 256
    /// In steps of 256 MB.
    var memorySteps: Int {
        get {
            let quarter = Double(ProcessInfo.processInfo.physicalMemory >> 20) / 4
            return max(2, Int((value("java.allocated_memory", NSNumber(value: quarter)).doubleValue / Double(Self.memoryStep)).rounded()))
        }
        set { set("java.allocated_memory", newValue * Self.memoryStep) }
    }
    /// iOS ends an app that takes much more than half of a small device's memory.
    static var mostMemorySteps: Int { max(4, Int(ProcessInfo.processInfo.physicalMemory >> 20) * 6 / 10 / memoryStep) }

    /// Play without JIT with Java's interpreter, where the version allows it.
    var withoutJIT: Bool {
        get { value("debug.jit_method", "stikdebug") == "nojit" }
        set { set("debug.jit_method", newValue ? "nojit" : "stikdebug") }
    }

    /// Without JIT there is only Java 21, which plays 1.17 to 1.21.11.
    static func canPlayWithoutJIT(_ version: String) -> Bool {
        let parts = version.split(separator: ".").map { Int($0) }
        guard parts.count >= 2, parts[0] == 1, let minor = parts[1] else { return false }
        return (17...21).contains(minor)
            && FileManager.default.fileExists(atPath: Bundle.main.bundlePath + "/java_runtimes/java-21-openjdk/lib/zero/libjvm.dylib")
    }
}

/// What draws the game. The value is Crystall's own (Natives/utils.h).
enum GeodeRenderer: String, CaseIterable, Identifiable {
    case automatic = ""
    case metal = "crystall_metal"
    case mobileGlues = "libmobileglues.dylib"
    case angle = "libtinygl4angle.dylib"
    case gl4es = "libgl4es_114.dylib"
    case zink = "libOSMesa.8.dylib"

    static let option = "geodeRenderer"

    /// From 26.3 on, only Crystall Metal can draw the world on iOS: its OpenGL rejects the shaders
    /// 26.3 makes, and the chunks of 26.4 need texel buffers, which it doesn't have.
    static func metalOnly(_ version: String) -> Bool {
        let parts = version.split(separator: ".").prefix(2).map { Int($0.prefix { $0.isNumber }) ?? 0 }
        return parts.count == 2 && (parts[0], parts[1]) >= (26, 3)
    }

    /// What to know about a version before choosing, nil for most.
    static func note(_ version: String) -> String? {
        guard version.hasPrefix("26.") else { return nil }
        if metalOnly(version) {
            return "Minecraft \(version) needs Crystall Metal, so Automatic uses it. With OpenGL the world can’t be drawn and the game may close. "
                + (version.hasPrefix("26.3") ? "Shader packs work with it." : "Shader packs don’t work with 26.4 yet.")
        }
        return "Shader packs work with Crystall Metal in 26.1 to 26.3."
    }

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .metal: "Crystall Metal"
        case .mobileGlues: "MobileGlues"
        case .angle: "ANGLE"
        case .gl4es: "gl4es"
        case .zink: "Zink"
        }
    }
    var detail: String {
        switch self {
        case .automatic: "Picks what suits the version and its mods. Start with this."
        case .metal: "Draws straight with Metal: the fastest. Sodium, Iris and mods that need them wait while it’s on (not on Fabric 1.18 to 1.21.5), and come back with another renderer."
        case .mobileGlues: "OpenGL on top of Metal, for 1.17 to 26.2. The one for Sodium and Iris."
        case .angle: "OpenGL through ANGLE, for 1.17 to 1.21.5."
        case .gl4es: "For old versions, up to 1.16.5."
        case .zink: "Desktop OpenGL through Vulkan. Works with the most mods, slower."
        }
    }
}
