import Foundation
import SwiftUI

/// Microsoft / Xbox / Minecraft services sign-in (device code). Only the refresh token is kept, in the Keychain.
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
    private static let file = "accounts.json"

    private struct Stored: Codable {
        var selected: String?
        var accounts: [MinecraftAccount]
    }

    init(settings: SettingsStore) { self.settings = settings }

    var selected: MinecraftAccount? { accounts.first { $0.id == selectedID } ?? accounts.first }

    func load() {
        loaded = false
        let stored = JSONStore.read(Stored.self, from: Self.file)
        accounts = stored?.accounts ?? []
        selectedID = stored?.selected
        loaded = true
    }

    private func save() {
        JSONStore.write(Stored(selected: selectedID, accounts: accounts), to: Self.file)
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

        try Keychain.save(tokens.refresh, account: profile.id)
        let existing = accounts.first { $0.uuid == profile.id }
        let account = MinecraftAccount(uuid: profile.id, name: profile.name, gamertag: session.gamertag,
                                       xuid: session.xuid, ownsJava: true, skinURL: profile.skin,
                                       added: existing?.added ?? Date())
        if let index = accounts.firstIndex(where: { $0.uuid == account.uuid }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        selectedID = account.id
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
        selectedID = account.id
        save()
        return nil
    }

    func cancelSignIn() {
        signInTask?.cancel()
        prompt = nil
    }

    func remove(_ account: MinecraftAccount) {
        if !account.isOffline {
            Keychain.delete(account: account.uuid)
            OfflineProfiles.forget(account.uuid)
        }
        accounts.removeAll { $0.uuid == account.uuid }
        if selectedID == account.id { selectedID = accounts.first?.id }
        save()
    }

    /// A fresh Minecraft session for launching (renews tokens). Without a network, an offline
    /// session from the saved profile (singleplayer only). An offline account gets an offline
    /// session with no network calls. Throws a player-facing error.
    func session(for account: MinecraftAccount) async throws -> GameSession {
        lastError = nil
        if account.isOffline {
            guard hasJavaOwner else { throw BlockintouchError.message(Self.offlineNeedsOwner) }
            return .offline(CachedProfile(name: account.name, uuid: account.uuid))
        }
        do {
            if isOffline { return try offlineSession(for: account) }
            guard let stored = try Keychain.read(account: account.uuid) else {
                throw BlockintouchError.message("This sign-in is missing from the Keychain. Sign in again in Accounts.")
            }
            let tokens = try await MinecraftAuth.refresh(stored, client: client)
            try Keychain.save(tokens.refresh, account: account.uuid)
            let session = try await MinecraftAuth.chain(tokens.access)
            let profile = try await MinecraftAuth.profile(session.token)
            guard profile.id == account.uuid else {
                throw BlockintouchError.message("This sign-in now belongs to a different Java profile. Sign in again.")
            }
            if let index = accounts.firstIndex(where: { $0.uuid == account.uuid }) {
                accounts[index].name = profile.name
                accounts[index].skinURL = profile.skin
                accounts[index].xuid = session.xuid ?? accounts[index].xuid
                accounts[index].gamertag = session.gamertag ?? accounts[index].gamertag
                save()
            }
            OfflineProfiles.remember(CachedProfile(name: profile.name, uuid: account.uuid,
                                                   skinURL: profile.skin, xuid: session.xuid ?? account.xuid))
            return GameSession(name: profile.name, uuid: profile.id, access_token: session.token,
                               xuid: session.xuid ?? account.xuid)
        } catch let error as MinecraftAuth.Unreachable where error.isNetworkDown
                    && OfflineProfiles.profile(for: account.uuid) != nil {
            try Task.checkCancellation()
            return try offlineSession(for: account)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            lastError = error.localizedDescription
            throw error
        }
    }
}
