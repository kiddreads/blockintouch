// Navigation values shared by the chrome and the pages.

import Foundation

enum LauncherPage: String, CaseIterable, Identifiable {
    case play, installations, content, mods, builds, horizon, accounts, activity, settings
    /// Versions: what can be played, and what is downloaded.
    case library
    /// Reached from Settings.
    case storage
    /// iPhone only: the list of pages that don't fit its tab bar.
    case more

    var id: String { rawValue }

    var title: String {
        switch self {
        case .play: "Play"
        case .installations: "Installations"
        case .content: "Worlds & Content"
        case .mods: "Mods & Packs"
        case .builds: "Bedrock Builds"
        case .horizon: "Horizon Setup"
        case .library: "Versions"
        case .accounts: "Accounts"
        case .activity: "Activity"
        case .settings: "Settings"
        case .storage: "Storage"
        case .more: "More"
        }
    }

    var shortTitle: String {
        switch self {
        case .installations: "Installs"
        case .content: "Worlds"
        case .mods: "Mods"
        default: title
        }
    }

    var symbol: String {
        switch self {
        case .play: "gamecontroller.fill"
        case .installations: "square.stack.3d.up.fill"
        case .content: "globe.americas.fill"
        case .mods: "puzzlepiece.extension.fill"
        case .builds: "shippingbox.fill"
        case .horizon: "bolt.fill"
        case .library: "books.vertical.fill"
        case .accounts: "person.2.fill"
        case .activity: "terminal.fill"
        case .settings: "gearshape.fill"
        case .storage: "internaldrive.fill"
        case .more: "ellipsis.circle.fill"
        }
    }

    /// An edition's tabs, in the header's order.
    static func tabs(for edition: GameEdition) -> [LauncherPage] {
        edition == .bedrock ? [.play, .library, .installations, .content, .mods, .builds]
            : [.play, .library, .installations, .content, .mods, .horizon]
    }

    static let launcherPages: [LauncherPage] = [.accounts, .activity, .settings]
    var isGameTab: Bool { [.play, .library, .installations, .content, .mods, .builds, .horizon].contains(self) }
}

/// The one sheet the launcher shows at a time.
enum LauncherSheet: Identifiable {
    case signIn
    case offlineAccount
    case share(URL)
    case notifications
    /// A new installation (profile nil) or an existing one.
    case editor(GameProfile?, EngineKind)
    case profiles
    case classicHelp
    /// Getting and setting up the separate Flame app.
    case flameHelp
    /// Geode's settings, its own pages and what it is.
    case geode
    case webSettings(GameProfile)
    /// Getting OptiFine from its own site for an installation.
    case optifine(GameProfile)
    /// What converting .jar mods into a Horizon installation gave.
    case jarReport(JarBatch, GameProfile)
    /// Worlds, servers, skins and the other tools (Extras/).
    case extras(ExtrasSheet)

    var id: String {
        switch self {
        case .signIn: "signIn"
        case .offlineAccount: "offlineAccount"
        case .share(let url): "share:" + url.path
        case .notifications: "notifications"
        case .editor(let profile, _): "editor:" + (profile?.id.uuidString ?? "new")
        case .profiles: "profiles"
        case .classicHelp: "classic"
        case .flameHelp: "flame"
        case .geode: "geode"
        case .webSettings(let profile): "web:" + profile.id.uuidString
        case .optifine(let profile): "optifine:" + profile.id.uuidString
        case .jarReport(let batch, _): "jars:" + batch.id.uuidString
        case .extras(let sheet): "extras:" + sheet.id
        }
    }
}

/// What the one file picker is picking.
enum LauncherImport {
    case ipa
    case horizon
    /// A JIT pairing file, then Play on this installation.
    case pairing(then: GameProfile)
    /// A browser build of the player's own: an .html, a zip or a folder.
    case webBuild
    case content(GameProfile)
    /// Mods & Packs: it reads each file itself; a .jar is converted for the installation.
    case mods(GameProfile, world: String?, take: @MainActor (URL) async throws -> Void)
    /// A page that reads the file itself.
    case custom(@MainActor (URL) async throws -> Void)
}

/// A big alert card.
struct LauncherAlert: Identifiable {
    struct Action: Identifiable {
        let id = UUID()
        var title: String
        var destructive = false
        var run: @MainActor () -> Void = {}
    }
    let id = UUID()
    var title: String
    var message: String
    var symbol = "exclamationmark.triangle.fill"
    var actions: [Action] = []
}
