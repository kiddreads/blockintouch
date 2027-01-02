import Foundation

/// Geode: a modified version of Crystall (github.com/Nichtpio1/crystall-ios) inside this app, built by
/// tools/crystall/build.sh into Blockintouch.app/Geode. Crystall's own code downloads, checks and runs
/// the game; BlockintouchGeodeBridge.m gives it the C entry points used here. Crystall is GPL-3.0 with
/// additional terms, combined with Blockintouch (AGPL-3.0) under AGPL-3.0 section 13. Geode isn't the
/// original Crystall and isn't endorsed by its author (Geode/Geode-NOTICE.txt).
///
/// Java starts once per process, and Minecraft quitting ends the app.
@MainActor
enum EmbeddedGeode {
    static var folder: String { Bundle.main.bundlePath + "/Geode" }
    static var dylibPath: String { folder + "/Crystall.dylib" }
    /// This build carries the engine and the Java runtimes it shares with Classic Java.
    static var included: Bool {
        dylibIncluded && !EmbeddedJava.runtimes.isEmpty
    }
    nonisolated static var dylibIncluded: Bool {
        FileManager.default.fileExists(atPath: Bundle.main.bundlePath + "/Geode/Crystall.dylib")
    }
    /// Crystall's version in this build, such as "1.0b147".
    static var coreVersion: String? {
        NSDictionary(contentsOfFile: folder + "/Info.plist")?["CFBundleShortVersionString"] as? String
    }

    /// AME_HOME: settings, touch layouts, controller maps and logs. In Files.
    static var home: URL { AppPaths.documents.appendingPathComponent("Geode", isDirectory: true) }
    static var gameStore: URL { home.appendingPathComponent("instances/default", isDirectory: true) }

    private(set) static var started = false
    /// The game or an installer gave the screen back before Java took over the app.
    static var returned: (() -> Void)?

    // MARK: Bridge

    private typealias NoArgs = @convention(c) () -> Int32
    private typealias SetString = @convention(c) (UnsafePointer<CChar>?) -> Int32
    private typealias RunInstaller = @convention(c) (UnsafePointer<CChar>?, Int32) -> Int32
    private typealias SetPreference = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Int32
    private typealias ReturnFn = @convention(c) (UnsafePointer<CChar>?) -> Void
    private typealias ChooseRenderer = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?
    private typealias OnReturn = @convention(c) (ReturnFn?) -> Int32
    typealias ProgressFn = @convention(c) (UnsafeMutableRawPointer?, Double, UnsafePointer<CChar>?) -> Void
    typealias DoneFn = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?) -> Void
    private typealias Download = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, ProgressFn?, DoneFn?,
                                                 UnsafeMutableRawPointer?) -> Int32

    private struct Bridge {
        let start: SetString
        let onReturn: OnReturn
        let jitEnabled: NoArgs
        let setPreference: SetPreference
        let setAccount: SetString
        let selectProfile: SetString
        let chooseRenderer: ChooseRenderer
        let download: Download
        let launch: NoArgs
        let runInstaller: RunInstaller
        let openPage: SetString
        let openLauncher: NoArgs
        /// main.m calls it when Java's launcher runs main() again.
        let javaMain: UnsafeMutableRawPointer
    }

    private static var bridge: Bridge?

    private static func load() throws -> Bridge {
        if let bridge { return bridge }
        guard included else {
            throw BlockintouchError.message("This build of Blockintouch doesn't include Geode. Update Blockintouch.")
        }
        try JavaPayload.check(.geode)
        // Crystall would set the app's keyboard language to its own settings' one
        UserDefaults.standard.set(true, forKey: "crystall.language.own")
        // RTLD_GLOBAL: LWJGL's Java classes look Crystall's GLFW and SDL functions up in the whole process
        guard let handle = dlopen(dylibPath, RTLD_NOW | RTLD_GLOBAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown"
            Log.error(.engines, "Geode didn't load: \(reason)")
            throw BlockintouchError.message("Geode couldn't be loaded (\(reason)).")
        }
        JavaPayload.claim(.geode)
        func symbol<T>(_ name: String, _: T.Type) throws -> T {
            guard let pointer = dlsym(handle, name) else {
                throw BlockintouchError.message("This build's Geode is incomplete (\(name)). Update Blockintouch.")
            }
            return unsafeBitCast(pointer, to: T.self)
        }
        let loaded = Bridge(start: try symbol("bit_cry_start", SetString.self),
                            onReturn: try symbol("bit_cry_on_return", OnReturn.self),
                            jitEnabled: try symbol("bit_cry_jit_enabled", NoArgs.self),
                            setPreference: try symbol("bit_cry_set_pref", SetPreference.self),
                            setAccount: try symbol("bit_cry_set_account", SetString.self),
                            selectProfile: try symbol("bit_cry_select_profile", SetString.self),
                            chooseRenderer: try symbol("bit_cry_choose_renderer", ChooseRenderer.self),
                            download: try symbol("bit_cry_download", Download.self),
                            launch: try symbol("bit_cry_launch", NoArgs.self),
                            runInstaller: try symbol("bit_cry_run_installer", RunInstaller.self),
                            openPage: try symbol("bit_cry_open_page", SetString.self),
                            openLauncher: try symbol("bit_cry_open_launcher", NoArgs.self),
                            javaMain: try symbol("bit_cry_java_main", UnsafeMutableRawPointer.self))
        bridge = loaded
        return loaded
    }

    /// Loads Crystall's core and runs its start-up. Once per process.
    static func start() throws {
        guard !started else { return }
        let bridge = try load()
        shareGameFiles()
        let status = home.path.withCString { bridge.start($0) }
        guard status == 0 else { throw BlockintouchError.message("Geode couldn't start (\(status)).") }
        _ = bridge.onReturn { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { EmbeddedGeode.returned?() } }
        }
        started = true
    }

    /// Mojang's files are the same for both Java engines: Geode's folders for them point at Classic
    /// Java's, so nothing is downloaded or kept twice. Folders Geode already has stay as they are.
    private static func shareGameFiles() {
        let manager = FileManager.default
        _ = AppPaths.ensure(gameStore)
        for name in ["assets", "libraries", "versions"] {
            _ = AppPaths.ensure(EmbeddedJava.gameStore.appendingPathComponent(name, isDirectory: true))
            let link = gameStore.appendingPathComponent(name)
            // attributesOfItem doesn't follow links, so an existing link counts as there
            if (try? manager.attributesOfItem(atPath: link.path)) != nil { continue }
            do {
                // relative: the container's path changes between installs
                try manager.createSymbolicLink(atPath: link.path, withDestinationPath: "../../../Java/instances/default/" + name)
            } catch {
                Log.notice(.engines, "Geode keeps its own \(name): \(error.localizedDescription)")
            }
        }
    }

    static var jitEnabled: Bool {
        if started, let bridge { return bridge.jitEnabled() != 0 }
        return DeviceCapabilities.jitEnabled
    }

    // MARK: Settings, account, installation

    static func setPreference(_ key: String, _ value: Any) {
        guard let bridge, let json = text(["value": value]) else { return }
        let status = key.withCString { key in json.withCString { bridge.setPreference(key, $0) } }
        if status != 0 { Log.error(.engines, "Geode didn't take the setting \(key) (\(status))") }
    }

    /// Crystall plays only with a Microsoft account that owns Minecraft. Blockintouch hands over the
    /// one it is signed in with, and nothing that isn't one.
    static func setAccount(_ account: MinecraftAccount, session: GameSession) throws {
        guard !account.isOffline, account.ownsJava else {
            throw BlockintouchError.message("Geode plays only with a Microsoft account that owns Minecraft: Java Edition. Choose one in Accounts.")
        }
        guard let gamertag = account.gamertag, !gamertag.isEmpty, let xuid = session.xuid ?? account.xuid, !xuid.isEmpty else {
            throw BlockintouchError.message("Your Xbox name is missing from this sign-in. Sign in again in Accounts, then press Play.")
        }
        let bridge = try load()
        let json = text([
            "username": session.name,
            "profileId": dashed(session.uuid),
            "accessToken": session.access_token,
            "xboxGamertag": gamertag,
            "xuid": xuid,
            // Minecraft's tokens last 24 hours; Blockintouch renews them before every start
            "expiresAt": Int(Date().timeIntervalSince1970) + 23 * 3600,
            "profilePicURL": "https://mc-heads.net/head/\(dashed(session.uuid))/120",
        ]) ?? ""
        let status = json.withCString { bridge.setAccount($0) }
        guard status == 0 else { throw BlockintouchError.message("Geode couldn't use this account (\(status)).") }
    }

    /// "on": Crystall's own mod (menus, servers, zoom; Fabric and Quilt for 1.21.11).
    static let modOption = "geodeMod"
    /// "on": Crystall's built-in shader for old versions drawn with Metal.
    static let shaderOption = "geodeShader"

    /// The Crystall profile Blockintouch plays through: one per installation. Its game folder is the
    /// installation's own (Documents/Instances/<id>), the same one Classic Java and the content pages
    /// use, so worlds, mods and packs are there whichever engine plays it.
    static func select(_ profile: GameProfile, versionID: String) throws {
        let bridge = try load()
        let instance = AppPaths.ensure(AppPaths.instance(profile))
        let json = text([
            "name": "Blockintouch \(profile.id.uuidString)",
            "lastVersionId": versionID,
            "gameDir": "../../../" + instance.pathComponents.suffix(2).joined(separator: "/"), // from gameStore
            "renderer": profile.options[GeodeRenderer.option] ?? "",
            "javaArgs": profile.options["javaArgs"] ?? "",
            "crystallMod": profile.options[modOption] ?? "",
            "crystallShader": profile.options[shaderOption] ?? "",
        ]) ?? ""
        let status = json.withCString { bridge.selectProfile($0) }
        guard status == 0 else { throw BlockintouchError.message("Geode couldn't use this installation (\(status)).") }
    }

    /// For the selected installation: makes sure Minecraft 26.4 and later get Crystall Metal, and names
    /// the mods Crystall will move to mods/crystall-metal-off for it (Sodium, Iris and what needs them).
    static func chooseRenderer(minecraft: String, loader: String?) throws -> [String] {
        let bridge = try load()
        let json = minecraft.withCString { version in (loader ?? "").withCString { bridge.chooseRenderer(version, $0) } }
        guard let json else { return [] }
        defer { free(json) }
        return (try? JSONDecoder().decode([String].self, from: Data(String(cString: json).utf8))) ?? []
    }

    /// Mods waiting in an installation while Crystall Metal draws.
    static func waitingMods(_ profile: GameProfile) -> [String] {
        let folder = AppPaths.instance(profile).appendingPathComponent("mods/crystall-metal-off", isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".jar") }.sorted()
    }

    private static func text(_ object: [String: Any]) -> String? {
        (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func dashed(_ uuid: String) -> String {
        let plain = Array(uuid.replacingOccurrences(of: "-", with: "").lowercased())
        guard plain.count == 32 else { return uuid }
        return [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(plain[$0]) }.joined(separator: "-")
    }

    // MARK: Play

    fileprivate final class DownloadBox {
        let progress: @Sendable (Double, String) -> Void
        var continuation: CheckedContinuation<Void, Error>?
        init(_ progress: @escaping @Sendable (Double, String) -> Void) { self.progress = progress }
    }

    /// Crystall's downloader: checks every file, fetches what is missing and reads the version.
    static func download(versionID: String, manifest: Data?, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        let bridge = try load()
        let box = DownloadBox(progress)
        let context = Unmanaged.passRetained(box)
        let (onProgress, onDone) = downloadCallbacks()
        let list = manifest.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            box.continuation = continuation
            let status = versionID.withCString { version in
                list.withCString { bridge.download(version, $0, onProgress, onDone, context.toOpaque()) }
            }
            if status != 0 {
                context.release()
                box.continuation = nil
                continuation.resume(throwing: BlockintouchError.message("A download is already running (\(status))."))
            }
        }
    }

    /// Crystall takes the screen, picks Java, memory and renderer, and starts the game.
    static func launch() throws {
        try check(try load().launch(), "The game couldn't start")
    }

    /// Runs a Forge or NeoForge installer on at least Java `java`. Blockintouch closes when it is done.
    static func runInstaller(_ jar: URL, java: Int) throws {
        let bridge = try load()
        try check(jar.path.withCString { bridge.runInstaller($0, Int32(java)) }, "The installer couldn't start")
    }

    // MARK: Crystall's own screens

    enum Page: String { case settings, controls, controller }

    static func open(_ page: Page) throws {
        try start()
        let bridge = try load()
        try check(page.rawValue.withCString { bridge.openPage($0) }, "That page couldn't open")
    }

    /// Crystall's whole launcher, for what has no page here. A button in it comes back.
    static func openLauncher() throws {
        try start()
        try check(try load().openLauncher(), "Geode's launcher couldn't open")
    }

    private static func check(_ status: Int32, _ problem: String) throws {
        if status == 0 { return }
        throw BlockintouchError.message(status == 5
            ? "Java has already run since Blockintouch was opened. Close Blockintouch in the app switcher, open it again and press Play."
            : "\(problem) (\(status)).")
    }
}

/// The download's C callbacks, made outside the main actor (C function pointers carry no isolation).
private func downloadCallbacks() -> (EmbeddedGeode.ProgressFn, EmbeddedGeode.DoneFn) {
    let onProgress: EmbeddedGeode.ProgressFn = { context, fraction, text in
        guard let context else { return }
        let box = Unmanaged<EmbeddedGeode.DownloadBox>.fromOpaque(context).takeUnretainedValue()
        box.progress(fraction, text.map { String(cString: $0) } ?? "")
    }
    let onDone: EmbeddedGeode.DoneFn = { context, ok, message in
        guard let context else { return }
        let box = Unmanaged<EmbeddedGeode.DownloadBox>.fromOpaque(context).takeRetainedValue()
        if ok != 0 {
            box.continuation?.resume()
        } else {
            let text = message.map { String(cString: $0) } ?? "Downloading the game failed."
            Log.error(.downloads, "Geode: \(text)")
            box.continuation?.resume(throwing: BlockintouchError.message(text))
        }
        box.continuation = nil
    }
    return (onProgress, onDone)
}
