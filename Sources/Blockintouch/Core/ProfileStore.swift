import Foundation
import SwiftUI

/// Profiles (installations), persisted to AppPaths.state/profiles.json.
@MainActor
final class ProfileStore: ObservableObject {
    @Published var profiles: [GameProfile] = []
    private var loaded = false
    private static let file = "profiles.json"
    private static let schema = 1

    private struct Stored: Encodable {
        var schemaVersion: Int
        var profiles: [GameProfile]
    }

    init() {}

    func load() {
        profiles = JSONStore.read(Self.file, schema: Self.schema, step: Self.migrate) { object in
            guard let list = object["profiles"] as? [Any] else {
                throw BlockintouchError.message("profiles.json has no profiles.")
            }
            let kept = try JSONStore.decode(LossyArray<GameProfile>.self, fromJSON: list)
            if kept.dropped > 0 { JSONStore.setAside(JSONStore.url(Self.file), copy: true) }
            return kept.elements
        } ?? []
        loaded = true
        // Downloaded game assets are big and can be fetched again; worlds stay in device backups.
        for profile in profiles where profile.edition == .java {
            let assets = AppPaths.instance(profile).appendingPathComponent("assets", isDirectory: true)
            if Files.exists(assets) { Files.excludeFromBackup(assets) }
        }
    }

    /// One step per schema version. v0 was the bare array.
    private nonisolated static func migrate(_ version: Int, _ json: Any) -> Any? {
        version == 0 ? (json as? [Any]).map { ["profiles": $0] } : nil
    }

    func save() {
        JSONStore.write(Stored(schemaVersion: Self.schema, profiles: profiles), to: Self.file)
    }

    func add(_ profile: GameProfile) {
        let profile = QuickPlay.stripped(profile)
        loadIfNeeded()
        profiles.removeAll { $0.id == profile.id }
        profiles.append(profile)
        if profile.edition == .java { _ = AppPaths.ensure(AppPaths.instance(profile)) }
        save()
    }

    func update(_ profile: GameProfile) {
        let profile = QuickPlay.stripped(profile)
        loadIfNeeded()
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        save()
    }

    func delete(_ profile: GameProfile, deleteFiles: Bool) {
        loadIfNeeded()
        profiles.removeAll { $0.id == profile.id }
        save()
        if deleteFiles { try? FileManager.default.removeItem(at: AppPaths.instance(profile)) }
    }

    func markPlayed(_ id: UUID, seconds: Double) {
        loadIfNeeded()
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].lastPlayed = Date()
        profiles[index].playSeconds += max(0, seconds)
        save()
    }

    private func loadIfNeeded() {
        if !loaded { load() }
    }
}
