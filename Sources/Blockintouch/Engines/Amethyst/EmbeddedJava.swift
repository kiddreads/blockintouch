import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Amethyst's launcher core, JVM, LWJGL, renderers and input, built into this app
/// (tools/amethyst/build.sh, the `amethyst` job in build.yml). Its code is the dylib
/// `AngelAuraAmethyst` at the root of the app bundle; `BlockintouchBridge.m` gives it C entry
/// points, loaded here with dlopen. Amethyst is GPL-3.0, combined with Blockintouch (AGPL-3.0)
/// under AGPL-3.0 section 13; its notices ship as Amethyst-LICENSE.txt / Amethyst-NOTICE.txt.
///
/// The JVM starts once per process and Minecraft quitting ends the app (as in Amethyst).
@MainActor
enum EmbeddedJava {
    /// Off until the embedded engine has been tested on an iPad; the classic engine then still
    /// hands off to the Amethyst app.
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "classicJava.embedded") }
        set { UserDefaults.standard.set(newValue, forKey: "classicJava.embedded") }
    }

    static var dylibPath: String { Bundle.main.bundlePath + "/AngelAuraAmethyst" }
    /// This build carries the payload (the dylib and at least one Java runtime).
    static var included: Bool {
        FileManager.default.fileExists(atPath: dylibPath) && !runtimes.isEmpty
    }
    /// Embedded engine in use: included and switched on.
    static var active: Bool { included && enabled }

    /// Bundled Java majors (java_runtimes/java-N-openjdk).
    static var runtimes: [Int] {
        let dir = Bundle.main.bundlePath + "/java_runtimes"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.compactMap { name in
            guard name.hasPrefix("java-"), name.hasSuffix("-openjdk") else { return nil }
            return Int(name.dropFirst(5).dropLast(8))
        }.sorted()
    }

    /// AME_HOME: Amethyst's folder (accounts, controls, preferences, logs, the shared game
    /// store `instances/default` with versions/, libraries/, assets/). In Files, so players can
    /// read latestlog.txt and edit controls.
    static var home: URL { AppPaths.documents.appendingPathComponent("Java", isDirectory: true) }
    static var gameStore: URL { home.appendingPathComponent("instances/default", isDirectory: true) }

    // MARK: Bridge

    private typealias Start = @convention(c) (UnsafePointer<CChar>?) -> Int32
    private typealias NoArgs = @convention(c) () -> Int32
    private typealias SetString = @convention(c) (UnsafePointer<CChar>?) -> Int32
    private typealias SelectProfile = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?,
                                                      UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Int32
    private typealias RunInstaller = @convention(c) (UnsafePointer<CChar>?, Int32) -> Int32
    typealias ProgressFn = @convention(c) (UnsafeMutableRawPointer?, Double, UnsafePointer<CChar>?) -> Void
    typealias DoneFn = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?) -> Void
    private typealias Download = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, ProgressFn?, DoneFn?,
                                                 UnsafeMutableRawPointer?) -> Int32

    private struct Bridge {
        let start: Start
        let jitEnabled: NoArgs
        let needsScript: NoArgs
        let setAccount: SetString
        let selectProfile: SelectProfile
        let download: Download
        let launch: NoArgs
        let runInstaller: RunInstaller
        let openLauncher: NoArgs
        /// main.m calls it when Java's launcher runs main() again; checked here so a build
        /// without it says so instead of ending the app.
        let javaMain: UnsafeMutableRawPointer
    }

    private static var bridge: Bridge?

    private static func load() throws -> Bridge {
        if let bridge { return bridge }
        guard included else {
            throw BlockintouchError.message("This build of Blockintouch doesn't include Java. Update Blockintouch.")
        }
        try JavaPayload.check(.amethyst)
        guard let handle = dlopen(dylibPath, RTLD_NOW | RTLD_GLOBAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown"
            Log.error(.engines, "Amethyst core didn't load: \(reason)")
            throw BlockintouchError.message("Java couldn't be loaded (\(reason)).")
        }
        JavaPayload.claim(.amethyst)
        func symbol<T>(_ name: String, _: T.Type) throws -> T {
            guard let pointer = dlsym(handle, name) else {
                throw BlockintouchError.message("This build's Java is incomplete (\(name)). Update Blockintouch.")
            }
            return unsafeBitCast(pointer, to: T.self)
        }
        let loaded = Bridge(start: try symbol("bit_ame_start", Start.self),
                            jitEnabled: try symbol("bit_ame_jit_enabled", NoArgs.self),
                            needsScript: try symbol("bit_ame_needs_jit_script", NoArgs.self),
                            setAccount: try symbol("bit_ame_set_account", SetString.self),
                            selectProfile: try symbol("bit_ame_select_profile", SelectProfile.self),
                            download: try symbol("bit_ame_download", Download.self),
                            launch: try symbol("bit_ame_launch", NoArgs.self),
                            runInstaller: try symbol("bit_ame_run_installer", RunInstaller.self),
                            openLauncher: try symbol("bit_ame_open_launcher", NoArgs.self),
                            javaMain: try symbol("bit_ame_java_main", UnsafeMutableRawPointer.self))
        bridge = loaded
        return loaded
    }

    /// Loads Amethyst's core and runs its start-up (folders, preferences, hooks). Once per process.
    @discardableResult
    static func start() throws -> Bool {
        let bridge = try load()
        let status = home.path.withCString { bridge.start($0) }
        guard status == 0 else { throw BlockintouchError.message("Java couldn't start (\(status)).") }
        return true
    }

    // MARK: JIT

    /// JIT is on when the process is being debugged (StikDebug, SideStore, a jailbreak).
    static var jitEnabled: Bool {
        if let bridge { return bridge.jitEnabled() != 0 }
        return DeviceCapabilities.jitEnabled
    }

    /// iOS 26+ on chips with TXM: StikDebug must run Amethyst's Universal JIT script.
    static var needsJITScript: Bool {
        guard let bridge = try? load() else { return false }
        return bridge.needsScript() != 0
    }

    static var jitScriptURL: URL { Bundle.main.bundleURL.appendingPathComponent("UniversalJIT26.js") }

    /// Copies the Universal JIT script to Documents/Java for StikDebug's "Assign Script".
    static func exportJITScript() {
        let target = home.appendingPathComponent("UniversalJIT26.js")
        _ = AppPaths.ensure(home)
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.copyItem(at: jitScriptURL, to: target)
    }

    // MARK: Launch

    struct Account: Encodable {
        var username: String
        var profileId: String
        var accessToken: String
        var xboxGamertag: String?
        var expiresAt: Int = 0
    }

    static func setAccount(_ session: GameSession) throws {
        let bridge = try load()
        let account = Account(username: session.name, profileId: dashed(session.uuid),
                              accessToken: session.isOffline ? "0" : session.access_token,
                              xboxGamertag: session.name)
        let json = String(decoding: try JSONEncoder().encode(account), as: UTF8.self)
        let status = json.withCString { bridge.setAccount($0) }
        guard status == 0 else { throw BlockintouchError.message("Java couldn't use this account (\(status)).") }
    }

    /// The Amethyst profile Blockintouch launches through: one per installation, its game folder
    /// the installation's own (Documents/Instances/<id>), so mods, saves and packs added in
    /// Blockintouch are the game's.
    static func select(_ profile: GameProfile, versionID: String) throws {
        let bridge = try load()
        let instance = AppPaths.ensure(AppPaths.instance(profile))
        // relative to AME_HOME/instances/default
        let gameDir = "../../../" + instance.pathComponents.suffix(2).joined(separator: "/")
        let renderer = profile.options["renderer"] ?? ""
        let javaArgs = profile.options["javaArgs"] ?? ""
        let status = "Blockintouch \(profile.id.uuidString)".withCString { name in
            versionID.withCString { version in
                gameDir.withCString { dir in
                    renderer.withCString { r in javaArgs.withCString { a in bridge.selectProfile(name, version, dir, r, a) } }
                }
            }
        }
        guard status == 0 else { throw BlockintouchError.message("Java couldn't use this installation (\(status)).") }
    }

    fileprivate final class DownloadBox {
        let progress: @Sendable (Double, String) -> Void
        var continuation: CheckedContinuation<Void, Error>?
        init(_ progress: @escaping @Sendable (Double, String) -> Void) { self.progress = progress }
    }

    /// Amethyst's downloader pass (checks every file against Mojang's SHA-1s, fetches what is
    /// still missing, reads the version for launch). ClassicDownloader has fetched the files.
    static func download(versionID: String, manifest: Data?, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        let bridge = try load()
        let box = DownloadBox(progress)
        let context = Unmanaged.passRetained(box)
        let (onProgress, onDone) = downloadCallbacks()
        let manifestText = manifest.map { String(decoding: $0, as: UTF8.self) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            box.continuation = continuation
            let status = versionID.withCString { version in
                if let manifestText {
                    return manifestText.withCString { bridge.download(version, $0, onProgress, onDone, context.toOpaque()) }
                }
                return bridge.download(version, nil, onProgress, onDone, context.toOpaque())
            }
            if status != 0 {
                context.release()
                box.continuation = nil
                continuation.resume(throwing: BlockintouchError.message("A download is already running (\(status))."))
            }
        }
    }

    /// Hands the window to Amethyst's game view, which starts the JVM.
    static func launch() throws {
        let status = try load().launch()
        guard status == 0 else { throw BlockintouchError.message("The game couldn't start (\(status)).") }
    }

    /// Runs a Forge or NeoForge installer in Amethyst's Java window, on at least Java `java`.
    /// Blockintouch closes when it is done.
    static func runInstaller(_ jar: URL, java: Int) throws {
        let bridge = try load()
        let status = jar.path.withCString { bridge.runInstaller($0, Int32(java)) }
        if status == 0 { return }
        throw BlockintouchError.message(status == 5
            ? "Java has already run since Blockintouch was opened. Close Blockintouch in the app switcher, open it again and press Play."
            : "The installer couldn't start (\(status)).")
    }

    /// Amethyst's own launcher UI (Modrinth modpacks, controls editor...).
    static func openLauncher() throws {
        try start()
        // games started from there play the same controls
        JavaTouch.prepare(engine: "Classic Java", home: home, instance: nil)
        let status = try load().openLauncher()
        guard status == 0 else { throw BlockintouchError.message("Amethyst's launcher couldn't open (\(status)).") }
    }

    private static func dashed(_ uuid: String) -> String {
        let plain = uuid.replacingOccurrences(of: "-", with: "").lowercased()
        guard plain.count == 32 else { return uuid }
        let c = Array(plain)
        return [String(c[0..<8]), String(c[8..<12]), String(c[12..<16]), String(c[16..<20]), String(c[20..<32])].joined(separator: "-")
    }
}

/// The download's C callbacks, made outside the main actor (C function pointers carry no isolation).
private func downloadCallbacks() -> (EmbeddedJava.ProgressFn, EmbeddedJava.DoneFn) {
    let onProgress: EmbeddedJava.ProgressFn = { context, fraction, text in
        guard let context else { return }
        let box = Unmanaged<EmbeddedJava.DownloadBox>.fromOpaque(context).takeUnretainedValue()
        box.progress(fraction, text.map { String(cString: $0) } ?? "")
    }
    let onDone: EmbeddedJava.DoneFn = { context, ok, message in
        guard let context else { return }
        let box = Unmanaged<EmbeddedJava.DownloadBox>.fromOpaque(context).takeRetainedValue()
        if ok != 0 {
            box.continuation?.resume()
        } else {
            let text = message.map { String(cString: $0) } ?? "Downloading the game failed."
            Log.error(.downloads, "Amethyst: \(text)")
            box.continuation?.resume(throwing: BlockintouchError.message(text))
        }
        box.continuation = nil
    }
    return (onProgress, onDone)
}
