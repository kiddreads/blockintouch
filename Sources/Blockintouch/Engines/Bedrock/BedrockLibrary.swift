import Foundation
import SwiftUI

/// Imported Minecraft for iOS builds (Bedrock), like Blockintosh's build list.
@MainActor
final class BedrockLibrary: ObservableObject {
    @Published var builds: [BedrockBuild] = []
    private var loaded = false
    private static let file = "builds.json"

    init() {}

    func load() {
        Files.excludeFromBackup(AppPaths.ensure(AppPaths.bedrockBuilds))
        let stored = JSONStore.read(LossyArray<BedrockBuild>.self, from: Self.file)?.elements ?? []
        // A build whose IPA was deleted in the Files app is gone.
        builds = stored.filter { Files.exists(fileURL(for: $0)) }
        loaded = true
    }

    private func save() {
        JSONStore.write(builds, to: Self.file)
    }

    /// Copies the IPA in, reads its Info.plist (version, build, bundle id, preview?), checks encryption.
    func importIPA(from url: URL, progress: @escaping (TaskProgress) -> Void) async throws -> BedrockBuild {
        if !loaded { load() }
        let relay = ProgressRelay(progress)
        let folder = AppPaths.ensure(AppPaths.bedrockBuilds)
        // Files of other builds are copied, never moved.
        let owned = Set(builds.map(\.ipaFileName))
        relay.send("Importing", "Reading the IPA")

        let staged = folder.appendingPathComponent(".import-\(UUID().uuidString).ipa")
        let inbox = AppPaths.inbox
        var movedFrom: URL?
        // A file that was moved in is the player's only copy: put it back if the import fails.
        defer {
            if let movedFrom {
                try? FileManager.default.moveItem(at: staged, to: movedFrom)
            } else {
                try? FileManager.default.removeItem(at: staged)
            }
        }

        let (info, bytes, moved) = try await Task.detached(priority: .userInitiated) {
            try Files.reading(url) { readable -> (IPAInspector.Info, Int64, URL?) in
                let info = try IPAInspector.inspect(readable)
                let parent = readable.deletingLastPathComponent()
                let loose = Files.isSame(parent, inbox)
                    || Files.isSame(parent, folder) && !owned.contains(readable.lastPathComponent)
                if loose {
                    // Dropped in with the Files app: take it over without a second copy.
                    try FileManager.default.moveItem(at: readable, to: staged)
                } else {
                    try Files.copy(readable, to: staged) { relay.send("Importing", "Copying", $0) }
                }
                return (info, Files.size(staged), loose ? readable : nil)
            }
        }.value
        movedFrom = moved

        var id = "\(info.version)-\(info.build)"
        if builds.contains(where: { $0.id == id && $0.bundleID != info.bundleID }) {
            id += "-" + Files.safeName(info.bundleID)
        }
        let fileName = Files.safeName("Minecraft \(id)") + ".ipa"
        let destination = folder.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: staged, to: destination)
        movedFrom = nil

        let previous = builds.first { $0.id == id }
        let build = BedrockBuild(id: id, version: info.version, build: info.build, bundleID: info.bundleID,
                                 isPreview: info.isPreview, isEncrypted: info.isEncrypted,
                                 ipaFileName: fileName, bytes: bytes,
                                 liveContainerBundleName: previous?.liveContainerBundleName)
        if let previous, previous.ipaFileName != fileName {
            try? FileManager.default.removeItem(at: fileURL(for: previous))
        }
        builds.removeAll { $0.id == id }
        builds.append(build)
        save()
        return build
    }

    func delete(_ build: BedrockBuild) {
        BedrockRuntime.shared.removeInstall(for: build)
        try? FileManager.default.removeItem(at: fileURL(for: build))
        builds.removeAll { $0.id == build.id }
        save()
    }

    func fileURL(for build: BedrockBuild) -> URL { AppPaths.bedrockBuilds.appendingPathComponent(build.ipaFileName) }

    /// The folder name LiveContainer gives a first install of this build: "<bundle id>.app".
    func suggestedBundleName(for build: BedrockBuild) -> String {
        build.bundleID.filter(\.isASCII) + ".app"
    }

    /// Records the folder name LiveContainer installed the build as, so Play can launch it.
    /// An empty name clears it.
    func setLiveContainerBundleName(_ name: String, for build: BedrockBuild) {
        guard let index = builds.firstIndex(where: { $0.id == build.id }) else { return }
        var clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty && !clean.hasSuffix(".app") { clean += ".app" }
        builds[index].liveContainerBundleName = clean.isEmpty ? nil : clean
        save()
    }

    /// True when LiveContainer (with SideStore) is installed and answers its URL scheme.
    var liveContainerAvailable: Bool { DeviceCapabilities.canOpen(scheme: "livecontainer") }
}
