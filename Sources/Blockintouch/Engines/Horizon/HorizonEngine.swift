import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Horizon's C entry points, loaded from the dylib at Play so the app builds without it.
enum HorizonRuntime {
    typealias Run = @convention(c) (Int32, UnsafePointer<UnsafePointer<CChar>?>?) -> Void
    typealias PadConnected = @convention(c) (Int32, UnsafePointer<CChar>?) -> Void
    typealias PadDisconnected = @convention(c) () -> Void
    typealias PadState = @convention(c) (UInt32, Float, Float, Float, Float, Float, Float) -> Void
    typealias SaveNow = @convention(c) () -> Void
    typealias SetFrameCap = @convention(c) (Int32) -> Void

    struct Library {
        var run: Run
        var padConnected: PadConnected?
        var padDisconnected: PadDisconnected?
        var padState: PadState?
        /// Added by horizon-patch/save-hook.patch.
        var saveNow: SaveNow?
        /// Added by horizon-patch/power-saver.patch.
        var setFrameCap: SetFrameCap?
    }

    /// The game takes over the process, so it starts once.
    static var started = false

    static func load() throws -> Library {
        guard let handle = dlopen(HorizonResources.engineLibraryPath, RTLD_NOW | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown error"
            throw BlockintouchError.message("Horizon couldn't be loaded: \(reason)")
        }
        guard let run = dlsym(handle, "horizon_ios_run") else {
            throw BlockintouchError.message("This Horizon library has no entry point. Update Blockintouch.")
        }
        return Library(
            run: unsafeBitCast(run, to: Run.self),
            padConnected: dlsym(handle, "horizon_ios_pad_connected").map { unsafeBitCast($0, to: PadConnected.self) },
            padDisconnected: dlsym(handle, "horizon_ios_pad_disconnected").map { unsafeBitCast($0, to: PadDisconnected.self) },
            padState: dlsym(handle, "horizon_ios_pad_state").map { unsafeBitCast($0, to: PadState.self) },
            saveNow: dlsym(handle, "horizon_ios_save_now").map { unsafeBitCast($0, to: SaveNow.self) },
            setFrameCap: dlsym(handle, "horizon_ios_set_frame_cap").map { unsafeBitCast($0, to: SetFrameCap.self) })
    }

    /// Calls `horizon_ios_run` on the main thread, outside UIKit's own callout and outside a main
    /// queue block: the game turns the main run loop itself and never returns.
    static func start(_ run: Run, arguments: [String], keepAwake: Bool) {
        started = true
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
            #if canImport(UIKit)
            // Set here: the launcher resets it when `launch` returns, which is before this block.
            MainActor.assumeIsolated { UIApplication.shared.isIdleTimerDisabled = keepAwake }
            #endif
            let pointers: [UnsafePointer<CChar>?] = arguments.map { UnsafePointer(strdup($0)) }
            HorizonOutputCapture.start()
            pointers.withUnsafeBufferPointer { run(Int32($0.count), $0.baseAddress) }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

/// Minecraft Java 26.4.1 rewritten in Rust (github.com/horizon-rust/horizon, LGPL-3.0).
@MainActor
final class HorizonEngine: GameEngine {
    let kind: EngineKind = .horizon
    private let accounts: AccountService
    private let resources: HorizonResources
    private let settings: SettingsStore

    init(accounts: AccountService, resources: HorizonResources, settings: SettingsStore) {
        self.accounts = accounts
        self.resources = resources
        self.settings = settings
    }

    func readiness(for profile: GameProfile) -> EngineReadiness {
        if profile.version != HorizonResources.minecraftVersion {
            return .unavailable("Horizon plays Minecraft Java \(HorizonResources.minecraftVersion) only.")
        }
        if !resources.engineIncluded {
            return .unavailable("This build of Blockintouch doesn't include Horizon.")
        }
        guard let account = accounts.account(for: profile) else {
            return .needsSetup("Sign in with the Microsoft account that owns Java Edition.")
        }
        if !accounts.canPlayJava(account) {
            return .needsSetup(account.isOffline ? AccountService.offlineNeedsOwner
                : "This account doesn't own Minecraft: Java Edition. Choose one that does.")
        }
        if HorizonRuntime.started {
            return .unavailable("Horizon is already running.")
        }
        // Missing game files are no obstacle while online: Play downloads them first.
        if accounts.isOffline {
            if !hasResources {
                return .needsSetup("You’re offline and Minecraft \(HorizonResources.minecraftVersion) isn’t downloaded yet. Connect to the internet and download it in Versions.")
            }
            if !account.isOffline && OfflineProfiles.profile(for: account.uuid) == nil {
                return .needsSetup("You’re offline, and this account has no saved profile yet. Connect to the internet and play once.")
            }
        }
        return .ready
    }

    /// Horizon's game files are on this device and complete.
    var hasResources: Bool {
        (try? HorizonResources.validate(resources.folder(for: HorizonResources.minecraftVersion))) != nil
    }

    func launch(_ profile: GameProfile, session: GameSession?, progress: @escaping (TaskProgress) -> Void) async throws {
        switch readiness(for: profile) {
        case .ready: break
        case .needsSetup(let reason), .unavailable(let reason): throw BlockintouchError.message(reason)
        }
        guard hasResources else {
            throw BlockintouchError.message("Minecraft \(HorizonResources.minecraftVersion) isn’t downloaded yet. Download it in Versions.")
        }
        var account = session
        if account == nil {
            guard let selected = accounts.account(for: profile) else {
                throw BlockintouchError.message("Sign in to Minecraft: Java Edition first.")
            }
            progress(TaskProgress(title: "Starting Horizon", detail: "Signing in"))
            account = try await accounts.session(for: selected)
        }
        guard let account else { return }

        progress(TaskProgress(title: "Starting Horizon", detail: "Loading the game"))
        let library = try HorizonRuntime.load()
        Log.info(.engines, "Horizon library loaded")
        let instance = AppPaths.ensure(AppPaths.instance(profile))
        let saver = HorizonPowerSaver.Choice(rawValue: settings.settings.horizonPowerSaver) ?? .auto
        try writeOptions(in: instance, saver: saver)
        HorizonTouchFile.write(for: profile)
        HorizonClientFeatures.stampClock(in: instance)
        guard FileManager.default.changeCurrentDirectoryPath(instance.path) else {
            throw BlockintouchError.message("This profile's game folder couldn't be opened.")
        }
        try Task.checkCancellation()
        // Written last: Horizon refuses a session file older than two minutes.
        let sessionFile = try writeSession(account)

        var arguments = [
            "--resources", resources.folder(for: HorizonResources.minecraftVersion).path,
            "--game-dir", instance.path,
            "--home", instance.path,
            "--session-file", sessionFile.path,
        ]
        if settings.settings.horizonFullscreen { arguments.append("--fullscreen") }
        // Offline is singleplayer only: no server to join at start.
        // a world picked for this one launch goes before the installation's usual server
        let world = profile.options[QuickPlay.worldKey]
        if let world {
            arguments += ["--quickPlaySingleplayer", world]
        } else if !account.isOffline, !accounts.isOffline,
           let server = (profile.options[QuickPlay.serverKey] ?? profile.options["server"])?
               .trimmingCharacters(in: .whitespaces), !server.isEmpty {
            arguments += ["--quickPlayMultiplayer", server]
        }

        guard !HorizonRuntime.started else { return }
        #if canImport(UIKit)
        #if canImport(GameController)
        HorizonPadBridge.start(library)
        #endif
        HorizonAutosave.start(library.saveNow)
        HorizonPowerMonitor.start(saver, setFrameCap: library.setFrameCap)
        #endif
        LaunchBreadcrumb.setArguments(arguments)
        HorizonRuntime.start(library.run, arguments: arguments, keepAwake: settings.settings.keepScreenAwake)
    }

    /// Sets `renderDistance`, `toggleCrouch` from the Touch panel's Sneak choice, and the power saver's
    /// values in the instance's options.txt, keeping every other line.
    private func writeOptions(in instance: URL, saver: HorizonPowerSaver.Choice) throws {
        let file = instance.appendingPathComponent("options.txt")
        var lines: [String] = []
        if Files.exists(file) {
            lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            while lines.last?.isEmpty == true { lines.removeLast() }
        }
        let info = ProcessInfo.processInfo
        let level = HorizonPowerSaver.level(saver, lowPower: info.isLowPowerModeEnabled, thermal: info.thermalState)
        let savedFile = instance.appendingPathComponent(HorizonPowerSaver.savedFile)
        let saved = (try? JSONDecoder().decode([String: HorizonPowerSaver.Saved].self,
                                               from: Data(contentsOf: savedFile))) ?? [:]
        let result = HorizonPowerSaver.rewrite(lines, saved: saved, level: level)
        lines = result.lines
        let distance = HorizonPowerSaver.renderDistance(settings.settings.horizonRenderDistance, level: level)
        HorizonPowerSaver.set("renderDistance", to: String(distance), in: &lines)
        let touch = TouchStore.shared
        let sneakToggles = touch.settings.sneakToggles(in: touch.layout(touch.settings.defaultLayout))
        HorizonPowerSaver.set("toggleCrouch", to: sneakToggles ? "true" : "false", in: &lines)
        // The record goes first: without it the saver's values would pass for the player's.
        if !result.saved.isEmpty {
            try JSONEncoder().encode(result.saved).write(to: savedFile, options: .atomic)
        }
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        if result.saved.isEmpty { try? FileManager.default.removeItem(at: savedFile) }
    }

    /// Horizon reads this once and deletes it; it must be mode 0600.
    private func writeSession(_ session: GameSession) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("horizon-session-\(UUID().uuidString).json")
        let data = try JSONEncoder().encode(session)
        guard FileManager.default.createFile(atPath: file.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw BlockintouchError.message("Couldn't hand your sign-in to Horizon. Free some space and try again.")
        }
        return file
    }
}
