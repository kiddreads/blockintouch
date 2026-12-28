import Foundation
import SwiftUI

/// Profiles (installations), persisted to AppPaths.state/profiles.json.
@MainActor
final class ProfileStore: ObservableObject {
    @Published var profiles: [GameProfile] = []
    private var loaded = false
    private static let file = "profiles.json"

    init() {}

    func load() {
        profiles = JSONStore.read(LossyArray<GameProfile>.self, from: Self.file)?.elements ?? []
        loaded = true
    }

    func save() {
        JSONStore.write(profiles, to: Self.file)
    }

    func add(_ profile: GameProfile) {
        loadIfNeeded()
        profiles.removeAll { $0.id == profile.id }
        profiles.append(profile)
        if profile.edition == .java { _ = AppPaths.ensure(AppPaths.instance(profile)) }
        save()
    }

    func update(_ profile: GameProfile) {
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
