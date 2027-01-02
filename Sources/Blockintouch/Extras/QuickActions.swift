// "Play" from outside the app: the Home Screen icon's quick actions and the Shortcuts app / Siri.
// Both live in the app itself, so they need no extension (and no extra App ID).

import AppIntents
import SwiftUI
import UIKit

/// What was asked for, held until the launcher can act on it.
@MainActor
enum LaunchRequest {
    enum Wanted: Equatable {
        case last
        case installation(UUID)
    }

    static let posted = Notification.Name("com.blockintouch.launchRequest")
    private static var pending: Wanted?

    static func post(_ wanted: Wanted) {
        pending = wanted
        NotificationCenter.default.post(name: posted, object: nil)
    }

    static func take() -> Wanted? {
        defer { pending = nil }
        return pending
    }
}

extension LauncherModel {
    private var recentlyPlayed: [GameProfile] {
        profiles.sorted { ($0.lastPlayed ?? $0.created) > ($1.lastPlayed ?? $1.created) }
    }

    func takeLaunchRequest() {
        guard let wanted = LaunchRequest.take(), launch == nil else { return }
        let profile: GameProfile? = switch wanted {
        case .last: recentlyPlayed.first
        case .installation(let id): profiles.first { $0.id == id }
        }
        guard let profile else {
            inbox.post(.warning, "Nothing to play", "That installation isn’t here any more.")
            return
        }
        sheet = nil
        page = .play
        play(profile)
    }

    /// The icon's long-press menu, and the names Siri knows.
    func updateShortcuts() {
        UIApplication.shared.shortcutItems = recentlyPlayed.prefix(3).map { profile in
            UIApplicationShortcutItem(type: QuickActionDelegate.play, localizedTitle: "Play " + profile.name,
                                      localizedSubtitle: profile.launcherVersionText,
                                      icon: UIApplicationShortcutIcon(systemImageName: "play.fill"),
                                      userInfo: ["id": profile.id.uuidString as NSString])
        }
        BlockintouchShortcuts.updateAppShortcutParameters()
    }
}

final class QuickActionDelegate: NSObject, UIApplicationDelegate {
    static let play = "com.blockintouch.play"

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // a cold start: the action comes with the scene
        if let item = options.shortcutItem { Self.handle(item) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication { configuration.delegateClass = QuickActionSceneDelegate.self }
        return configuration
    }

    @discardableResult
    static func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard item.type == play, let id = (item.userInfo?["id"] as? String).flatMap(UUID.init(uuidString:)) else { return false }
        LaunchRequest.post(.installation(id))
        return true
    }
}

final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(QuickActionDelegate.handle(shortcutItem))
    }
}

// MARK: - Shortcuts and Siri

struct InstallationEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Installation"
    static var defaultQuery = InstallationQuery()

    var id: UUID
    var name: String
    var version: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(version)")
    }
}

struct InstallationQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [InstallationEntity] {
        await all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [InstallationEntity] {
        await all()
    }

    /// Read afresh: Shortcuts may ask while the launcher was never opened in this process.
    @MainActor private func all() -> [InstallationEntity] {
        let store = ProfileStore()
        store.load()
        return store.profiles.map { InstallationEntity(id: $0.id, name: $0.name, version: $0.launcherVersionText) }
    }
}

struct PlayInstallationIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Minecraft"
    static var description = IntentDescription("Opens Blockintouch and starts an installation.")
    static var openAppWhenRun = true

    @Parameter(title: "Installation", description: "Empty plays the one you played last.")
    var installation: InstallationEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$installation)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        LaunchRequest.post(installation.map { .installation($0.id) } ?? .last)
        return .result()
    }
}

struct BlockintouchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayInstallationIntent(),
                    phrases: ["Play in \(.applicationName)",
                              "Play \(\.$installation) in \(.applicationName)"],
                    shortTitle: "Play",
                    systemImageName: "play.fill")
    }
}
