// Java (Web): the engine behind installations that play an imported browser build.

#if canImport(UIKit)
import UIKit
import WebKit

@MainActor
final class WebEngine: GameEngine {
    let kind = EngineKind.web
    /// Set by LauncherModel: the game's screen has closed.
    var onExit: (GameProfile) -> Void = { _ in }

    private let accounts: AccountService
    private let settings: SettingsStore
    private let library = WebBuildLibrary.shared
    private static var prewarmed: (profile: UUID, web: WKWebView)?

    init(accounts: AccountService, settings: SettingsStore) {
        self.accounts = accounts
        self.settings = settings
        WebServerHost.shared.log = { Log.info(.web, $0) }
    }

    func readiness(for profile: GameProfile) -> EngineReadiness {
        guard library.build(profile.version) != nil else {
            return .needsSetup("Import your own Eaglercraft file, then choose it for this installation.")
        }
        return .ready
    }

    /// Starts the browser process for an installation ahead of Play.
    static func prewarm(_ profile: GameProfile) {
        guard profile.engine == .web, prewarmed?.profile != profile.id else { return }
        let web = WKWebView(frame: .zero, configuration: WebViewSetup.configuration(profile: profile.id))
        prewarmed = (profile.id, web)
        web.loadHTMLString("", baseURL: nil)
    }

    static func releasePrewarmed(_ profile: UUID) {
        if prewarmed?.profile == profile { prewarmed = nil }
    }

    private static func takeView(_ profile: UUID) -> WKWebView {
        if let ready = prewarmed, ready.profile == profile {
            prewarmed = nil
            return ready.web
        }
        return WKWebView(frame: .zero, configuration: WebViewSetup.configuration(profile: profile))
    }

    func launch(_ profile: GameProfile, session: GameSession?, progress: @escaping (TaskProgress) -> Void) async throws {
        guard let build = library.build(profile.version) else {
            throw BlockintouchError.message("This installation's web client is gone. Choose another in its settings.")
        }
        let options = WebOptions(profile: profile)
        let token = WebOptions.token(for: profile.id)

        progress(TaskProgress(title: "Getting ready", detail: build.name))
        let account = accounts.account(for: profile)
        if let account { accounts.remember(account, for: .web) }
        let identity = await WebIdentity.of(account)
        await WebSaves.idle(profile.id) // a backup or import still writing
        try Task.checkCancellation()

        let host = WebServerHost.shared
        try await host.start()
        let allowed = Set(options.servers.filter(\.isDirect).compactMap(\.target).map { "\($0.host.lowercased()):\($0.port)" })
        let relay = WebRelay.Config(allows: { allowed.contains("\($0.lowercased()):\($1)") }, login: { [weak self] in
            guard let self else { return .init() }
            return try await self.relayLogin(profile)
        })
        host.mount(token, .init(folder: library.folder(build), relay: relay))

        do {
            progress(TaskProgress(title: "Setting up", detail: identity.name ?? build.name))
            let web = Self.takeView(profile.id)
            let storage = try await WebStorage.open(profile: profile.id, web: web)
            let bindings: Any?
            do {
                defer { storage.finish() }
                bindings = try await storage.prepare([
                    "namespace": build.namespace,
                    "username": identity.name ?? "",
                    "skin": identity.skin?.base64EncodedString() ?? "",
                    "model": identity.slim ? 1 : 0,
                    "renderDistance": options.renderDistance,
                    "maxFps": options.maxFps,
                    "relays": options.relay.trimmingCharacters(in: .whitespacesAndNewlines),
                ])
            }
            try Task.checkCancellation()

            let theme = settings.settings.theme
            let script = { (join: String?) throws -> String in
                try WebScripts.page(config: WebScripts.config(profile: profile, build: build, options: options, host: host,
                                                              themeName: theme, bindings: bindings, token: token, joinOverride: join))
            }
            _ = try script(nil) // fails here, not on a black screen
            let page = options.useUnpacked ? (build.unpacked ?? build.entry) : build.entry
            let controller = WebGameController(
                game: .init(name: build.name, page: host.url(token, page), token: token, options: options, script: script), web: web)
            let backup = options.backup
            controller.onExit = { [weak self] in
                host.unmount(token)
                self?.onExit(profile)
                if backup { WebSaves.backUpAfterPlay(profile) }
                Self.prewarm(profile)
            }
            guard let presenter = Self.topController() else {
                throw BlockintouchError.message("The game's screen couldn't be opened.")
            }
            Log.info(.web, "Starting \(build.name) (\(build.versionText))")
            presenter.present(controller, animated: true)
        } catch {
            host.unmount(token)
            throw error
        }
    }

    /// Who the relay logs in as. The token stays here and in the request to Microsoft.
    private func relayLogin(_ profile: GameProfile) async throws -> WebRelay.Login {
        guard let account = accounts.account(for: profile) else { return .init() }
        if account.isOffline { return .init(name: account.name, uuid: account.uuid) }
        let session = try await accounts.session(for: account)
        return .init(name: session.name, uuid: session.uuid, accessToken: session.isOffline ? nil : session.access_token)
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
#endif
