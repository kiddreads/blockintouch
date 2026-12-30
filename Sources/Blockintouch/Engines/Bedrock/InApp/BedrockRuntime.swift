import CryptoKit
import Foundation
import SwiftUI
import ZIPFoundation

/// Runs your own Minecraft for iOS inside Blockintouch, the way LiveContainer runs a guest app, but
/// for Minecraft only. The costly work happens once, when a build is imported or something it
/// depends on changes: the IPA is unpacked into Application Support, its program is turned into a
/// library and every binary is signed on the iPad with your certificate. Play then only writes a
/// small launch request and relaunches Blockintouch, whose main() hands the fresh process to
/// Minecraft (GuestBoot/BTGuestBoot.m) before any launcher UI exists.
///
/// Each imported version has its own data container (worlds, packs, options, Xbox sign-in), or
/// shares one worlds folder with the others. Handing builds to LiveContainer is a hidden fallback.
@MainActor
final class BedrockRuntime: ObservableObject {
    static let shared = BedrockRuntime()

    /// One build, set up to run in Blockintouch: the cached, patched and signed bundle.
    struct Install: Codable, Hashable, Sendable {
        var buildID: String
        /// The .app folder, relative to the app's home folder (the home moves with every update).
        var appPath: String
        var executable: String
        var segCountMismatch: Bool
        /// Which certificate signed it (see `certificateKey`); nil when it was left unsigned for JIT.
        var signedKey: String?
        var patchRevision: Int
        /// The imported IPA it came from ("bytes-modified"): a re-import sets it up again.
        var ipaStamp: String
        /// URL schemes Minecraft declares (Xbox sign-in answers on some of them).
        var urlSchemes: [String] = []
        var prepared: Date = Date()
    }

    /// Minecraft settings, per imported version.
    struct MinecraftSettings: Codable, Hashable, Sendable {
        enum Signing: String, Codable, CaseIterable, Sendable { case automatic, certificate, jit }
        enum DataMode: String, Codable, CaseIterable, Sendable { case own, shared }
        var signing = Signing.automatic
        var data = DataMode.own
        /// Hide Blockintouch's own libraries from the game's image list.
        var hideBlockintouch = false
        /// "" follows the iPad's language.
        var language = ""
        /// Extra arguments for Minecraft, separated by spaces.
        var arguments = ""
        /// KEY=VALUE, one per line.
        var environment = ""
        var tweaksEnabled = true
        /// Run with Blockintouch's bundle identifier instead of com.mojang.minecraftpe.
        var useBlockintouchBundleID = false
        /// One keychain (Xbox sign-in) for every version instead of one per version.
        var sharedKeychain = false
        /// Three fingers held for two seconds offer the way back to Blockintouch.
        var backGesture = true
    }

    /// A tweak (.dylib or .framework) loaded into Minecraft at launch, in list order.
    struct Tweak: Codable, Hashable, Identifiable, Sendable {
        var id = UUID()
        var name: String
        /// The .dylib or .framework, relative to home.
        var path: String
        /// nil: every version; else that build's id.
        var buildID: String?
        var enabled = true
        var signedKey: String?
        /// The signed file's hash (see TweakSigning).
        var signedHash: String?
    }

    struct State: Codable, Sendable {
        var installs: [Install] = []
        /// Hidden fallback: hand builds to LiveContainer instead of running them here.
        var useLiveContainer = false
        var settings: [String: MinecraftSettings] = [:]
        var tweaks: [Tweak] = []
        /// SHA-256 (prefix) of the stored certificate: what signed bundles are checked against.
        var certificateKey: String?
        /// Play-to-first-frame timings of the last launches, newest first.
        var timings: [LaunchTiming] = []
        /// Each version's own keychain group (1…15; 0 is the one every version shares).
        var keychainSlots: [String: Int] = [:]
        /// The version links (minecraft://, Xbox sign-in) open in.
        var lastPlayed: String?
        /// The last on-device self-test.
        var selfTest: SelfTestReport?
        /// The last time Minecraft crashed or was stopped while starting.
        var lastCrash: CrashReport?

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            installs = try c.decodeIfPresent([Install].self, forKey: .installs) ?? []
            useLiveContainer = try c.decodeIfPresent(Bool.self, forKey: .useLiveContainer) ?? false
            settings = try c.decodeIfPresent([String: MinecraftSettings].self, forKey: .settings) ?? [:]
            tweaks = try c.decodeIfPresent([Tweak].self, forKey: .tweaks) ?? []
            certificateKey = try c.decodeIfPresent(String.self, forKey: .certificateKey)
            timings = try c.decodeIfPresent([LaunchTiming].self, forKey: .timings) ?? []
            keychainSlots = try c.decodeIfPresent([String: Int].self, forKey: .keychainSlots) ?? [:]
            lastPlayed = try c.decodeIfPresent(String.self, forKey: .lastPlayed)
            selfTest = try c.decodeIfPresent(SelfTestReport.self, forKey: .selfTest)
            lastCrash = try c.decodeIfPresent(CrashReport.self, forKey: .lastCrash)
        }
    }

    /// Keychain groups Blockintouch.entitlements declares for Minecraft: the shared one and 15.
    static let keychainSlotCount = 15

    /// Minecraft's keychain slot for a version: its own, or 0 (shared) when asked or all are taken.
    func keychainSlot(for buildID: String) -> Int {
        if settings(for: buildID).sharedKeychain { return 0 }
        if let slot = state.keychainSlots[buildID] { return slot }
        let taken = Set(state.keychainSlots.values)
        guard let free = (1...Self.keychainSlotCount).first(where: { !taken.contains($0) }) else { return 0 }
        state.keychainSlots[buildID] = free
        save()
        return free
    }

    /// Minecraft's URL schemes Blockintouch registers and forwards to the game.
    nonisolated static let minecraftSchemes: Set<String> = ["minecraft", "minecraftpe", "minecraftedu",
                                                "ms-xal-000000004c17c01a", "ms-xal-0000000048183522",
                                                "msauth.com.mojang.minecraftpe"]

    /// What the last launches measured in the game's own process (see BTGuestBoot.m).
    struct LaunchTiming: Codable, Hashable, Sendable {
        var date: Date
        var buildID: String
        /// Play pressed → Minecraft's main() / → its first frame, in seconds.
        var toMain: Double
        var toFirstFrame: Double?
        var availableMemory: Double?
        var physicalMemory: Double?
        var increasedMemoryLimit: Bool?
        var extendedVirtualAddressing: Bool?
        var maximumFramesPerSecond: Int?
        var thermalState: Int?
        var jit: Bool?
        var hooks: [String]?
        var tweaks: [String]?
    }

    /// Bump when the patching changes: older installs are set up again.
    nonisolated static let patchRevision = 1
    private static let file = "bedrock-inapp.json"

    @Published private(set) var state = State()
    @Published private(set) var certificate: BedrockCertificate.Info?
    /// Builds being set up in the background, by build id.
    @Published private(set) var preparing: [String: TaskProgress] = [:]
    /// The next Play is a safe launch: no tweaks, only the essential redirections.
    var safeModeOnce = false
    private var prepareTasks: [String: Task<Void, Never>] = [:]

    private init() { load() }

    func load() {
        state = JSONStore.read(State.self, from: Self.file) ?? State()
        state.installs.removeAll { !Files.exists(Self.home.appendingPathComponent($0.appPath).appendingPathComponent("Info.plist")) }
        state.tweaks.removeAll { !Files.exists(Self.home.appendingPathComponent($0.path)) }
        certificate = BedrockCertificate.storedInfo()
        if certificate == nil { state.certificateKey = nil }
        collectTiming()
    }

    private func save() { JSONStore.write(state, to: Self.file) }

    // MARK: Paths

    nonisolated static var home: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }
    nonisolated static let rootPath = "Library/Application Support/Blockintouch/Bedrock"
    nonisolated static var root: URL { home.appendingPathComponent(rootPath, isDirectory: true) }
    nonisolated static var apps: URL { root.appendingPathComponent("Apps", isDirectory: true) }
    nonisolated static var tweaksFolder: URL { root.appendingPathComponent("Tweaks", isDirectory: true) }
    /// Worlds and packs every version shares, when a version is set to share them.
    nonisolated static var sharedData: URL { root.appendingPathComponent("Shared/com.mojang", isDirectory: true) }

    nonisolated static func containerPath(forBuildID id: String) -> String {
        rootPath + "/Containers/" + Files.safeName(id)
    }

    /// The version's own home for Minecraft: Documents/games/com.mojang holds its worlds and packs.
    nonisolated static func container(forBuildID id: String) -> URL {
        home.appendingPathComponent(containerPath(forBuildID: id), isDirectory: true)
    }

    // MARK: Mode and settings

    var useLiveContainer: Bool {
        get { state.useLiveContainer }
        set { state.useLiveContainer = newValue; save() }
    }

    var runsInApp: Bool { !state.useLiveContainer }

    func settings(for buildID: String) -> MinecraftSettings { state.settings[buildID] ?? MinecraftSettings() }

    func setSettings(_ settings: MinecraftSettings, for buildID: String) {
        let old = self.settings(for: buildID)
        state.settings[buildID] = settings
        save()
        if old.data != settings.data { try? applyDataMode(forBuildID: buildID) }
    }

    func install(for build: BedrockBuild) -> Install? {
        state.installs.first { $0.buildID == build.id && $0.patchRevision == Self.patchRevision
            && $0.ipaStamp == Self.stamp(of: build) }
    }

    nonisolated static func stamp(of build: BedrockBuild) -> String {
        let url = AppPaths.bedrockBuilds.appendingPathComponent(build.ipaFileName)
        return "\(Files.size(url))-\(Int(Files.modified(url).timeIntervalSince1970))"
    }

    /// iOS 26 and later only load code signed for the app's team; before that, JIT can stand in.
    var jitAvailable: Bool {
        if #available(iOS 26, *) { return false }
        return BTGuestJITEnabled()
    }

    /// Whether this launch runs signed (JIT-less) or unsigned under JIT.
    private func runsSigned(_ settings: MinecraftSettings) -> Bool {
        switch settings.signing {
        case .certificate: return true
        case .jit: return false
        case .automatic: return certificate != nil || !jitAvailable
        }
    }

    func readiness(for build: BedrockBuild) -> EngineReadiness {
        let settings = settings(for: build.id)
        if runsSigned(settings) {
            if certificate == nil {
                return .needsSetup("Import your signing certificate in Builds so Minecraft can run in Blockintouch.")
            }
        } else if !jitAvailable {
            if #available(iOS 26, *) {
                return .needsSetup("JIT can't run Minecraft on iOS 26 or later. Choose Certificate in its Minecraft settings.")
            }
            return .needsSetup("Enable JIT for Blockintouch (StikDebug or SideStore) first, or choose Certificate in Minecraft settings.")
        }
        if preparing[build.id] != nil {
            return .needsSetup("Minecraft \(build.version) is still being set up. One moment.")
        }
        if install(for: build) == nil {
            return .needsSetup("Set Minecraft \(build.version) up in Builds to play it in Blockintouch.")
        }
        return .ready
    }

    // MARK: Certificate

    func importCertificate(_ data: Data, password: String) throws {
        certificate = try BedrockCertificate.save(data, password: password)
        state.certificateKey = Self.key(of: data)
        save()
    }

    func removeCertificate() {
        BedrockCertificate.remove()
        certificate = nil
        state.certificateKey = nil
        save()
    }

    nonisolated static func key(of data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// blockintouch://certificate?… from SideStore. Returns a message for the launcher, or nil when
    /// the URL isn't a certificate.
    func handle(_ url: URL) -> (ok: Bool, title: String, detail: String)? {
        if let scheme = url.scheme?.lowercased(), Self.minecraftSchemes.contains(scheme) {
            return forward(url)
        }
        guard url.scheme?.lowercased() == "blockintouch", url.host?.lowercased() == "certificate" else { return nil }
        guard let received = BedrockCertificate.certificate(fromCallback: url) else {
            return (false, "Certificate not received", "SideStore's answer had no certificate in it.")
        }
        do {
            try importCertificate(received.data, password: received.password)
            return (true, "Certificate imported", "Team \(certificate?.team ?? "?"). Minecraft is signed for this iPad next.")
        } catch {
            return (false, "Certificate not imported", error.localizedDescription)
        }
    }

    /// A Minecraft link that reached the launcher: opens the version played last (or the only one
    /// set up) and hands the link to the game once it's running.
    private func forward(_ url: URL) -> (ok: Bool, title: String, detail: String) {
        let ready = state.installs.filter { install in FileManager.default.fileExists(atPath: Self.home.appendingPathComponent(install.appPath).path) }
        guard runsInApp, let install = ready.first(where: { $0.buildID == state.lastPlayed }) ?? (ready.count == 1 ? ready.first : nil) else {
            return (false, "Minecraft link", "Play a version once in Bedrock Builds, then links like this open in it.")
        }
        Task { [weak self] in
            do {
                try await self?.start(buildID: install.buildID, version: install.buildID, safeMode: false, openURL: url) { _ in }
            } catch {
                Log.error(.engines, "Minecraft link not opened: \(error.localizedDescription)")
            }
        }
        return (true, "Opening in Minecraft", url.absoluteString)
    }

    // MARK: Setting a build up (once per import, certificate or patch change)

    /// Sets a build up in the background (after an import, or when the certificate changed).
    func prewarm(_ build: BedrockBuild) {
        guard runsInApp, !build.isEncrypted, prepareTasks[build.id] == nil, install(for: build) == nil else { return }
        guard certificate != nil || jitAvailable else { return }
        prepareTasks[build.id] = Task { [weak self] in
            do {
                try await self?.prepare(build)
            } catch {
                Log.error(.engines, "Minecraft \(build.version) setup failed: \(error.localizedDescription)")
            }
            self?.prepareTasks[build.id] = nil
        }
    }

    /// Unpacks the build, patches its program into a library and signs every binary for this iPad.
    func prepare(_ build: BedrockBuild, progress: (@Sendable (TaskProgress) -> Void)? = nil) async throws {
        let identity = BedrockCertificate.storedIdentity()
        let settings = settings(for: build.id)
        if identity == nil && runsSigned(settings) {
            throw BlockintouchError.message("Import your signing certificate first (from SideStore, or a .p12 file).")
        }
        let hostID = Bundle.main.bundleIdentifier ?? "com.blockintouch.app"
        let ipa = AppPaths.bedrockBuilds.appendingPathComponent(build.ipaFileName)
        let folderName = Files.safeName(build.id)
        let boxed = identity.map(SendableIdentity.init)
        let certificateKey = identity == nil ? nil : state.certificateKey
        let stamp = Self.stamp(of: build)
        let buildID = build.id
        let report: @Sendable (TaskProgress) -> Void = { [weak self] value in
            progress?(value)
            Task { @MainActor in if self?.preparing[buildID] != nil { self?.preparing[buildID] = value } }
        }
        preparing[build.id] = TaskProgress(title: "Setting up Minecraft", detail: "Starting", fraction: 0)
        defer { preparing[build.id] = nil }

        let install = try await Task.detached(priority: .userInitiated) { () throws -> Install in
            try Self.unpackPatchAndSign(ipa: ipa, folderName: folderName, identity: boxed?.identity, hostID: hostID,
                                        progress: report, finish: { app, executable, mismatch, schemes in
                Install(buildID: buildID, appPath: Self.rootPath + "/Apps/" + folderName + "/" + app,
                        executable: executable, segCountMismatch: mismatch, signedKey: certificateKey,
                        patchRevision: Self.patchRevision, ipaStamp: stamp, urlSchemes: schemes)
            })
        }.value

        state.installs.removeAll { $0.buildID == build.id }
        state.installs.append(install)
        save()
        try applyDataMode(forBuildID: build.id)
    }

    /// Every framework and dylib inside Minecraft's .app must be accepted by the kernel, or the game
    /// dies loading it with no message. Names the first one that isn't.
    /// The program files of Minecraft's frameworks and dylibs.
    nonisolated static func bundledBinaries(_ app: URL) -> [URL] {
        let frameworks = app.appendingPathComponent("Frameworks", isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(at: frameworks, includingPropertiesForKeys: nil)) ?? []).compactMap { item in
            switch item.pathExtension.lowercased() {
            case "framework": frameworkProgram(item)
            case "dylib": item
            default: nil
            }
        }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    nonisolated static func verifyEverythingSigned(_ app: URL) throws {
        let frameworks = app.appendingPathComponent("Frameworks", isDirectory: true)
        for item in (try? FileManager.default.contentsOfDirectory(at: frameworks, includingPropertiesForKeys: nil)) ?? [] {
            let ext = item.pathExtension.lowercased()
            guard ext == "framework" || ext == "dylib" else { continue }
            let binary = ext == "framework" ? frameworkProgram(item) : item
            guard FileManager.default.fileExists(atPath: binary.path) else { continue }
            if !BTGuestSignatureValid(binary.path) {
                throw BlockintouchError.message("Minecraft’s \(item.lastPathComponent) isn’t accepted by iOS after signing. "
                                                + "Try Blockintouch’s signer (Builds → Advanced), then set Minecraft up again.")
            }
        }
    }

    nonisolated private static func unpackPatchAndSign(
        ipa: URL, folderName: String, identity: SecIdentity?, hostID: String,
        progress: @Sendable (TaskProgress) -> Void,
        finish: (String, String, Bool, [String]) -> Install
    ) throws -> Install {
        let manager = FileManager.default
        let apps = AppPaths.ensure(Self.apps)
        Files.excludeFromBackup(apps)
        let staging = apps.appendingPathComponent(".setup-" + UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        let title = "Setting up Minecraft"

        BTGuestStepsBegin("set up \(folderName)")
        BTGuestStep("unpack")
        progress(TaskProgress(title: title, detail: "Unpacking", fraction: 0))
        let archive = try Zip.open(ipa)
        let members = Zip.files(archive)
        guard let plist = members.first(where: { member in
            let parts = member.path.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
        }) else { throw BlockintouchError.message("That isn't an iOS app (.ipa).") }
        let appFolder = String(plist.path.dropLast("Info.plist".count))   // "Payload/X.app/"
        let appName = String(appFolder.dropFirst("Payload/".count).dropLast())
        let app = staging.appendingPathComponent(appName, isDirectory: true)
        try Zip.extract(members, under: appFolder, from: archive, to: app) { fraction in
            progress(TaskProgress(title: title, detail: "Unpacking", fraction: fraction * 0.6))
        }

        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")) as? [String: Any],
              let executable = info["CFBundleExecutable"] as? String
        else { throw BlockintouchError.message("That IPA's Info.plist couldn't be read.") }
        guard info["CFBundleIdentifier"] as? String == IPAInspector.minecraftBundleID else {
            throw BlockintouchError.message("Blockintouch only runs Minecraft for iOS (\(IPAInspector.minecraftBundleID)).")
        }
        let schemes = ((info["CFBundleURLTypes"] as? [[String: Any]]) ?? [])
            .flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }
        // Read by the game's own process from its Info.plist (the bundle Blockintouch hands it):
        // full ProMotion rate. (Game Mode, the games category and full screen come from
        // Blockintouch's own Info.plist, which iOS reads at launch.)
        if let editable = NSMutableDictionary(contentsOf: app.appendingPathComponent("Info.plist")) {
            editable["CADisableMinimumFrameDurationOnPhone"] = true
            editable["GCSupportsGameMode"] = true
            try editable.write(to: app.appendingPathComponent("Info.plist"))
        }
        // App extensions and watch apps can't run inside another app, and only slow signing down.
        for extra in ["PlugIns", "Extensions", "Watch", "SC_Info"] {
            try? manager.removeItem(at: app.appendingPathComponent(extra))
        }
        let program = app.appendingPathComponent(executable)

        // FairPlay: an encrypted program or framework would end the game's process instantly.
        let encrypted = ([program] + Self.bundledBinaries(app)).filter { BTGuestMachOEncrypted($0.path) }
        if !encrypted.isEmpty {
            throw BlockintouchError.message("This Minecraft IPA is still encrypted ("
                + encrypted.prefix(4).map(\.lastPathComponent).joined(separator: ", ") + "). Use a decrypted IPA.")
        }
        BTGuestStep("patch")
        progress(TaskProgress(title: title, detail: "Preparing the program", fraction: 0.65))
        var mismatch: ObjCBool = false
        if let error = BTGuestPatchExecutable(program.path, &mismatch) {
            throw BlockintouchError.message(error)
        }
        BTGuestFixupARM64e(app)

        if let identity {
            BTGuestStep("sign")
            progress(TaskProgress(title: title, detail: "Signing for this iPad", fraction: 0.75))
            let signer = try BedrockSigning.signBundle(app, program: program, identity: identity, identifier: hostID)
            BTGuestStep("verify")
            try verifyEverythingSigned(app)
            try? signer.title.write(to: staging.appendingPathComponent("signer.txt"), atomically: true, encoding: .utf8)
        }
        BTGuestStep("set up done")

        progress(TaskProgress(title: title, detail: "Finishing", fraction: 0.97))
        let destination = apps.appendingPathComponent(folderName, isDirectory: true)
        try? manager.removeItem(at: destination)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        try manager.moveItem(at: app, to: destination.appendingPathComponent(appName, isDirectory: true))
        try? manager.moveItem(at: staging.appendingPathComponent("signer.txt"), to: destination.appendingPathComponent("signer.txt"))
        return finish(appName, executable, mismatch.boolValue, schemes)
    }

    func removeInstall(for build: BedrockBuild) {
        prepareTasks[build.id]?.cancel()
        if let install = state.installs.first(where: { $0.buildID == build.id }) {
            let folder = Self.home.appendingPathComponent(install.appPath).deletingLastPathComponent()
            if folder.path.hasPrefix(Self.apps.path) { try? FileManager.default.removeItem(at: folder) }
        }
        state.installs.removeAll { $0.buildID == build.id }
        tweaks(for: build.id).filter { $0.buildID == build.id }.forEach(removeTweak)
        state.settings[build.id] = nil
        state.keychainSlots[build.id] = nil
        if state.lastPlayed == build.id { state.lastPlayed = nil }
        save()
    }

    // MARK: Data: each version's own, or shared worlds and packs

    /// Minecraft's folder for this version (through the shared folders when it shares them).
    func comMojang(forBuildID id: String) -> URL {
        BedrockAddons.comMojang(in: Self.container(forBuildID: id))
    }

    /// Makes the version's com.mojang content folders its own, or links them to the shared ones.
    /// Nothing is lost either way: sharing moves its worlds in, unsharing copies the shared ones back.
    func applyDataMode(forBuildID id: String) throws {
        let manager = FileManager.default
        let local = AppPaths.ensure(comMojang(forBuildID: id))
        let shared = settings(for: id).data == .shared
        for name in BedrockAddons.contentFolders {
            let folder = local.appendingPathComponent(name, isDirectory: true)
            let common = Self.sharedData.appendingPathComponent(name, isDirectory: true)
            let isLink = (try? manager.destinationOfSymbolicLink(atPath: folder.path)) != nil
            if shared {
                if isLink { continue }
                try manager.createDirectory(at: common, withIntermediateDirectories: true)
                if Files.isDirectory(folder) {
                    for item in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                        try manager.moveItem(at: item, to: Files.unused(item.lastPathComponent, in: common))
                    }
                    try manager.removeItem(at: folder)
                }
                try manager.createSymbolicLink(at: folder, withDestinationURL: common)
            } else if isLink {
                try manager.removeItem(at: folder)
                if Files.isDirectory(common) { try manager.copyItem(at: common, to: folder) }
                else { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
            }
        }
    }

    // MARK: Tweaks

    /// Tweaks that load into this version, in order: its own and the ones for every version.
    func tweaks(for buildID: String) -> [Tweak] {
        state.tweaks.filter { $0.buildID == nil || $0.buildID == buildID }
    }

    /// Imports a .dylib, a .framework, or a .zip holding them, and signs it with the certificate.
    func importTweak(_ source: URL, buildID: String?) async throws -> [Tweak] {
        let identity = BedrockCertificate.storedIdentity().map(SendableIdentity.init)
        let hostID = Bundle.main.bundleIdentifier ?? "com.blockintouch.app"
        let key = identity == nil ? nil : state.certificateKey
        let added = try await Task.detached(priority: .userInitiated) { () throws -> [Tweak] in
            try Files.reading(source) { readable in
                try Self.placeTweaks(from: readable, buildID: buildID, identity: identity?.identity, hostID: hostID, key: key)
            }
        }.value
        state.tweaks += added
        save()
        return added
    }

    nonisolated private static func placeTweaks(from source: URL, buildID: String?, identity: SecIdentity?,
                                                hostID: String, key: String?) throws -> [Tweak] {
        let manager = FileManager.default
        let ext = source.pathExtension.lowercased()
        var found: [URL] = []
        let folder = AppPaths.ensure(tweaksFolder.appendingPathComponent(UUID().uuidString, isDirectory: true))
        if ext == "dylib" || ext == "framework" {
            let target = folder.appendingPathComponent(Files.safeName(source.lastPathComponent))
            try manager.copyItem(at: source, to: target)
            found = [target]
        } else if ext == "zip" {
            let archive = try Zip.open(source)
            try Zip.extract(Zip.files(archive), under: "", from: archive, to: folder) { _ in }
            let enumerator = manager.enumerator(at: folder, includingPropertiesForKeys: nil)
            while let url = enumerator?.nextObject() as? URL {
                let kind = url.pathExtension.lowercased()
                if kind == "framework" { found.append(url); enumerator?.skipDescendants() }
                else if kind == "dylib" { found.append(url) }
            }
        } else {
            try? manager.removeItem(at: folder)
            throw BlockintouchError.message("Tweaks are .dylib or .framework files (or a .zip of them).")
        }
        guard !found.isEmpty else {
            try? manager.removeItem(at: folder)
            throw BlockintouchError.message("No .dylib or .framework in \(source.lastPathComponent).")
        }
        var tweaks: [Tweak] = []
        for url in found {
            if let identity { try sign(tweakAt: url, identity: identity, hostID: hostID) }
            let relative = String(url.path.dropFirst(home.path.count + 1))
            let program = url.pathExtension.lowercased() == "framework" ? Self.frameworkProgram(url) : url
            tweaks.append(Tweak(name: url.lastPathComponent, path: relative, buildID: buildID, signedKey: key,
                                signedHash: identity == nil ? nil : TweakSigning.hash(of: program)))
        }
        return tweaks
    }

    /// A framework's executable (CFBundleExecutable, else its name).
    nonisolated static func frameworkProgram(_ framework: URL) -> URL {
        let info = NSDictionary(contentsOf: framework.appendingPathComponent("Info.plist"))
        let name = info?["CFBundleExecutable"] as? String ?? framework.deletingPathExtension().lastPathComponent
        return framework.appendingPathComponent(name)
    }

    nonisolated private static func sign(tweakAt url: URL, identity: SecIdentity, hostID: String) throws {
        if url.pathExtension.lowercased() == "framework" {
            try BedrockSigning.signBundle(url, program: Self.frameworkProgram(url), identity: identity, identifier: hostID)
        } else {
            try BedrockSigning.signFile(url, identity: identity, identifier: hostID)
        }
    }

    func setTweak(_ tweak: Tweak, enabled: Bool) {
        guard let index = state.tweaks.firstIndex(where: { $0.id == tweak.id }) else { return }
        state.tweaks[index].enabled = enabled
        save()
    }

    /// Moves a tweak up (-1) or down (+1) among the ones loading into the same version.
    func moveTweak(_ tweak: Tweak, by offset: Int) {
        guard let index = state.tweaks.firstIndex(where: { $0.id == tweak.id }) else { return }
        let target = index + offset
        guard state.tweaks.indices.contains(target) else { return }
        state.tweaks.swapAt(index, target)
        save()
    }

    func removeTweak(_ tweak: Tweak) {
        let url = Self.home.appendingPathComponent(tweak.path).deletingLastPathComponent()
        if url.path.hasPrefix(Self.tweaksFolder.path) { try? FileManager.default.removeItem(at: url) }
        state.tweaks.removeAll { $0.id == tweak.id }
        save()
    }

    // MARK: Play

    /// Writes the launch request and relaunches Blockintouch into Minecraft. Doesn't come back.
    /// `safeMode` starts it with every tweak off.
    func launch(_ build: BedrockBuild, safeMode: Bool = false, progress: (TaskProgress) -> Void) async throws {
        let safeMode = safeMode || safeModeOnce
        safeModeOnce = false
        try await start(buildID: build.id, version: build.version, safeMode: safeMode, openURL: nil, progress: progress)
    }

    private func start(buildID: String, version: String, safeMode: Bool, openURL: URL?,
                       progress: (TaskProgress) -> Void) async throws {
        let tapped = Date()
        guard var install = state.installs.first(where: { $0.buildID == buildID }),
              FileManager.default.fileExists(atPath: Self.home.appendingPathComponent(install.appPath).path) else {
            throw BlockintouchError.message("Set Minecraft \(version) up in Builds first.")
        }
        let build = (id: buildID, version: version)
        let settings = settings(for: build.id)
        let signed = runsSigned(settings)
        // The cache: a bundle signed with today's certificate launches as it is; only a new
        // certificate (or a bundle left unsigned for JIT) signs again.
        if signed && install.signedKey != state.certificateKey {
            progress(TaskProgress(title: "Starting Minecraft", detail: "Signing for the new certificate"))
            install = try await resign(install)
        }
        let tweakPaths = try await tweaksForLaunch(build.id, signed: signed, safeMode: safeMode || !settings.tweaksEnabled)
        if let skipped = TweakSigning.peekProblems() {
            progress(TaskProgress(title: "Starting without some tweaks", detail: skipped))
            try? await Task.sleep(for: .seconds(4))
        }

        try applyBundleIdentifier(install, useHost: settings.useBlockintouchBundleID)
        let container = AppPaths.ensure(Self.container(forBuildID: build.id))
        try applyDataMode(forBuildID: build.id)
        _ = container

        var environment: [String: String] = [:]
        for line in settings.environment.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty { environment[parts[0]] = parts[1] }
        }
        let request: [String: Any] = [
            "bundle": install.appPath,
            "container": Self.containerPath(forBuildID: build.id),
            "buildID": build.id,
            "signed": signed,
            "segCountMismatch": install.segCountMismatch,
            "hide": settings.hideBlockintouch,
            "language": settings.language,
            "arguments": settings.arguments.split(whereSeparator: \.isWhitespace).map(String.init),
            "environment": environment,
            "backGesture": settings.backGesture,
            "keychainSlot": keychainSlot(for: build.id),
            "version": build.version,
            "safe": safeMode,
            "signer": (try? String(contentsOf: Self.home.appendingPathComponent(install.appPath).deletingLastPathComponent()
                .appendingPathComponent("signer.txt"), encoding: .utf8)) ?? (signed ? "Apple’s" : "none (JIT)"),
            "tweaks": tweakPaths,
            "verbose": Log.verbose,
            "tapped": tapped,
            "created": Date(),
        ]
        let requestURL = Self.home.appendingPathComponent(BTGuestRequestPath)
        try FileManager.default.createDirectory(at: requestURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var full = request
        if let openURL { full["openURL"] = openURL.absoluteString }
        let data = try PropertyListSerialization.data(fromPropertyList: full, format: .binary, options: 0)
        state.lastPlayed = build.id
        save()
        try data.write(to: requestURL, options: .atomic)

        progress(TaskProgress(title: "Starting Minecraft", detail: "Blockintouch reopens into the game"))
        BTGuestRelaunch()
        // the process ends here; if iOS takes a moment, keep the progress up
        try? await Task.sleep(for: .seconds(10))
        try? FileManager.default.removeItem(at: requestURL)
        throw BlockintouchError.message("Blockintouch didn't reopen. Close it from the app switcher and open it again.")
    }

    private func resign(_ install: Install) async throws -> Install {
        guard let identity = BedrockCertificate.storedIdentity() else {
            throw BlockintouchError.message("Import your signing certificate in Builds first.")
        }
        let app = Self.home.appendingPathComponent(install.appPath, isDirectory: true)
        let program = app.appendingPathComponent(install.executable)
        let hostID = Bundle.main.bundleIdentifier ?? "com.blockintouch.app"
        let boxed = SendableIdentity(identity: identity)
        try await Task.detached(priority: .userInitiated) {
            BTGuestStepsBegin("sign again")
            let signer = try BedrockSigning.signBundle(app, program: program, identity: boxed.identity, identifier: hostID)
            try Self.verifyEverythingSigned(app)
            try? signer.title.write(to: app.deletingLastPathComponent().appendingPathComponent("signer.txt"), atomically: true, encoding: .utf8)
        }.value
        var updated = install
        updated.signedKey = state.certificateKey
        state.installs.removeAll { $0.buildID == install.buildID }
        state.installs.append(updated)
        save()
        return updated
    }

    /// Enabled tweaks for this version, in order, signed with the current certificate. One that can't
    /// be signed is left out, and the player is told which and why.
    private func tweaksForLaunch(_ buildID: String, signed: Bool, safeMode: Bool) async throws -> [String] {
        TweakSigning.remember(problems: [])
        guard !safeMode else { return [] }
        let chosen = tweaks(for: buildID).filter(\.enabled)
        // with JIT the game runs unsigned, so signatures don't matter
        guard signed, !chosen.isEmpty else { return chosen.map(\.path) }
        let boxed = BedrockCertificate.storedIdentity().map(SendableIdentity.init)
        let hostID = Bundle.main.bundleIdentifier ?? "com.blockintouch.app"
        let key = state.certificateKey
        let outcomes = await Task.detached(priority: .userInitiated) {
            chosen.map { tweak in
                TweakSigning.prepare(tweak, at: Self.home.appendingPathComponent(tweak.path), identity: boxed?.identity,
                                     hostID: hostID, certificateKey: key)
            }
        }.value

        var paths: [String] = [], problems: [String] = []
        for (tweak, outcome) in zip(chosen, outcomes) {
            if let problem = outcome.problem {
                problems.append("\(tweak.name): \(problem)")
                continue
            }
            paths.append(tweak.path)
            if let index = state.tweaks.firstIndex(where: { $0.id == outcome.id }) {
                state.tweaks[index].signedKey = key
                state.tweaks[index].signedHash = outcome.hash
            }
        }
        save()
        TweakSigning.remember(problems: problems)
        return paths
    }

    /// Minecraft's Info.plist carries its own bundle identifier, or Blockintouch's when asked.
    private func applyBundleIdentifier(_ install: Install, useHost: Bool) throws {
        let url = Self.home.appendingPathComponent(install.appPath).appendingPathComponent("Info.plist")
        guard let info = NSMutableDictionary(contentsOf: url) else { return }
        let wanted = useHost ? (Bundle.main.bundleIdentifier ?? IPAInspector.minecraftBundleID) : IPAInspector.minecraftBundleID
        guard info["CFBundleIdentifier"] as? String != wanted else { return }
        info["CFBundleIdentifier"] = wanted
        try info.write(to: url)
    }

    /// Minecraft URL schemes Blockintouch doesn't answer, so links back into the game would miss.
    func missingURLSchemes(for build: BedrockBuild) -> [String] {
        let own = Set(((Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]) ?? [])
            .flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }.map { $0.lowercased() })
        return (install(for: build)?.urlSchemes ?? []).filter { !own.contains($0.lowercased()) }
    }

    // MARK: Self-test

    @Published private(set) var selfTestRunning = false

    /// Runs the guest path on this iPad (see BedrockSelfTest.swift) and keeps the report.
    func runSelfTest() async {
        guard !selfTestRunning else { return }
        selfTestRunning = true
        let installs = state.installs.map { (name: $0.buildID, app: Self.home.appendingPathComponent($0.appPath, isDirectory: true)) }
            .filter { FileManager.default.fileExists(atPath: $0.app.path) }
        let report = await BedrockSelfTest.run(certificateTeam: certificate?.team, installs: installs)
        state.selfTest = report
        save()
        selfTestRunning = false
    }

    // MARK: After a game

    /// Why the last game stopped or didn't start, once.
    func takeLastError() -> String? {
        let crash = collectCrash()
        let url = Self.home.appendingPathComponent(BTGuestErrorPath)
        let text = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        try? FileManager.default.removeItem(at: url)
        let parts = [text, crash].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    // MARK: Crashes

    /// The last crash report (Documents/Logs/bedrock-crash-…txt) and its one-line summary.
    struct CrashReport: Codable, Hashable, Sendable {
        var file: String
        var summary: String
        var date: Date
    }

    var lastCrash: CrashReport? { state.lastCrash }

    func dismissCrash() {
        state.lastCrash = nil
        save()
    }

    nonisolated static let extraMemoryMissing = "Your sideloader dropped the extra memory permission (increased-memory-limit), "
        + "so iOS stops Minecraft when it needs more memory. Install Blockintouch with SideStore or siboot from a build that asks for it."

    /// After a game: a crash report the game's process wrote, or, when it was killed outright
    /// (memory, code signing) and couldn't write one, a report made here from its boot steps.
    private func collectCrash() -> String? {
        let manager = FileManager.default
        let stepsURL = Self.home.appendingPathComponent(BTGuestStepsPath)
        let steps = (try? String(contentsOf: stepsURL, encoding: .utf8)) ?? ""
        let lines = steps.split(separator: "\n").map { line in
            line.split(separator: " ", maxSplits: 1).last.map(String.init) ?? String(line)
        }
        let launched = lines.first?.hasPrefix("launch") == true
        guard launched else { return nil }
        try? manager.removeItem(at: stepsURL) // read once
        let last = lines.last ?? "?"
        let started = lines.contains("first frame")
        let memory = BTGuestHasEntitlement("com.apple.developer.kernel.increased-memory-limit")

        let logs = AppPaths.documents.appendingPathComponent("Logs", isDirectory: true)
        let stepsModified = (try? stepsURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
        let reports = ((try? manager.contentsOfDirectory(at: logs, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("bedrock-crash-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        var file = lines.contains("crashed") ? reports.first : nil
        var summary: String
        if let report = file {
            let text = (try? String(contentsOf: report, encoding: .utf8)) ?? ""
            let reason = text.split(separator: "\n").first { $0.hasPrefix("Signal:") || $0.hasPrefix("Uncaught exception:") }
            summary = "Minecraft crashed (\(reason.map(String.init) ?? "see the report"), after “\(lines.dropLast().last ?? "?")”)."
        } else if started {
            // ran, then ended without a crash: closed by the user, or stopped by iOS for memory
            guard !memory else { return nil }
            summary = "Minecraft stopped while playing."
            file = nil
        } else {
            summary = "Minecraft was stopped by iOS while starting (last step: “\(last)”). That happens when iOS refuses a signature or runs out of memory."
            file = nil
        }
        if !memory { summary += " " + Self.extraMemoryMissing }
        if file == nil {
            // write a report so it can be viewed and shared like the others
            let name = "bedrock-crash-" + Self.reportStamp(stepsModified) + ".txt"
            let url = logs.appendingPathComponent(name)
            let body = """
            Blockintouch: Minecraft stopped without a crash report
            \(summary)
            Extra memory: \(memory ? "yes" : "NO")
            Extended addressing: \(BTGuestHasEntitlement("com.apple.developer.kernel.extended-virtual-addressing") ? "yes" : "NO")
            Team: \(BTGuestTeamIdentifier() ?? "?")
            System: \(ProcessInfo.processInfo.operatingSystemVersionString)

            Boot steps:
            \(steps)
            """
            try? manager.createDirectory(at: logs, withIntermediateDirectories: true)
            try? body.write(to: url, atomically: true, encoding: .utf8)
            file = url
        }
        if let file {
            state.lastCrash = CrashReport(file: file.lastPathComponent, summary: summary, date: stepsModified)
            save()
        }
        Log.error(.engines, summary)
        return summary + " The report is in Builds → Minecraft diagnostics."
    }

    static func reportURL(_ report: CrashReport) -> URL {
        AppPaths.documents.appendingPathComponent("Logs", isDirectory: true).appendingPathComponent(report.file)
    }

    private static func reportStamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd-HHmmss"
        return format.string(from: date)
    }

    /// Reads the timing the guest boot wrote (BTGuestTimingPath) into `state.timings`.
    private func collectTiming() {
        let url = Self.home.appendingPathComponent(BTGuestTimingPath)
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return }
        try? FileManager.default.removeItem(at: url)
        let timing = LaunchTiming(date: plist["date"] as? Date ?? Date(), buildID: plist["buildID"] as? String ?? "",
                                  toMain: plist["toMain"] as? Double ?? 0, toFirstFrame: plist["toFirstFrame"] as? Double,
                                  availableMemory: plist["availableMemory"] as? Double,
                                  physicalMemory: plist["physicalMemory"] as? Double,
                                  increasedMemoryLimit: plist["increasedMemoryLimit"] as? Bool,
                                  extendedVirtualAddressing: plist["extendedVirtualAddressing"] as? Bool,
                                  maximumFramesPerSecond: plist["maximumFramesPerSecond"] as? Int,
                                  thermalState: plist["thermalState"] as? Int, jit: plist["jit"] as? Bool,
                                  hooks: plist["hooks"] as? [String], tweaks: plist["tweaks"] as? [String])
        state.timings = Array(([timing] + state.timings).prefix(10))
        save()
        Log.info(.engines, String(format: "Minecraft launch: %.2f s to main, %@ to first frame", timing.toMain,
                                  timing.toFirstFrame.map { String(format: "%.2f s", $0) } ?? "?"))
    }
}

/// SecIdentity is thread-safe; this lets it cross into the detached signing task.
struct SendableIdentity: @unchecked Sendable {
    let identity: SecIdentity
}
