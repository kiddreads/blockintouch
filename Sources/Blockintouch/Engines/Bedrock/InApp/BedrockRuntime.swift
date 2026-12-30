import CryptoKit
import Foundation
import SwiftUI
import ZIPFoundation

/// Runs your own Minecraft for iOS inside Blockintouch with LiveContainer's own code
/// (Vendor/LiveContainer, LiveContainer 3.8.0), restricted to Minecraft.
///
/// The layout is LiveContainer's: each imported version is installed as a guest app in
/// Documents/Applications/<folder>.app with its LCAppInfo.plist, its data container is
/// Documents/Data/Application/<id>, and tweaks are loaded by LiveContainer's TweakLoader from
/// Documents/Tweaks. Setting a version up runs LCAppInfo's patchExecAndSignIfNeed (ZSign with your
/// certificate). Play does what LiveContainer's Run does: it sets "selected" / "selectedContainer"
/// and relaunches Blockintouch (LCSharedUtils.launchToGuestApp); LiveContainerMain in the fresh
/// process (App/main.swift) runs the game before any launcher UI exists.
///
/// Handing builds to the LiveContainer app instead is a hidden fallback.
@MainActor
final class BedrockRuntime: ObservableObject {
    static let shared = BedrockRuntime()

    /// One build, installed as LiveContainer installs a guest app.
    struct Install: Codable, Hashable, Sendable {
        var buildID: String
        /// The .app folder, relative to the app's home folder (the home moves with every update).
        var appPath: String
        var executable: String
        var patchRevision: Int
        /// The imported IPA it came from ("bytes-modified"): a re-import sets it up again.
        var ipaStamp: String
        /// URL schemes Minecraft declares.
        var urlSchemes: [String] = []
        var prepared: Date = Date()
        /// LiveContainer's name for it: the folder in Documents/Applications ("selected").
        var bundleName: String { (appPath as NSString).lastPathComponent }
    }

    /// Minecraft settings, per imported version. Each maps to a LiveContainer app setting.
    struct MinecraftSettings: Codable, Hashable, Sendable {
        enum Signing: String, Codable, CaseIterable, Sendable { case automatic, certificate, jit }
        enum DataMode: String, Codable, CaseIterable, Sendable { case own, shared }
        /// jit: LiveContainer's "Don't sign" (needs JIT); otherwise signed when a certificate is imported.
        var signing = Signing.automatic
        var data = DataMode.own
        /// LiveContainer's "Hide LiveContainer".
        var hideBlockintouch = false
        /// LiveContainer's language (LCSelectedLanguage); "" follows the iPad's.
        var language = ""
        /// Off: no tweak folder for this version (TweakLoader still runs, as in LiveContainer).
        var tweaksEnabled = true
        /// LiveContainer's "Use LiveContainer's bundle ID".
        var useBlockintouchBundleID = false
        /// Keychain group 0 (shared) instead of the version's own (LCContainerInfo keychainGroupId).
        var sharedKeychain = false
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
        /// SHA-256 (prefix) of the stored certificate: what signed tweaks are checked against.
        var certificateKey: String?
        /// Kept for older state files; nothing measures launches any more.
        var timings: [LaunchTiming] = []
        /// Each version's own keychain group (1…15; 0 is the one every version shares).
        var keychainSlots: [String: Int] = [:]
        var lastPlayed: String?
        /// The last on-device self-test.
        var selfTest: SelfTestReport?
        var lastCrash: CrashReport?
        /// Containers moved to LiveContainer's layout (Documents/Data/Application).
        var migratedToLiveContainerLayout = false

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            installs = (try? c.decodeIfPresent([Install].self, forKey: .installs)) ?? []
            useLiveContainer = try c.decodeIfPresent(Bool.self, forKey: .useLiveContainer) ?? false
            settings = (try? c.decodeIfPresent([String: MinecraftSettings].self, forKey: .settings)) ?? [:]
            tweaks = try c.decodeIfPresent([Tweak].self, forKey: .tweaks) ?? []
            certificateKey = try c.decodeIfPresent(String.self, forKey: .certificateKey)
            timings = (try? c.decodeIfPresent([LaunchTiming].self, forKey: .timings)) ?? []
            keychainSlots = try c.decodeIfPresent([String: Int].self, forKey: .keychainSlots) ?? [:]
            lastPlayed = try c.decodeIfPresent(String.self, forKey: .lastPlayed)
            selfTest = try? c.decodeIfPresent(SelfTestReport.self, forKey: .selfTest)
            lastCrash = try? c.decodeIfPresent(CrashReport.self, forKey: .lastCrash)
            migratedToLiveContainerLayout = try c.decodeIfPresent(Bool.self, forKey: .migratedToLiveContainerLayout) ?? false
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

    struct LaunchTiming: Codable, Hashable, Sendable {
        var date: Date
        var buildID: String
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

    /// Bump when the way builds are installed changes: older installs are set up again.
    /// 2: LiveContainer 3.8.0's layout, patching and ZSign.
    nonisolated static let patchRevision = 2
    private static let file = "bedrock-inapp.json"

    @Published private(set) var state = State()
    @Published private(set) var certificate: BedrockCertificate.Info?
    /// Builds being set up in the background, by build id.
    @Published private(set) var preparing: [String: TaskProgress] = [:]
    /// The next Play is a safe launch: no tweaks.
    var safeModeOnce = false
    private var prepareTasks: [String: Task<Void, Never>] = [:]

    private init() { load() }

    func load() {
        state = JSONStore.read(State.self, from: Self.file) ?? State()
        if !state.migratedToLiveContainerLayout { migrateToLiveContainerLayout() }
        state.installs.removeAll { !Files.exists(Self.home.appendingPathComponent($0.appPath).appendingPathComponent("Info.plist")) }
        state.tweaks.removeAll { !Files.exists(Self.home.appendingPathComponent($0.path)) }
        BedrockCertificate.migrateFromKeychain()
        refreshCertificate()
        collectSignInLog()
    }

    private func save() { JSONStore.write(state, to: Self.file) }

    private func refreshCertificate() {
        certificate = BedrockCertificate.storedInfo()
        state.certificateKey = BedrockCertificate.stored().map { Self.key(of: $0.data) }
    }

    // MARK: Paths (LiveContainer's: Documents/Applications, Documents/Data/Application, Documents/Tweaks)

    nonisolated static var home: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }
    nonisolated static var documents: URL { home.appendingPathComponent("Documents", isDirectory: true) }
    nonisolated static var applications: URL { documents.appendingPathComponent("Applications", isDirectory: true) }
    /// LiveContainer's global tweak folder (LC_GLOBAL_TWEAKS_FOLDER).
    nonisolated static var lcTweaks: URL { documents.appendingPathComponent("Tweaks", isDirectory: true) }
    nonisolated static let rootPath = "Library/Application Support/Blockintouch/Bedrock"
    nonisolated static var root: URL { home.appendingPathComponent(rootPath, isDirectory: true) }
    /// Where imported tweaks are kept (and signed); linked into Documents/Tweaks for each launch.
    nonisolated static var tweaksFolder: URL { root.appendingPathComponent("Tweaks", isDirectory: true) }
    /// Worlds and packs every version shares, when a version is set to share them.
    nonisolated static var sharedData: URL { root.appendingPathComponent("Shared/com.mojang", isDirectory: true) }

    /// LiveContainer's container folder name (LCDataUUID) for a version.
    nonisolated static func dataUUID(forBuildID id: String) -> String { Files.safeName(id) }

    nonisolated static func containerPath(forBuildID id: String) -> String {
        "Documents/Data/Application/" + dataUUID(forBuildID: id)
    }

    /// The version's home for Minecraft: Documents/games/com.mojang holds its worlds and packs.
    nonisolated static func container(forBuildID id: String) -> URL {
        home.appendingPathComponent(containerPath(forBuildID: id), isDirectory: true)
    }

    /// The folder in Documents/Applications ("selected" in LiveContainer).
    nonisolated static func bundleName(forBuildID id: String) -> String {
        IPAInspector.minecraftBundleID + "_" + Files.safeName(id) + ".app"
    }

    /// Earlier builds kept containers in Application Support: moved (not copied) into
    /// LiveContainer's place, once. Old patched copies of the game are removed; they're set up again.
    private func migrateToLiveContainerLayout() {
        let manager = FileManager.default
        let old = root.appendingPathComponent("Containers", isDirectory: true)
        for item in (try? manager.contentsOfDirectory(at: old, includingPropertiesForKeys: nil)) ?? [] {
            let target = Self.home.appendingPathComponent("Documents/Data/Application/" + item.lastPathComponent, isDirectory: true)
            guard !manager.fileExists(atPath: target.path) else { continue }
            try? manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try manager.moveItem(at: item, to: target) } catch {
                Log.error(.engines, "Minecraft data for \(item.lastPathComponent) couldn't be moved: \(error.localizedDescription)")
                return
            }
        }
        try? manager.removeItem(at: old)
        try? manager.removeItem(at: root.appendingPathComponent("Apps", isDirectory: true))
        state.installs.removeAll()
        state.timings.removeAll()
        state.migratedToLiveContainerLayout = true
        save()
    }

    private var root: URL { Self.root }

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

    /// LiveContainer needs JIT only when no certificate is imported (and never from iOS 26 on).
    var jitAvailable: Bool {
        if #available(iOS 26, *) { return false }
        return BTGuestJITEnabled()
    }

    func readiness(for build: BedrockBuild) -> EngineReadiness {
        let settings = settings(for: build.id)
        if certificate == nil || settings.signing == .jit {
            if #available(iOS 26, *) {
                return .needsSetup("Import your certificate in Builds: iOS 26 and later need it (LiveContainer's JIT-less mode).")
            }
            if certificate == nil && !jitAvailable {
                return .needsSetup("Import your signing certificate in Builds (or enable JIT for Blockintouch).")
            }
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
        try BedrockCertificate.save(data, password: password)
        refreshCertificate()
        save()
    }

    func removeCertificate() {
        BedrockCertificate.remove()
        refreshCertificate()
        save()
    }

    nonisolated static func key(of data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// blockintouch://certificate?… from SideStore. Returns a message for the launcher, or nil when
    /// the URL isn't one.
    func handle(_ url: URL) -> (ok: Bool, title: String, detail: String)? {
        guard url.scheme?.lowercased() == "blockintouch" else { return nil }
        // LiveContainer relaunches itself with <scheme>://livecontainer-relaunch: nothing to show.
        if url.host?.lowercased() == "livecontainer-relaunch" { return nil }
        guard url.host?.lowercased() == "certificate" else { return nil }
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

    // MARK: Setting a build up (LiveContainer's install, then patchExecAndSignIfNeed)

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

    /// Installs the build into Documents/Applications and has LiveContainer's code patch and sign it.
    func prepare(_ build: BedrockBuild, progress: (@Sendable (TaskProgress) -> Void)? = nil) async throws {
        let ipa = AppPaths.bedrockBuilds.appendingPathComponent(build.ipaFileName)
        let buildID = build.id
        let bundleName = Self.bundleName(forBuildID: build.id)
        let stamp = Self.stamp(of: build)
        let report: @Sendable (TaskProgress) -> Void = { [weak self] value in
            progress?(value)
            Task { @MainActor in if self?.preparing[buildID] != nil { self?.preparing[buildID] = value } }
        }
        preparing[build.id] = TaskProgress(title: "Setting up Minecraft", detail: "Starting", fraction: 0)
        defer { preparing[build.id] = nil }

        let unpacked = try await Task.detached(priority: .userInitiated) {
            try Self.unpack(ipa: ipa, bundleName: bundleName, progress: report)
        }.value

        report(TaskProgress(title: "Setting up Minecraft", detail: "Patching and signing (LiveContainer)", fraction: 0.8))
        try writeAppInfo(buildID: build.id, bundle: unpacked.app)
        // as LiveContainer's installIpaFile does for a newly installed app
        BTEnableSDKVersionSpoof(unpacked.app.path)
        try await Self.patchAndSign(unpacked.app, force: false)

        let install = Install(buildID: buildID, appPath: "Documents/Applications/" + bundleName,
                              executable: unpacked.executable, patchRevision: Self.patchRevision,
                              ipaStamp: stamp, urlSchemes: unpacked.schemes)
        state.installs.removeAll { $0.buildID == build.id }
        state.installs.append(install)
        save()
        try applyDataMode(forBuildID: build.id)
    }

    /// LCAppInfo patchExecAndSignIfNeed, off the main thread (it patches a large program).
    nonisolated static func patchAndSign(_ app: URL, force: Bool) async throws {
        let message: String? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                BTPatchAndSign(app.path, force) { success, error in
                    continuation.resume(returning: success ? nil : (error ?? "Signing failed."))
                }
            }
        }
        if let message {
            throw BlockintouchError.message(Self.signerMessage(message))
        }
    }

    nonisolated private static func signerMessage(_ text: String) -> String {
        switch text {
        case "lc.signer.noCertificateFoundErr": "No certificate is imported. Get it from SideStore in Builds."
        case "lc.signer.latestCertificateInvalidErr":
            "iOS doesn't accept the signature made with your certificate. Get the certificate from SideStore again (the one that installed Blockintouch)."
        default: text
        }
    }

    nonisolated private static func unpack(ipa: URL, bundleName: String,
                                           progress: @Sendable (TaskProgress) -> Void) throws -> (app: URL, executable: String, schemes: [String]) {
        let manager = FileManager.default
        let applications = AppPaths.ensure(Self.applications)
        let staging = applications.appendingPathComponent(".setup-" + UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        let title = "Setting up Minecraft"

        progress(TaskProgress(title: title, detail: "Unpacking", fraction: 0))
        let archive = try Zip.open(ipa)
        let members = Zip.files(archive)
        guard let plist = members.first(where: { member in
            let parts = member.path.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
        }) else { throw BlockintouchError.message("That isn't an iOS app (.ipa).") }
        let appFolder = String(plist.path.dropLast("Info.plist".count))   // "Payload/X.app/"
        let app = staging.appendingPathComponent(bundleName, isDirectory: true)
        try Zip.extract(members, under: appFolder, from: archive, to: app) { fraction in
            progress(TaskProgress(title: title, detail: "Unpacking", fraction: fraction * 0.75))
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

        let destination = applications.appendingPathComponent(bundleName, isDirectory: true)
        try? manager.removeItem(at: destination)
        try manager.moveItem(at: app, to: destination)
        return (destination, executable, schemes)
    }

    /// LCAppInfo.plist: what LiveContainer's app settings would write, from Minecraft settings.
    private func writeAppInfo(buildID: String, bundle: URL) throws {
        let settings = settings(for: buildID)
        let url = bundle.appendingPathComponent("LCAppInfo.plist")
        let info = NSMutableDictionary(contentsOf: url) ?? NSMutableDictionary()
        info["LCDataUUID"] = Self.dataUUID(forBuildID: buildID)
        info["hideLiveContainer"] = settings.hideBlockintouch
        info["dontSign"] = settings.signing == .jit
        info["LCSelectedLanguage"] = settings.language.isEmpty ? nil : settings.language
        if info["installationDate"] == nil { info["installationDate"] = Date() }
        try (info as NSDictionary).write(to: url)
        try applyBundleIdentifier(bundle, info: info, useHost: settings.useBlockintouchBundleID)
    }

    /// LCAppInfo setDoUseLCBundleId.
    private func applyBundleIdentifier(_ bundle: URL, info: NSMutableDictionary, useHost: Bool) throws {
        let plistURL = bundle.appendingPathComponent("Info.plist")
        guard let plist = NSMutableDictionary(contentsOf: plistURL) else { return }
        let appInfoURL = bundle.appendingPathComponent("LCAppInfo.plist")
        if useHost, info["doUseLCBundleId"] as? Bool != true {
            info["doUseLCBundleId"] = true
            info["LCOrignalBundleIdentifier"] = plist["CFBundleIdentifier"]
            plist["CFBundleIdentifier"] = Bundle.main.bundleIdentifier
        } else if !useHost, info["doUseLCBundleId"] as? Bool == true {
            info["doUseLCBundleId"] = false
            if let original = info["LCOrignalBundleIdentifier"] { plist["CFBundleIdentifier"] = original }
            info.removeObject(forKey: "LCOrignalBundleIdentifier")
        } else {
            return
        }
        try plist.write(to: plistURL)
        try info.write(to: appInfoURL)
    }

    func removeInstall(for build: BedrockBuild) {
        prepareTasks[build.id]?.cancel()
        if let install = state.installs.first(where: { $0.buildID == build.id }) {
            let folder = Self.home.appendingPathComponent(install.appPath)
            if folder.path.hasPrefix(Self.applications.path) { try? FileManager.default.removeItem(at: folder) }
        }
        try? FileManager.default.removeItem(at: Self.lcTweaks.appendingPathComponent(Self.tweakFolderName(forBuildID: build.id)))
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

    /// Imports a .dylib, a .framework, or a .zip holding them, and signs it with the certificate
    /// (LiveContainer's signFilesWithZSign).
    func importTweak(_ source: URL, buildID: String?) async throws -> [Tweak] {
        let key = certificate == nil ? nil : state.certificateKey
        let added = try await Task.detached(priority: .userInitiated) { () throws -> [Tweak] in
            try Files.reading(source) { readable in
                try Self.placeTweaks(from: readable, buildID: buildID)
            }
        }.value
        var signed: [Tweak] = []
        for var tweak in added {
            let outcome = await TweakSigning.prepare(tweak, at: Self.home.appendingPathComponent(tweak.path), certificateKey: key)
            if outcome.problem == nil, key != nil {
                tweak.signedKey = key
                tweak.signedHash = outcome.hash
            }
            signed.append(tweak)
        }
        state.tweaks += signed
        save()
        return signed
    }

    nonisolated private static func placeTweaks(from source: URL, buildID: String?) throws -> [Tweak] {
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
        return found.map { url in
            Tweak(name: url.lastPathComponent, path: String(url.path.dropFirst(home.path.count + 1)), buildID: buildID)
        }
    }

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

    /// A framework's executable (CFBundleExecutable, else its name).
    nonisolated static func frameworkProgram(_ framework: URL) -> URL {
        let info = NSDictionary(contentsOf: framework.appendingPathComponent("Info.plist"))
        let name = info?["CFBundleExecutable"] as? String ?? framework.deletingPathExtension().lastPathComponent
        return framework.appendingPathComponent(name)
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

    /// The version's tweak folder inside Documents/Tweaks (LiveContainer's LCTweakFolder).
    nonisolated static func tweakFolderName(forBuildID id: String) -> String {
        "Blockintouch-" + Files.safeName(id)
    }

    /// Links the enabled tweaks, in order, into the version's folder in Documents/Tweaks, where
    /// LiveContainer's TweakLoader loads them. Returns the folder's name, or nil when none load.
    private func linkTweaks(_ paths: [String], buildID: String) throws -> String? {
        let manager = FileManager.default
        let name = Self.tweakFolderName(forBuildID: buildID)
        let folder = Self.lcTweaks.appendingPathComponent(name, isDirectory: true)
        try? manager.removeItem(at: folder)
        guard !paths.isEmpty else { return nil }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        // TweakLoader loads a folder's entries in the order the file system lists them: numbered names
        for (index, path) in paths.enumerated() {
            let target = Self.home.appendingPathComponent(path)
            let link = folder.appendingPathComponent(String(format: "%02d-", index + 1) + target.lastPathComponent)
            try manager.createSymbolicLink(at: link, withDestinationURL: target)
        }
        return name
    }

    // MARK: Play (LiveContainer's Run)

    /// Selects the build and relaunches Blockintouch into Minecraft. Doesn't come back.
    /// `safeMode` starts it with every tweak off.
    func launch(_ build: BedrockBuild, safeMode: Bool = false, progress: (TaskProgress) -> Void) async throws {
        let safeMode = safeMode || safeModeOnce
        safeModeOnce = false
        guard let install = state.installs.first(where: { $0.buildID == build.id }),
              FileManager.default.fileExists(atPath: Self.home.appendingPathComponent(install.appPath).path) else {
            throw BlockintouchError.message("Set Minecraft \(build.version) up in Builds first.")
        }
        let settings = settings(for: build.id)
        let app = Self.home.appendingPathComponent(install.appPath, isDirectory: true)

        // LiveContainer checks the signature before every run and signs again only when iOS
        // refuses it (a new certificate): patchExecAndSignIfNeed.
        progress(TaskProgress(title: "Starting Minecraft", detail: "Checking its signature"))
        try writeAppInfo(buildID: build.id, bundle: app)
        try await Self.patchAndSign(app, force: false)

        let tweakPaths = try await tweaksForLaunch(build.id, safeMode: safeMode || !settings.tweaksEnabled)
        if let skipped = TweakSigning.peekProblems() {
            progress(TaskProgress(title: "Starting without some tweaks", detail: skipped))
            try? await Task.sleep(for: .seconds(4))
        }
        let appInfoURL = app.appendingPathComponent("LCAppInfo.plist")
        if let info = NSMutableDictionary(contentsOf: appInfoURL) {
            info["LCTweakFolder"] = try linkTweaks(tweakPaths, buildID: build.id)
            info["lastLaunched"] = Date()
            try info.write(to: appInfoURL)
        }

        _ = AppPaths.ensure(Self.lcTweaks) // where LiveContainer links its TweakLoader
        // the container and its LCContainerInfo.plist (keychain group), as LiveContainer keeps them
        let container = AppPaths.ensure(Self.container(forBuildID: build.id))
        try applyDataMode(forBuildID: build.id)
        let containerInfoURL = container.appendingPathComponent("LCContainerInfo.plist")
        let containerInfo = NSMutableDictionary(contentsOf: containerInfoURL) ?? NSMutableDictionary()
        containerInfo["name"] = "Minecraft " + build.version
        containerInfo["keychainGroupId"] = keychainSlot(for: build.id)
        try containerInfo.write(to: containerInfoURL)

        state.lastPlayed = build.id
        save()

        progress(TaskProgress(title: "Starting Minecraft", detail: "Blockintouch reopens into the game"))
        let defaults = UserDefaults.standard
        defaults.set(install.bundleName, forKey: "selected")
        defaults.set(Self.dataUUID(forBuildID: build.id), forKey: "selectedContainer")
        defaults.synchronize()
        _ = LCSharedUtils.launchToGuestApp()
        // the process ends here; if iOS takes a moment, keep the progress up
        try? await Task.sleep(for: .seconds(10))
        defaults.removeObject(forKey: "selected")
        defaults.removeObject(forKey: "selectedContainer")
        throw BlockintouchError.message("Blockintouch didn't reopen. Close it from the app switcher and open it again.")
    }

    /// Enabled tweaks for this version, in order, signed with the current certificate. One that can't
    /// be signed is left out, and the player is told which and why.
    private func tweaksForLaunch(_ buildID: String, safeMode: Bool) async throws -> [String] {
        TweakSigning.remember(problems: [])
        guard !safeMode else { return [] }
        let chosen = tweaks(for: buildID).filter(\.enabled)
        guard certificate != nil, !chosen.isEmpty else { return chosen.map(\.path) }
        let key = state.certificateKey
        var paths: [String] = [], problems: [String] = []
        for tweak in chosen {
            let outcome = await TweakSigning.prepare(tweak, at: Self.home.appendingPathComponent(tweak.path), certificateKey: key)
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

    /// Minecraft's URL schemes. LiveContainer registers none of a guest's own schemes, and neither
    /// does Blockintouch: Xbox sign-in answers inside the game's own sign-in sheet.
    func missingURLSchemes(for build: BedrockBuild) -> [String] { [] }

    // MARK: Self-test

    @Published private(set) var selfTestRunning = false

    /// LiveContainer's JIT-less diagnose plus what Minecraft needs (see BedrockSelfTest.swift).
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

    /// Why the last game didn't start or stopped (LiveContainer keeps it in "error"), once.
    func takeLastError() -> String? {
        let defaults = UserDefaults.standard
        guard let text = defaults.string(forKey: "error"), !text.isEmpty else { return nil }
        defaults.removeObject(forKey: "error")
        Log.error(.engines, "Minecraft: " + text)
        return text
    }

    /// The game's notes about Xbox sign-in (GuestBoot/BTLiveContainer.m), into Blockintouch's log.
    private func collectSignInLog() {
        let url = Self.home.appendingPathComponent(BTSignInLogPath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: url)
        for line in text.split(separator: "\n") { Log.info(.engines, "Bedrock sign-in: " + line) }
    }

    // MARK: Crashes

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

    static func reportURL(_ report: CrashReport) -> URL {
        AppPaths.documents.appendingPathComponent("Logs", isDirectory: true).appendingPathComponent(report.file)
    }
}
