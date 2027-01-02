// The orchestrator: owns the stores and engines, and runs launches, imports and sign-in.

import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class LauncherModel: ObservableObject {
    struct Launch: Equatable {
        var profileID: UUID
        var progress: TaskProgress
        var cancelling = false
    }

    let profileStore: ProfileStore
    let settingsStore: SettingsStore
    let accounts: AccountService
    let bedrock: BedrockLibrary
    let horizon: HorizonResources
    let webBuilds: WebBuildLibrary
    let content: ContentLibrary
    let catalog: JavaCatalog
    let network = NetworkMonitor()
    let log = LauncherActivityLog()
    let inbox = LauncherInbox()
    private let engines: [EngineKind: GameEngine]

    @Published var page: LauncherPage = .play
    @Published var edition: GameEdition {
        didSet { UserDefaults.standard.set(edition.rawValue, forKey: Self.editionKey) }
    }
    @Published private(set) var selectedProfileIDs: [String: String]
    @Published var sheet: LauncherSheet?
    @Published var alert: LauncherAlert?
    @Published var launch: Launch?
    /// The running import or export, if any.
    @Published var working: TaskProgress?
    @Published var importRequest: LauncherImport?
    @Published var importerShown = false
    /// A file opened from Files or AirDrop that could be more than one thing.
    @Published var openedFile: URL?
    @Published private(set) var signingIn = false
    @Published var onboardingShown: Bool
    /// Files waiting in the Documents/Import drop folder.
    @Published private(set) var dropped: [URL] = []
    /// Bumped whenever something on disk may have changed, so pages look again.
    @Published var revision = 0
    /// Horizon's game files are downloading.
    @Published private(set) var downloading = false
    private var downloadTask: Task<Void, Never>?

    private static let editionKey = "launcherEdition"
    private static let selectionKey = "launcherSelectedProfiles"
    private static let onboardingKey = "onboardingCompleted.v1"
    private static let sessionKey = "launcherPlaySession"
    private static let importedKey = "launcherImportedDrops"

    /// A game being played, for playtime.
    private struct PlaySession: Codable {
        var profileID: UUID
        /// Horizon runs inside this app, so its time counts while we are in front; handed-off games count while away.
        var inApp: Bool
        var since: Date?
    }

    private var playSession: PlaySession? {
        didSet {
            if let playSession, let data = try? JSONEncoder().encode(playSession) {
                UserDefaults.standard.set(data, forKey: Self.sessionKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.sessionKey)
            }
        }
    }
    private var launchTask: Task<Void, Never>?
    private var launchToken = 0
    private var workToken = 0
    private var signInTask: Task<Void, Never>?
    private var signInToken = 0
    private var subscriptions: Set<AnyCancellable> = []
    private var observers: [NSObjectProtocol] = []

    init() {
        let profileStore = ProfileStore()
        let settingsStore = SettingsStore()
        let accounts = AccountService(settings: settingsStore)
        let bedrock = BedrockLibrary()
        let horizon = HorizonResources()
        self.profileStore = profileStore
        self.settingsStore = settingsStore
        self.accounts = accounts
        self.bedrock = bedrock
        self.horizon = horizon
        content = ContentLibrary()
        catalog = JavaCatalog()
        engines = EngineFactory.make(accounts: accounts, bedrock: bedrock, horizon: horizon, settings: settingsStore)
        webBuilds = WebBuildLibrary.shared

        let defaults = UserDefaults.standard
        edition = defaults.string(forKey: Self.editionKey).flatMap(GameEdition.init(rawValue:)) ?? .bedrock
        selectedProfileIDs = defaults.dictionary(forKey: Self.selectionKey) as? [String: String] ?? [:]
        onboardingShown = !defaults.bool(forKey: Self.onboardingKey)

        // the stores are separate objects: a change in any of them redraws the launcher
        forward(profileStore)
        forward(settingsStore)
        forward(accounts)
        forward(bedrock)
        forward(horizon)
        forward(catalog)
        forward(inbox)
        forward(webBuilds)
        connectWeb()
        forward(network)
        accounts.network = network

        load()
        watchAppState()
    }

    /// Once, on a device below what we recommend. Nothing is turned off.
    private func adviseOnDevice() {
        let key = "deviceAdviceShown"
        guard alert == nil, !UserDefaults.standard.bool(forKey: key), let warning = DeviceAdvice.current else { return }
        UserDefaults.standard.set(true, forKey: key)
        log.append("Device below the recommended: " + JITService.hardware)
        alert = LauncherAlert(title: "This device may struggle", message: warning,
                              symbol: "exclamationmark.triangle.fill", actions: [.init(title: "Got it")])
    }

    private func forward<Object: ObservableObject>(_ object: Object) where Object.ObjectWillChangePublisher == ObservableObjectPublisher {
        object.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &subscriptions)
    }

    // MARK: - Loading

    private func load() {
        Log.appStarted()
        _ = AppPaths.ensure(AppPaths.inbox)
        settingsStore.load()
        profileStore.load()
        accounts.load()
        bedrock.load()
        horizon.load()
        scanInbox()
        recoverPlaySession()
        log.append("Blockintouch ready. \(profileStore.profiles.count) installations, \(bedrock.builds.count) Bedrock builds.")
        SystemCrashReports.shared.start()
        if let report = ClassicSession.recover() {
            log.append(report.title)
            var actions: [LauncherAlert.Action] = [.init(title: "OK")]
            if let profile = profileStore.profiles.first(where: { $0.id == report.profileID }) {
                actions.append(.init(title: "Crash help") { [weak self] in self?.open(.crash(profile.id)) })
            }
            actions.append(.init(title: "Share log") { [weak self] in
                self?.sheet = .share(Log.directory.appendingPathComponent("blockintouch.log"))
            })
            alert = LauncherAlert(title: report.title, message: report.message, actions: actions)
        }
        reportLoaderInstall()
        PackInstaller.removeLeftovers()
        EmbeddedGeode.returned = { [weak self] in self?.javaGaveUp() }
        adviseOnDevice()
        if let error = BedrockRuntime.shared.takeLastError() {
            inbox.post(.warning, "Minecraft stopped", error)
            log.append("Minecraft: " + error)
        }
        if let skipped = TweakSigning.takeProblems() {
            inbox.post(.warning, "Tweaks were skipped", skipped)
            log.append("Tweaks skipped: " + skipped)
        }
        // start the browser engine now if a Java (Web) installation is up next
        if let profile = selectedProfile(for: .java) { prewarmWeb(profile) }
    }

    /// Back in front: files may have arrived through Files, and JIT or LiveContainer may have changed.
    func refresh() {
        guard working == nil, launch == nil else { return }
        bedrock.load()
        horizon.load()
        scanInbox()
        revision += 1
    }

    func scanInbox() {
        let found = (try? FileManager.default.contentsOfDirectory(at: AppPaths.inbox, includingPropertiesForKeys: nil,
                                                                  options: [.skipsHiddenFiles])) ?? []
        let done = Set(UserDefaults.standard.stringArray(forKey: Self.importedKey) ?? [])
        dropped = found.filter { !done.contains(Self.dropKey($0)) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private static func dropKey(_ url: URL) -> String {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return url.lastPathComponent + "|" + String(Int(modified?.timeIntervalSince1970 ?? 0))
    }

    /// The file stays where the player put it; it is just not offered again.
    private func rememberImported(_ url: URL) {
        let folder = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard folder == AppPaths.inbox.resolvingSymlinksInPath().path else { return }
        var done = UserDefaults.standard.stringArray(forKey: Self.importedKey) ?? []
        done.append(Self.dropKey(url))
        UserDefaults.standard.set(Array(done.suffix(200)), forKey: Self.importedKey)
    }

    // MARK: - Settings

    var settings: LauncherSettings { settingsStore.settings }

    func updateSettings(_ change: (inout LauncherSettings) -> Void) {
        var next = settingsStore.settings
        change(&next)
        guard next != settingsStore.settings else { return }
        settingsStore.settings = next
        settingsStore.save()
    }

    func setting<Value>(_ keyPath: WritableKeyPath<LauncherSettings, Value>) -> Binding<Value> {
        Binding(get: { self.settingsStore.settings[keyPath: keyPath] },
                set: { value in self.updateSettings { $0[keyPath: keyPath] = value } })
    }

    func look(compact: Bool, contentWidth: CGFloat) -> LauncherLook {
        LauncherLook(accent: LauncherAccent(rawValue: settings.theme) ?? .green,
                     classic: settings.classicLook,
                     scale: CGFloat(min(1.4, max(1, settings.uiScale))),
                     compact: compact,
                     contentWidth: contentWidth)
    }

    // MARK: - Profiles

    var profiles: [GameProfile] { profileStore.profiles }

    /// Most recently used first.
    func profiles(for edition: GameEdition) -> [GameProfile] {
        profileStore.profiles.filter { $0.edition == edition }
            .sorted { ($0.lastPlayed ?? $0.created) > ($1.lastPlayed ?? $1.created) }
    }

    func selectedProfile(for edition: GameEdition) -> GameProfile? {
        let list = profiles(for: edition)
        return list.first { $0.id.uuidString == selectedProfileIDs[edition.rawValue] } ?? list.first
    }

    var selectedProfile: GameProfile? { selectedProfile(for: edition) }

    func select(_ profile: GameProfile) {
        selectedProfileIDs[profile.edition.rawValue] = profile.id.uuidString
        UserDefaults.standard.set(selectedProfileIDs, forKey: Self.selectionKey)
        edition = profile.edition
        prewarmWeb(profile)
    }

    func save(_ profile: GameProfile, isNew: Bool) {
        if isNew {
            profileStore.add(profile)
            inbox.post(.success, "Installation created", profile.name + " · " + profile.launcherVersionText)
        } else {
            profileStore.update(profile)
        }
        select(profile)
        log.append((isNew ? "Created " : "Saved ") + profile.name + " (" + profile.launcherSubtitle + ")")
    }

    func duplicate(_ profile: GameProfile) {
        var copy = profile
        copy.id = UUID()
        copy.name = profile.name + " copy"
        copy.created = Date()
        copy.lastPlayed = nil
        copy.playSeconds = 0
        let source = AppPaths.instance(profile), destination = AppPaths.instance(copy)
        let finished = copy
        Task {
            let failure: String? = await Task.detached(priority: .userInitiated) { () -> String? in
                let files = FileManager.default
                guard files.fileExists(atPath: source.path) else { return nil }
                do {
                    try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try files.copyItem(at: source, to: destination)
                    return nil
                } catch { return error.localizedDescription }
            }.value
            profileStore.add(finished)
            if finished.engine == .web {
                await copyWebSaves(from: profile, to: finished)
            } else if let failure {
                inbox.post(.warning, "Duplicated without files", failure)
            } else {
                inbox.post(.success, "Installation duplicated", finished.name)
            }
        }
    }

    func confirmDelete(_ profile: GameProfile) {
        if profile.engine == .web { return confirmDeleteWeb(profile) }
        let files = profile.edition == .java
        let flame = profile.engine == .flame
        var actions = [LauncherAlert.Action(title: files ? "Delete, keep worlds" : "Delete installation", destructive: true) { [weak self] in
            self?.delete(profile, deleteFiles: false)
        }]
        if files {
            actions.append(.init(title: "Delete with worlds", destructive: true) { [weak self] in
                self?.delete(profile, deleteFiles: true)
            })
        }
        actions.append(.init(title: "Cancel"))
        alert = LauncherAlert(title: "Delete " + profile.name + "?",
                              message: flame
                                  ? "Flame keeps its own worlds and mods: those are not touched. Any files Blockintouch has for this installation can stay in Files, or be deleted with it."
                                  : files
                                  ? "Its worlds, packs and mods can stay in Files, or be deleted with it. Deleted files cannot be brought back."
                                  : "The imported build and Minecraft’s own worlds are not touched.",
                              symbol: "trash.fill", actions: actions)
    }

    func delete(_ profile: GameProfile, deleteFiles: Bool) {
        profileStore.delete(profile, deleteFiles: deleteFiles)
        inbox.post(.info, "Installation deleted", profile.name)
        revision += 1
    }

    // MARK: - Play

    func readiness(for profile: GameProfile) -> EngineReadiness {
        guard let engine = engines[profile.engine] else {
            return .unavailable(profile.engine.title + " is not part of this build of Blockintouch.")
        }
        return engine.readiness(for: profile)
    }

    /// Whether Play must send the player to sign in first.
    func needsJavaAccount(_ profile: GameProfile) -> Bool {
        guard let account = accounts.account(for: profile) else {
            return profile.engine == .horizon || profile.engine == .geode || (profile.engine == .amethyst && EmbeddedJava.active)
        }
        return switch profile.engine {
        case .horizon: !accounts.canPlayJava(account)
        case .amethyst: EmbeddedJava.active && !accounts.canPlayJava(account)
        // Crystall takes only the Microsoft account that owns the game itself
        case .geode: account.isOffline || !accounts.canPlayJava(account)
        // Flame signs in by itself: Blockintouch's accounts never go to it
        case .bedrockIPA, .flame, .web: false
        }
    }

    /// Takes the player to whatever makes a profile playable.
    func fixSetup(for profile: GameProfile) {
        select(profile)
        switch profile.engine {
        case .bedrockIPA:
            // a missing or unknown build is fixed in the editor; anything else (LiveContainer) in Builds
            if !bedrock.builds.isEmpty && !bedrock.builds.contains(where: { $0.id == profile.version }) {
                sheet = .editor(profile, profile.engine)
            } else {
                page = .builds
            }
        case .horizon:
            if needsJavaAccount(profile) {
                chooseAccount(for: profile)
            } else {
                page = .library
            }
        case .geode:
            if needsJavaAccount(profile) { chooseAccount(for: profile) } else { sheet = .editor(profile, profile.engine) }
        case .amethyst:
            sheet = .classicHelp
        case .flame:
            sheet = FlameApp.problem(profile) == nil && !FlameApp.available ? .flameHelp : .editor(profile, profile.engine)
        case .web:
            if webBuilds.builds.isEmpty {
                page = .library
            } else {
                sheet = .editor(profile, profile.engine)
            }
        }
    }

    private func chooseAccount(for profile: GameProfile) {
        if accounts.selected == nil {
            signIn()
        } else if accounts.override(for: profile) != nil {
            // the installation's own account is changed in its settings
            sheet = .editor(profile, profile.engine)
        } else {
            page = .accounts
        }
    }

    // MARK: - Account

    /// Back in front: renew the app account's sign-in quietly.
    func renewAccount() {
        guard launch == nil, !HorizonRuntime.started else { return }
        Task {
            if let account = await accounts.refreshSilently() { noticeSingleplayerOnly(account) }
        }
    }

    private func noticeSingleplayerOnly(_ account: MinecraftAccount) {
        inbox.post(.info, "Singleplayer only for now",
                   "Couldn’t renew the sign-in for \(account.name). Singleplayer still works; servers need it. "
                       + "If this keeps happening, sign in again in Accounts.")
    }

    /// How Java should get JIT: the settings' choice, or what the player picked when asked.
    enum JITRoute { case automatic, builtIn, stikDebug, stikDebugAttached, sideStore }

    func play(_ profile: GameProfile, jit: JITRoute = .automatic) {
        guard launch == nil else { return }
        guard working == nil else {
            inbox.post(.info, "One moment", "Wait for the current import to finish.")
            return
        }
        guard !PackInstaller.busy else {
            inbox.post(.info, "One moment", "A modpack is installing. Wait for it, or cancel it.")
            return
        }
        guard !ContentJobs.shared.contains(Self.fittingJob(profile)) else {
            inbox.post(.info, "One moment", "Its mods are being changed. Wait for that, or cancel it.")
            return
        }
        select(profile)
        guard let engine = engines[profile.engine] else {
            fail("Can’t start this game", profile.engine.title + " is not part of this build of Blockintouch.")
            return
        }
        switch engine.readiness(for: profile) {
        case .unavailable(let reason):
            fail("Not available on this device", reason)
        case .needsSetup(let reason):
            alert = LauncherAlert(title: "One thing to set up", message: reason, symbol: "wrench.and.screwdriver.fill", actions: [
                .init(title: "Fix it") { [weak self] in self?.fixSetup(for: profile) },
                .init(title: "Not now")
            ])
        case .ready:
            if needsJavaAccount(profile) {
                alert = LauncherAlert(title: "Sign in to play Java Edition",
                                      message: profile.engine == .geode && accounts.account(for: profile)?.isOffline == true
                                          ? "Geode doesn’t play with offline accounts. Choose the Microsoft account that owns Minecraft: Java Edition."
                                          : "\(profile.engine.title) needs a Microsoft account that owns Minecraft: Java Edition.",
                                      symbol: "person.crop.circle.badge.exclamationmark", actions: [
                    .init(title: "Sign in with Microsoft") { [weak self] in self?.signIn() },
                    .init(title: "Choose an account") { [weak self] in self?.chooseAccount(for: profile) },
                    .init(title: "Cancel")
                ])
            } else if needsDownload(profile) && !Self.downloadConfirmed {
                confirmFirstDownload { [weak self] in self?.play(profile) }
            } else {
                start(profile, with: engine, jit: jit)
            }
        }
    }

    private func start(_ profile: GameProfile, with engine: GameEngine, jit: JITRoute) {
        launchToken += 1
        let token = launchToken
        launch = Launch(profileID: profile.id, progress: TaskProgress(title: "Getting ready", detail: profile.name))
        setAwake(true)
        log.append("Starting " + profile.name + " with " + profile.engine.title)
        launchTask = Task { [weak self] in
            guard let self else { return }
            do {
                // mods made for another Minecraft or loader would stop the game at its start
                let mismatch = await modsThatDontFit(profile)
                guard token == launchToken else { return }
                try Task.checkCancellation()
                if let mismatch {
                    launch = nil
                    launchTask = nil
                    setAwake(false)
                    askAboutMods(mismatch, for: profile, jit: jit)
                    return
                }
                // Java can't run without JIT: stop here, before anything else, and say how to get it
                if JITService.wants(profile) && !EmbeddedJava.jitEnabled {
                    let on = try await turnOnJIT(jit, for: profile, token: token)
                    guard token == launchToken else { return }
                    if !on {
                        launch = nil
                        launchTask = nil
                        setAwake(false)
                        askForJIT(profile)
                        return
                    }
                } else if JITService.wants(profile) && jit == .stikDebugAttached {
                    // JIT is on already, but the player wants StikDebug to stay attached
                    _ = try await turnOnJIT(jit, for: profile, token: token)
                    guard token == launchToken else { return }
                }
                // the debugger flag alone isn't enough: Java dies without code memory
                if JITService.wants(profile) && JITService.shared.testCodeMemory() == false {
                    launch = nil
                    launchTask = nil
                    setAwake(false)
                    askForWorkingJIT(profile, triedStikDebug: jit == .stikDebugAttached)
                    return
                }
                if needsDownload(profile) {
                    report(TaskProgress(title: "Downloading Minecraft", detail: profile.version), token: token)
                    try await fetchHorizon()
                }
                var session: GameSession?
                // Horizon and the built-in Javas take the session; the Amethyst app signs in by itself
                if profile.engine == .horizon || profile.engine == .geode || (profile.engine == .amethyst && EmbeddedJava.active),
                   let account = accounts.account(for: profile) {
                    report(TaskProgress(title: "Signing in", detail: account.name), token: token)
                    session = try await accounts.session(for: account)
                    accounts.remember(account, for: profile.engine)
                    if session?.isOffline == true && !account.isOffline && network.isOnline {
                        noticeSingleplayerOnly(account)
                    }
                }
                try Task.checkCancellation()
                beginPlaySession(profile)
                LaunchBreadcrumb.begin(profile)
                try await engine.launch(profile, session: session, progress: { [weak self] value in
                    // engines report from the main thread; apply at once so it shows before a long step
                    if Thread.isMainThread {
                        MainActor.assumeIsolated { self?.report(value, token: token) }
                    } else {
                        Task { @MainActor in self?.report(value, token: token) }
                    }
                })
                guard token == launchToken else { return }
                ChunkyHaptics.success()
                if profile.engine != .horizon && profile.engine != .web { LaunchBreadcrumb.finish(.handedOff) }
                log.append(profile.name + " started.")
                switch profile.engine {
                case .bedrockIPA:
                    inbox.post(.success, BedrockRuntime.shared.runsInApp ? "Minecraft is starting" : "Opened in LiveContainer",
                               profile.name)
                case .geode where JavaLoaders.installing, .amethyst where JavaLoaders.installing:
                    playSession = nil
                    inbox.post(.info, "Installing " + JavaLoaders.title(profile.loader ?? ""),
                               "Blockintouch closes when it’s done. Open it again and press Play.")
                case .geode: inbox.post(.success, "Minecraft is starting", profile.name)
                case .amethyst where EmbeddedJava.active: inbox.post(.success, "Minecraft is starting", profile.name)
                case .amethyst: inbox.post(.success, "Opened Amethyst", "Choose \(profile.version) there and press Play.")
                case .flame:
                    inbox.post(.success, "Opened Flame", FlameApp.inLiveContainer
                               ? "If Flame was already open and nothing changed, close it there and press Play again."
                               : profile.name)
                case .horizon:
                    // launch returns just before Horizon takes over: leave the screen awake for the game
                    launch = nil
                    launchTask = nil
                    return
                case .web:
                    // the game's screen is up; webGameClosed() ends the session
                    LaunchBreadcrumb.finish(.launched)
                    launch = nil
                    launchTask = nil
                    return
                }
            } catch is CancellationError {
                if token == launchToken { playSession = nil; LaunchBreadcrumb.finish(.cancelled) }
            } catch {
                guard token == launchToken else { return }
                playSession = nil
                LaunchBreadcrumb.finish(.failed)
                if let needs = error as? ClassicDownloader.NeedsGeode, EmbeddedGeode.included {
                    offerGeode(profile, needs)
                } else if error is JavaLoaders.NeedsOptiFine {
                    sheet = .optifine(profile)
                } else if let aside = error as? GeodeEngine.SetsModsAside {
                    askToSetAside(aside.files, for: profile)
                } else if !Task.isCancelled {
                    fail("Minecraft didn’t start", error.localizedDescription)
                }
            }
            guard token == launchToken else { return }
            launch = nil
            launchTask = nil
            setAwake(false)
        }
    }

    // MARK: - JIT

    /// Turns JIT on for this launch. False when it is still off.
    private func turnOnJIT(_ route: JITRoute, for profile: GameProfile, token: Int) async throws -> Bool {
        let service = JITService.shared
        let title = "Turning on JIT"
        switch route {
        case .automatic, .builtIn:
            service.refresh()
            if (route == .builtIn || settings.jitAutoEnable) && service.canTryBuiltIn {
                report(TaskProgress(title: title, detail: "Built in, through LocalDevVPN"), token: token)
                _ = await service.enable { [weak self] text in
                    self?.report(TaskProgress(title: title, detail: text), token: token)
                }
                if !service.isOn, let last = service.last { log.append("JIT: " + last.title) }
            }
        case .stikDebugAttached:
            report(TaskProgress(title: title, detail: "Asking StikDebug to stay attached"), token: token)
            EmbeddedJava.exportJITScript()
            if await service.openStikDebugToStayAttached() {
                report(TaskProgress(title: "Waiting for StikDebug",
                                    detail: "Come back when it has attached. It needs “Always Run Scripts” on in its settings."),
                       token: token)
                for _ in 0..<300 where !(JITService.debuggerAttached && EmbeddedJava.jitEnabled) {
                    try await Task.sleep(nanoseconds: 300_000_000)
                }
            }
        case .stikDebug, .sideStore:
            let stik = route == .stikDebug
            report(TaskProgress(title: title, detail: stik ? "Asking StikDebug" : "Opening SideStore"), token: token)
            let opened: Bool
            if stik {
                EmbeddedJava.exportJITScript()
                // asking Classic Java's engine loads it, and then Geode couldn't be
                let needsScript = profile.engine == .geode ? JITService.hasTXM : EmbeddedJava.needsJITScript
                let script = needsScript ? try? Data(contentsOf: EmbeddedJava.jitScriptURL) : nil
                opened = await JITService.openStikDebug(script: script)
            } else {
                opened = await JITService.openSideStore()
            }
            if opened {
                report(TaskProgress(title: "Waiting for JIT", detail: stik
                                    ? "Come back when StikDebug has turned JIT on"
                                    : "In SideStore, long-press Blockintouch in My Apps and choose Enable JIT"), token: token)
                while !EmbeddedJava.jitEnabled { try await Task.sleep(nanoseconds: 300_000_000) }
            }
        }
        try Task.checkCancellation()
        return EmbeddedJava.jitEnabled
    }

    /// The launch stopped because JIT is off: every way to turn it on, one tap away.
    private func askForJIT(_ profile: GameProfile) {
        let service = JITService.shared
        service.refresh()
        let builtIn = !JITService.hasTXM && JITKit.included
        let paired = service.pairingKind != nil || PairingStore.bundled != nil
        var message = "Java can’t run without JIT, so Minecraft wasn’t started. "
        if JITService.hasTXM {
            message += "This iPad needs StikDebug to turn JIT on."
        } else if builtIn && !paired {
            message += "Import a pairing file for this iPad (from SideStore, StikDebug or iloader) and turn on "
                + "LocalDevVPN, or turn JIT on with StikDebug or SideStore."
        } else if let last = service.last, !last.ok {
            message += last.title + ". " + last.detail
        } else {
            message += "Turn JIT on, then Java starts."
        }
        var actions: [LauncherAlert.Action] = []
        if builtIn {
            if paired {
                actions.append(.init(title: "Try again") { [weak self] in self?.play(profile, jit: .builtIn) })
            }
            actions.append(.init(title: paired ? "Import another pairing file" : "Import pairing file") { [weak self] in
                self?.requestImport(.pairing(then: profile))
            })
            if !paired && JITService.sideStoreInstalled {
                actions.append(.init(title: "Use SideStore’s pairing file") {
                    Task { await JITService.askSideStoreForPairing() }
                })
            }
        }
        if JITService.stikDebugInstalled {
            actions.append(.init(title: "Turn on with StikDebug") { [weak self] in self?.play(profile, jit: .stikDebug) })
        }
        if JITService.sideStoreInstalled {
            actions.append(.init(title: "Turn on with SideStore") { [weak self] in self?.play(profile, jit: .sideStore) })
        }
        if profile.engine == .geode && !GeodeSettings.shared.withoutJIT && GeodeSettings.canPlayWithoutJIT(profile.version) {
            message += " Geode can also play \(profile.version) without JIT, slowly."
            actions.append(.init(title: "Play without JIT") { [weak self] in
                GeodeSettings.shared.withoutJIT = true
                self?.play(profile)
            })
        }
        actions.append(.init(title: "Cancel"))
        Log.notice(.jit, "\(profile.engine.title) not started: JIT is off")
        alert = LauncherAlert(title: "Turn on JIT first", message: message, symbol: "bolt.slash.fill", actions: actions)
    }

    /// The debugger flag is set but code memory fails: Java would end without a word, so it isn't
    /// started.
    private func askForWorkingJIT(_ profile: GameProfile, triedStikDebug: Bool) {
        var message = "JIT is on, but this iPad didn’t let Blockintouch run the code it wrote, so Minecraft wasn’t started "
            + "(Java would have closed the app). "
        var actions: [LauncherAlert.Action] = []
        if JITService.stikDebugInstalled {
            message += "StikDebug can keep its debugger attached and map the memory for Java instead: turn on "
                + "“Always Run Scripts” in StikDebug’s settings first."
            if triedStikDebug { message += " Last time it didn’t stay attached." }
            actions.append(.init(title: "Use StikDebug") { [weak self] in self?.play(profile, jit: .stikDebugAttached) })
        } else {
            message += "Install StikDebug, which can keep its debugger attached, then press Play again."
        }
        actions.append(.init(title: "Try again") { [weak self] in self?.play(profile) })
        actions.append(.init(title: "Cancel"))
        Log.error(.jit, "\(profile.engine.title) not started: " + JITService.shared.state)
        alert = LauncherAlert(title: "JIT doesn’t work yet", message: message, symbol: "bolt.slash.fill", actions: actions)
    }

    // MARK: - Horizon download

    /// Set once the player agreed to the first download. Nothing downloads before that: game files
    /// come only from Play on a Horizon profile, or a Download button.
    private static let downloadConfirmedKey = "horizonDownloadConfirmed"
    static var downloadConfirmed: Bool { UserDefaults.standard.bool(forKey: downloadConfirmedKey) }

    private func confirmFirstDownload(then proceed: @escaping @MainActor () -> Void) {
        // The plan reads only Mojang's small index files, and only because the player asked to play.
        Task { [weak self] in
            let plan = await HorizonResources.downloadPlan()
            guard let self else { return }
            let download = LauncherFormat.bytes(plan?.downloadBytes ?? HorizonResources.estimatedDownloadBytes)
            var message = "Blockintouch downloads the game straight from Mojang: \(download)"
            if let plan {
                message += " (\(plan.files) files), then builds Horizon’s game files from them. It needs about "
                    + LauncherFormat.bytes(plan.neededBytes) + " free"
                if !plan.factsAvailable { message += ". Horizon’s tables for this version couldn’t be found, so it can’t be prepared right now" }
                message += "."
            } else {
                message += " plus the files it builds from them. (Mojang couldn’t be reached to check the exact size.)"
            }
            message += " Wi-Fi recommended. It stays on this device until you delete it in Settings → Storage."
            alert = LauncherAlert(
                title: "Download Minecraft \(HorizonResources.minecraftVersion)?", message: message,
                symbol: "arrow.down.circle.fill", actions: [
                    .init(title: "Download") {
                        UserDefaults.standard.set(true, forKey: Self.downloadConfirmedKey)
                        proceed()
                    },
                    .init(title: "Not now"),
                ])
        }
    }

    /// Horizon's game files are missing: Play downloads them before launching.
    func needsDownload(_ profile: GameProfile) -> Bool {
        profile.engine == .horizon && profile.version == HorizonResources.minecraftVersion
            && !horizon.installedVersions.contains(profile.version)
    }

    /// Download (or repair) from the Versions page.
    func downloadHorizon() {
        guard launch == nil, working == nil, !downloading else {
            inbox.post(.info, "One moment", "Wait for the current task to finish.")
            return
        }
        guard Self.downloadConfirmed else {
            confirmFirstDownload { [weak self] in self?.downloadHorizon() }
            return
        }
        downloading = true
        setAwake(true)
        downloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await fetchHorizon()
                ChunkyHaptics.success()
                inbox.post(.success, "Minecraft \(HorizonResources.minecraftVersion) downloaded", "Ready to play.")
            } catch is CancellationError {
                log.append("Download cancelled.")
            } catch {
                if !Task.isCancelled { fail("Download didn’t work", error.localizedDescription) }
            }
            downloading = false
            downloadTask = nil
            setAwake(false)
        }
    }

    func cancelDownload() { downloadTask?.cancel() }

    /// Checks free space, then downloads with the progress bar showing.
    private func fetchHorizon() async throws {
        try Files.requireSpace(HorizonResources.estimatedDownloadBytes)
        workToken += 1
        let token = workToken
        working = TaskProgress(title: "Downloading Minecraft", detail: HorizonResources.minecraftVersion)
        log.append("Downloading Minecraft " + HorizonResources.minecraftVersion)
        defer {
            if token == workToken { working = nil }
            horizon.load()
            revision += 1
        }
        try await horizon.download { [weak self] value in
            if Thread.isMainThread {
                MainActor.assumeIsolated { if self?.workToken == token && self?.working != nil { self?.working = value } }
            } else {
                Task { @MainActor in if self?.workToken == token && self?.working != nil { self?.working = value } }
            }
        }
        try Task.checkCancellation()
    }

    private func report(_ value: TaskProgress, token: Int) {
        guard token == launchToken, launch != nil, launch?.cancelling == false else { return }
        if launch?.progress.title != value.title { log.append(value.title + (value.detail.isEmpty ? "" : " · " + value.detail)) }
        launch?.progress = value
    }

    func cancelLaunch() {
        guard launch != nil, launch?.cancelling == false else { return }
        log.append("Launch cancelled.")
        launch?.cancelling = true
        launchTask?.cancel()
    }

    func setAwake(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on && settings.keepScreenAwake
    }

    // MARK: - Java (Web)

    private func connectWeb() {
        (engines[.web] as? WebEngine)?.onExit = { [weak self] _ in self?.webGameClosed() }
    }

    private func webGameClosed() {
        if let playSession { credit(playSession) }
        playSession = nil
        LaunchBreadcrumb.finish(.exited)
        setAwake(false)
        revision += 1
    }

    /// Geode's game or installer gave the screen back before Java ran; it has said why itself.
    private func javaGaveUp() {
        guard JavaLoaders.installing || playSession != nil else { return }
        ClassicSession.cancel()
        JavaLoaders.remember(nil)
        playSession = nil
        LaunchBreadcrumb.finish(.failed)
        log.append("Geode went back to Blockintouch before the game started.")
    }

    // MARK: - Playtime

    /// The app a game was handed to said it didn't start: nothing was played.
    func handOffFailed() { playSession = nil }

    private func beginPlaySession(_ profile: GameProfile) {
        let inApp = profile.engine == .horizon || profile.engine == .web || profile.engine == .geode
        playSession = PlaySession(profileID: profile.id, inApp: inApp, since: inApp ? Date() : nil)
        profileStore.markPlayed(profile.id, seconds: 0)
    }

    private func credit(_ session: PlaySession) {
        guard let since = session.since else { return }
        let seconds = min(max(0, Date().timeIntervalSince(since)), 12 * 3600)
        profileStore.markPlayed(session.profileID, seconds: seconds)
    }

    private func leftForeground() {
        guard var session = playSession else { return }
        if session.inApp {
            credit(session)
            session.since = nil
        } else {
            session.since = Date()
        }
        playSession = session
    }

    private func enteredForeground() {
        guard var session = playSession else { return }
        if session.inApp {
            if session.since == nil { session.since = Date() }
            playSession = session
        } else if session.since != nil {
            credit(session)
            playSession = nil
        }
    }

    /// iOS may have closed the launcher while a handed-off game ran. Count it only if that was recent.
    private func recoverPlaySession() {
        guard let data = UserDefaults.standard.data(forKey: Self.sessionKey),
              let session = try? JSONDecoder().decode(PlaySession.self, from: data) else { return }
        if !session.inApp, let since = session.since, Date().timeIntervalSince(since) < 3 * 3600 { credit(session) }
        UserDefaults.standard.removeObject(forKey: Self.sessionKey)
    }

    private func watchAppState() {
        PairingHost.keepGamesSuspending()
        // queue nil: delivered at once on the posting (main) thread, even while Horizon owns the run loop
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { self?.leftForeground() }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { self?.enteredForeground() }
            }
        ]
    }

    // MARK: - Alerts

    func fail(_ title: String, _ message: String) {
        ChunkyHaptics.failure()
        log.append(title + ": " + message)
        Log.error(.launcher, title + ": " + message)
        alert = LauncherAlert(title: title, message: message, actions: [
            .init(title: "OK"),
            .init(title: "Show activity") { [weak self] in self?.page = .activity }
        ])
    }

    // MARK: - Sign-in

    func signIn() {
        sheet = .signIn
        guard signInTask == nil else { return }
        signInToken += 1
        let token = signInToken
        signingIn = true
        log.append("Microsoft sign-in started.")
        signInTask = Task { [weak self] in
            guard let self else { return }
            do {
                let account = try await accounts.signIn()
                guard token == signInToken else { return }
                accounts.use(account.id)
                Log.info(.accounts, "Sign-in succeeded (owns Java: \(account.ownsJava))")
                ChunkyHaptics.success()
                inbox.post(account.ownsJava ? .success : .warning, "Signed in as " + account.name,
                           account.ownsJava ? "This account owns Minecraft: Java Edition."
                                            : "This account doesn’t own Java Edition, which Horizon needs.")
                if case .signIn? = sheet { sheet = nil }
            } catch {
                guard token == signInToken else { return }
                if !(error is CancellationError) && !Task.isCancelled {
                    if case .signIn? = sheet { sheet = nil }
                    Log.error(.accounts, "Sign-in failed: " + error.localizedDescription)
                    fail("Sign-in didn’t finish", error.localizedDescription)
                }
            }
            guard token == signInToken else { return }
            signingIn = false
            signInTask = nil
        }
    }

    func cancelSignIn() {
        guard signInTask != nil else { return }
        signInToken += 1
        signInTask?.cancel()
        signInTask = nil
        signingIn = false
        accounts.cancelSignIn()
        log.append("Sign-in cancelled.")
    }

    func confirmRemove(_ account: MinecraftAccount) {
        alert = LauncherAlert(title: "Remove " + account.name + "?",
                              message: (account.isOffline ? "The offline name is removed." : "Its saved sign-in is erased from this device.")
                                  + " Worlds and installations stay.",
                              symbol: "person.crop.circle.badge.minus", actions: [
            .init(title: "Remove account", destructive: true) { [weak self] in self?.accounts.remove(account) },
            .init(title: "Cancel")
        ])
    }

    // MARK: - Files

    func requestImport(_ request: LauncherImport) {
        importRequest = request
        importerShown = true
    }

    var importTypes: [UTType] {
        switch importRequest {
        case .ipa: [UTType(filenameExtension: "ipa") ?? .zip, .zip]
        case .horizon: [.zip, .folder]
        case .webBuild: [.html, .zip, .folder]
        case .pairing: JITSettingsPanel.types
        case .content, .mods, .custom, .none: [.data, .folder]
        }
    }

    func picked(_ result: Result<[URL], Error>) {
        guard let request = importRequest else { return }
        switch result {
        case .success(let urls): runImport(request, from: urls)
        case .failure(let error): fail("Couldn’t open that file", error.localizedDescription)
        }
    }

    func runImport(_ request: LauncherImport, from url: URL) {
        runImport(request, from: [url])
    }

    func runImport(_ request: LauncherImport, from urls: [URL]) {
        guard let first = urls.first else { return }
        guard working == nil, launch == nil else {
            inbox.post(.info, "One moment", "Wait for the current task to finish.")
            return
        }
        // Picked from the "Turn on JIT first" prompt: import, then carry on playing.
        if case .pairing(let profile) = request {
            let answer = JITService.shared.importPairing(first)
            guard answer.ok else { return fail(answer.title, answer.detail) }
            inbox.post(.success, answer.title, answer.detail)
            play(profile, jit: .builtIn)
            return
        }
        // A .jar for Horizon is converted, all of them together so they can see each other.
        let target = request.jarTarget
        let jars = target == nil ? [] : urls.filter { $0.pathExtension.lowercased() == "jar" }
        workToken += 1
        let token = workToken
        working = TaskProgress(title: jars.isEmpty ? "Importing" : "Converting", detail: first.lastPathComponent)
        setAwake(true)
        let progress: (TaskProgress) -> Void = { [weak self] value in
            if Thread.isMainThread {
                MainActor.assumeIsolated { if self?.workToken == token && self?.working != nil { self?.working = value } }
            } else {
                Task { @MainActor in if self?.workToken == token && self?.working != nil { self?.working = value } }
            }
        }
        Task {
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
            for url in urls where !jars.contains(url) {
                log.append("Importing " + url.lastPathComponent)
                do {
                    switch request {
                    case .pairing:
                        break // handled above
                    case .ipa:
                        let build = try await bedrock.importIPA(from: url, progress: progress)
                        imported(build)
                    case .horizon:
                        try await horizon.importResources(from: url, progress: progress)
                        horizon.load()
                        importedHorizon()
                    case .webBuild:
                        imported(try await webBuilds.importBuild(from: url, progress: progress))
                    case .custom(let take), .mods(_, _, let take):
                        try await take(url)
                    case .content(let profile):
                        let kind = try await content.importContent(url, into: profile)
                        inbox.post(.success, "Added to " + profile.name, url.lastPathComponent + " · " + kind.launcherTitle)
                    }
                    ChunkyHaptics.success()
                    log.append("Imported " + url.lastPathComponent)
                    rememberImported(url)
                } catch is CancellationError {
                    log.append("Import cancelled.")
                } catch {
                    fail("Import didn’t work", error.localizedDescription)
                }
            }
            if let target, !jars.isEmpty {
                let batch = await convertJars(jars, into: target.profile, world: target.world, progress: progress)
                for (url, report) in zip(jars, batch.reports) where report.kind != .failed {
                    rememberImported(url)
                }
                ChunkyHaptics.success()
                sheet = .jarReport(batch, target.profile)
            }
            working = nil
            setAwake(false)
            scanInbox()
            revision += 1
        }
    }

    private func imported(_ build: BedrockBuild) {
        BedrockRuntime.shared.prewarm(build) // unpack, patch and sign once, in the background
        inbox.post(build.isEncrypted ? .warning : .success, "Minecraft \(build.version) imported",
                   build.isEncrypted ? "This copy is still encrypted and won’t run sideloaded."
                                     : BedrockRuntime.shared.runsInApp ? "Next: set it up in Builds." : "Next: install it in LiveContainer.")
        if profiles(for: .bedrock).isEmpty {
            let profile = GameProfile(name: build.isPreview ? "Minecraft Preview" : "Minecraft", engine: .bedrockIPA,
                                      version: build.id, icon: LauncherArt.bedrockBlock)
            profileStore.add(profile)
            select(profile)
        }
    }

    private func importedHorizon() {
        inbox.post(.success, "Horizon resources imported", "Java Edition is one step closer.")
        if profiles(for: .java).isEmpty {
            let profile = GameProfile(name: "Horizon", engine: .horizon,
                                      version: horizon.installedVersions.last ?? HorizonResources.minecraftVersion,
                                      icon: LauncherArt.grassBlock)
            profileStore.add(profile)
            select(profile)
        }
    }

    func deleteBuild(_ build: BedrockBuild) {
        alert = LauncherAlert(title: "Delete Minecraft " + build.version + "?",
                              message: "The imported IPA is removed from Blockintouch."
                                  + (BedrockRuntime.shared.runsInApp ? "" : " A copy installed in LiveContainer stays there."),
                              symbol: "trash.fill", actions: [
            .init(title: "Delete build", destructive: true) { [weak self] in
                guard let self else { return }
                bedrock.delete(build)
                revision += 1
            },
            .init(title: "Cancel")
        ])
    }

    func deleteHorizon(_ version: String) {
        alert = LauncherAlert(title: "Delete Horizon resources \(version)?",
                              message: "You can download them again in Versions.",
                              symbol: "trash.fill", actions: [
            .init(title: "Delete", destructive: true) { [weak self] in
                guard let self else { return }
                horizon.delete(version: version)
                revision += 1
            },
            .init(title: "Cancel")
        ])
    }

    func delete(_ item: ContentLibrary.Item) {
        alert = LauncherAlert(title: "Delete " + item.name + "?", message: "This cannot be undone.",
                              symbol: "trash.fill", actions: [
            .init(title: "Delete", destructive: true) { [weak self] in
                guard let self else { return }
                content.delete(item)
                revision += 1
            },
            .init(title: "Cancel")
        ])
    }

    /// Horizon worlds: clears what a world keeps only for drawing and puts back a file a cut-short
    /// save left empty (`HorizonWorldRepair`). Not while the game runs: it holds the world open.
    func repairWorld(_ item: ContentLibrary.Item) {
        guard working == nil else { return }
        guard !HorizonRuntime.started else {
            inbox.post(.warning, "Close Horizon first", "Quit Blockintouch, open it again, then repair " + item.name + ".")
            return
        }
        working = TaskProgress(title: "Repairing world", detail: item.name)
        let world = item.url
        Task {
            do {
                let report = try await Task.detached { try HorizonWorldRepair.repair(world) }.value
                Log.info(.horizon, "Repaired world \(item.name): \(report.summary)")
                inbox.post(.success, item.name + " repaired", report.summary)
                revision += 1
            } catch {
                fail("Couldn’t repair the world", error.localizedDescription)
            }
            working = nil
        }
    }

    func exportWorld(_ item: ContentLibrary.Item) {
        guard working == nil else { return }
        working = TaskProgress(title: "Packing world", detail: item.name)
        Task {
            do {
                let url = try await content.exportWorld(item)
                sheet = .share(url)
            } catch {
                fail("Couldn’t export the world", error.localizedDescription)
            }
            working = nil
        }
    }

    /// A file opened in Blockintouch from Files, AirDrop or another app.
    func open(_ url: URL) {
        if let answer = JITService.shared.handle(url) {
            inbox.post(answer.ok ? .success : .warning, answer.title, answer.detail)
            page = .settings
            return
        }
        if let answer = BedrockRuntime.shared.handle(url) {
            inbox.post(answer.ok ? .success : .warning, answer.title, answer.detail)
            edition = .bedrock
            page = .builds
            return
        }
        if let answer = FlameLink.answer(url) {
            handle(answer)
            return
        }
        guard url.isFileURL else {
            page = .play
            return
        }
        // progress and errors show on the page, not under a sheet
        if !signingIn { sheet = nil }
        switch url.pathExtension.lowercased() {
        case "mobiledevicepairing", "mobiledevicepair":
            let answer = JITService.shared.importPairing(url)
            inbox.post(answer.ok ? .success : .warning, answer.title, answer.detail)
            page = .settings
        case "ipa":
            page = .builds
            edition = .bedrock
            runImport(.ipa, from: url)
        case "mcworld", "mcpack", "mcaddon", "mctemplate":
            addOpened(url, to: .bedrock)
        case "jar", "hmod", "hshader":
            addOpened(url, to: .java)
        case "mrpack":
            edition = .java
            page = .mods
            runImport(.custom { [weak self] file in try await self?.importPack(file) }, from: url)
        case "html", "htm":
            edition = .java
            page = .library
            runImport(.webBuild, from: url)
        default:
            openedFile = url
        }
    }

    private func addOpened(_ url: URL, to edition: GameEdition) {
        guard let profile = selectedProfile(for: edition) else {
            alert = LauncherAlert(title: "Make an installation first",
                                  message: url.lastPathComponent + " needs a " + edition.title + " installation to go into.",
                                  actions: [
                .init(title: "New installation") { [weak self] in
                    // a .jar runs as it is in Geode; Horizon would convert it
                    let java: EngineKind = url.pathExtension.lowercased() == "jar" && EmbeddedGeode.included ? .geode : .horizon
                    self?.sheet = .editor(nil, edition == .bedrock ? .bedrockIPA : java)
                },
                .init(title: "Cancel")
            ])
            return
        }
        select(profile)
        page = .content
        runImport(.content(profile), from: url)
    }

    // MARK: - Onboarding

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: Self.onboardingKey)
        onboardingShown = false
    }

    func showOnboarding() { onboardingShown = true }
}

extension ContentLibrary.Item.Kind {
    var launcherTitle: String {
        switch self {
        case .world: "World"
        case .resourcePack: "Resource pack"
        case .shaderPack: "Shader pack"
        case .mod: "Mod"
        case .bedrockContent: "Bedrock content"
        }
    }
}
