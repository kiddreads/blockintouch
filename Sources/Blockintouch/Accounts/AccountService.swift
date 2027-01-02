import Foundation
import SwiftUI

/// Microsoft / Xbox / Minecraft services sign-in (device code). Only the refresh token is kept (see TokenStore).
/// Saved accounts are removed only by the player: never because a renewal failed.
@MainActor
final class AccountService: ObservableObject {
    @Published var accounts: [MinecraftAccount] = []
    @Published var selectedID: String? {
        didSet { if loaded && selectedID != oldValue { save() } }
    }
    /// Non-nil while a sign-in is waiting for the player to enter the code.
    @Published var prompt: DeviceCodePrompt?
    @Published var lastError: String?

    /// Set by LauncherModel. Without a path, sessions come from the saved profile.
    var network: NetworkMonitor?

    private let settings: SettingsStore
    private var signInTask: Task<MinecraftAccount, Error>?
    private var attempt = 0
    private var loaded = false
    /// The running background renewal; its value is the account whose renewal just started failing.
    private var silentRefresh: Task<MinecraftAccount?, Never>?
    private var renewed: [String: Date] = [:]
    private var failing: Set<String> = []
    private static let file = "accounts.json"

    private struct Stored: Codable {
        var selected: String?
        var accounts: [MinecraftAccount]
    }

    init(settings: SettingsStore) { self.settings = settings }

    /// The app account: every installation plays as it unless the installation picks another.
    var selected: MinecraftAccount? { accounts.first { $0.id == selectedID } ?? accounts.first }

    /// The key in `GameProfile.options` holding an installation's own account.
    nonisolated static let profileOption = "account"

    /// The installation's own account, if it has one that is still saved.
    func override(for profile: GameProfile) -> MinecraftAccount? {
        profile.options[Self.profileOption].flatMap { id in accounts.first { $0.id == id } }
    }

    /// Who an installation without its own account plays as: the one its engine last used, else
    /// the app account.
    func defaultAccount(for engine: EngineKind) -> MinecraftAccount? {
        let last = settings.settings.lastAccounts[engine.rawValue]
        return accounts.first { $0.id == last && canPlayJava($0) } ?? selected
    }

    /// Who an installation plays as.
    func account(for profile: GameProfile) -> MinecraftAccount? {
        override(for: profile) ?? defaultAccount(for: profile.engine)
    }

    /// The player's choice of app account. It covers every engine again.
    func use(_ id: String) {
        selectedID = id
        guard !settings.settings.lastAccounts.isEmpty else { return }
        settings.settings.lastAccounts = [:]
        settings.save()
    }

    func remember(_ account: MinecraftAccount, for engine: EngineKind) {
        guard settings.settings.lastAccounts[engine.rawValue] != account.id else { return }
        settings.settings.lastAccounts[engine.rawValue] = account.id
        settings.save()
    }

    func load() {
        loaded = false
        let stored = JSONStore.read(Stored.self, from: Self.file)
        accounts = stored?.accounts ?? []
        selectedID = stored?.selected
        loaded = true
        // copies tokens saved before there was a fallback, and restores orphaned Keychain items
        for account in accounts where !account.isOffline { _ = try? TokenStore.read(account: account.uuid) }
    }

    private func save() {
        JSONStore.write(Stored(selected: selectedID, accounts: accounts), to: Self.file)
    }

    /// The player changed their skin: the faces in the launcher follow.
    func updateSkin(_ address: String?, for uuid: String) {
        guard let index = accounts.firstIndex(where: { $0.uuid == uuid }), accounts[index].skinURL != address else { return }
        accounts[index].skinURL = address
        save()
    }

    private var client: String {
        let id = settings.settings.msaClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? MinecraftAuth.defaultClient : id
    }

    /// Runs the whole device-code flow; sets `prompt` while waiting; adds/updates the account.
    /// A cancelled sign-in throws CancellationError and leaves `lastError` alone.
    func signIn() async throws -> MinecraftAccount {
        signInTask?.cancel()
        attempt += 1
        let current = attempt
        lastError = nil
        prompt = nil
        if !loaded { load() }
        let task = Task { try await performSignIn(attempt: current) }
        signInTask = task
        defer {
            if current == attempt {
                signInTask = nil
                prompt = nil
            }
        }
        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch {
            if task.isCancelled || error is CancellationError { throw CancellationError() }
            if current == attempt { lastError = error.localizedDescription }
            throw error
        }
    }

    private func performSignIn(attempt current: Int) async throws -> MinecraftAccount {
        let client = self.client
        let device = try await MinecraftAuth.deviceCode(client: client)
        try Task.checkCancellation()
        prompt = DeviceCodePrompt(userCode: device.userCode, verificationURL: device.url, expires: device.expires)
        let tokens = try await MinecraftAuth.poll(device, client: client)
        if current == attempt { prompt = nil }
        let session = try await MinecraftAuth.chain(tokens.access)
        let profile = try await MinecraftAuth.profile(session.token)
        try Task.checkCancellation()

        // an older renewal must not overwrite the new token
        silentRefresh?.cancel()
        try TokenStore.save(tokens.refresh, account: profile.id)
        failing.remove(profile.id)
        renewed[profile.id] = Date()
        let existing = accounts.first { $0.uuid == profile.id }
        let account = MinecraftAccount(uuid: profile.id, name: profile.name, gamertag: session.gamertag,
                                       xuid: session.xuid, ownsJava: true, skinURL: profile.skin,
                                       added: existing?.added ?? Date())
        if let index = accounts.firstIndex(where: { $0.uuid == account.uuid }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        use(account.id)
        save()
        OfflineProfiles.remember(CachedProfile(name: account.name, uuid: account.uuid,
                                               skinURL: account.skinURL, xuid: account.xuid))
        return account
    }

    /// Adds and selects an offline account: a name only, nothing in the Keychain.
    /// Returns why it couldn't, if it couldn't.
    func addOffline(name: String) -> String? {
        if !loaded { load() }
        guard hasJavaOwner else { return Self.offlineNeedsOwner }
        if let problem = MinecraftAccount.offlineNameProblem(name, among: accounts) { return problem }
        let account = MinecraftAccount(uuid: MinecraftAccount.offlineUUID(for: name), name: name,
                                       ownsJava: false, offline: true)
        accounts.append(account)
        use(account.id)
        save()
        return nil
    }

    func cancelSignIn() {
        signInTask?.cancel()
        prompt = nil
    }

    func remove(_ account: MinecraftAccount) {
        if !account.isOffline {
            TokenStore.delete(account: account.uuid)
            OfflineProfiles.forget(account.uuid)
        }
        accounts.removeAll { $0.uuid == account.uuid }
        if selectedID == account.id { selectedID = accounts.first?.id }
        save()
    }

    /// A fresh Minecraft session for launching (renews tokens). Without a network, or when the
    /// sign-in can't be renewed, an offline session from the saved profile (singleplayer only).
    /// An offline account gets an offline session with no network calls. Throws a player-facing error.
    func session(for account: MinecraftAccount) async throws -> GameSession {
        lastError = nil
        if account.isOffline {
            guard hasJavaOwner else { throw BlockintouchError.message(Self.offlineNeedsOwner) }
            return .offline(CachedProfile(name: account.name, uuid: account.uuid))
        }
        do {
            if isOffline { return try offlineSession(for: account) }
            // one renewal at a time: both would write the Keychain
            _ = await silentRefresh?.value
            try Task.checkCancellation()
            return try await renew(account)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if OfflineProfiles.profile(for: account.uuid) != nil { return try offlineSession(for: account) }
            lastError = error.localizedDescription
            throw error
        }
    }

    /// Renews the app account's sign-in in the background, without UI. Returns the account only
    /// when its renewal starts failing, so the player is told once. It stays the app account.
    func refreshSilently() async -> MinecraftAccount? {
        guard silentRefresh == nil, signInTask == nil, !isOffline,
              let account = selected, !account.isOffline else { return nil }
        if let last = renewed[account.uuid], Date().timeIntervalSince(last) < 600 { return nil }
        let task = Task { () -> MinecraftAccount? in
            do {
                _ = try await renew(account)
                return nil
            } catch {
                if Task.isCancelled || error is CancellationError || isOffline { return nil }
                if (error as? MinecraftAuth.Unreachable)?.isNetworkDown == true { return nil }
                return failing.insert(account.uuid).inserted ? account : nil
            }
        }
        silentRefresh = task
        let failed = await task.value
        silentRefresh = nil
        return failed
    }

    private func renew(_ account: MinecraftAccount) async throws -> GameSession {
        guard let stored = try TokenStore.read(account: account.uuid) else {
            throw BlockintouchError.message("This sign-in is missing from this device. Sign in again in Accounts.")
        }
        let tokens = try await MinecraftAuth.refresh(stored, client: client)
        try checkStillWanted(account)
        try TokenStore.save(tokens.refresh, account: account.uuid)
        let session = try await MinecraftAuth.chain(tokens.access)
        let profile = try await MinecraftAuth.profile(session.token)
        guard profile.id == account.uuid else {
            throw BlockintouchError.message("This sign-in now belongs to a different Java profile. Sign in again.")
        }
        try checkStillWanted(account)
        if let index = accounts.firstIndex(where: { $0.uuid == account.uuid }) {
            accounts[index].name = profile.name
            accounts[index].skinURL = profile.skin
            accounts[index].xuid = session.xuid ?? accounts[index].xuid
            accounts[index].gamertag = session.gamertag ?? accounts[index].gamertag
            save()
        }
        OfflineProfiles.remember(CachedProfile(name: profile.name, uuid: account.uuid,
                                               skinURL: profile.skin, xuid: session.xuid ?? account.xuid))
        renewed[account.uuid] = Date()
        failing.remove(account.uuid)
        return GameSession(name: profile.name, uuid: profile.id, access_token: session.token,
                           xuid: session.xuid ?? account.xuid)
    }

    /// Nothing is written for an account removed (or re-signed-in) while its renewal ran.
    private func checkStillWanted(_ account: MinecraftAccount) throws {
        try Task.checkCancellation()
        guard accounts.contains(where: { $0.uuid == account.uuid }) else { throw CancellationError() }
    }
}
