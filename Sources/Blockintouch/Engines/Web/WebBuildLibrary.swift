// The imported browser builds: Documents/Web Builds/<id>/, listed in web-builds.json.

import Combine
import Foundation

@MainActor
final class WebBuildLibrary: ObservableObject {
    static let shared = WebBuildLibrary()
    private static let file = "web-builds.json"

    @Published private(set) var builds: [WebBuild] = []

    nonisolated static var directory: URL { AppPaths.documents.appendingPathComponent("Web Builds", isDirectory: true) }

    private init() { load() }

    func load() {
        let stored = JSONStore.read(LossyArray<WebBuild>.self, from: Self.file)?.elements ?? []
        builds = stored.filter { Files.isDirectory(folder($0)) }
    }

    private func save() { JSONStore.write(builds, to: Self.file) }

    func build(_ id: String) -> WebBuild? { builds.first { $0.id == id } }

    func folder(_ build: WebBuild) -> URL { Self.directory.appendingPathComponent(build.id, isDirectory: true) }

    func importBuild(from url: URL, progress: @escaping (TaskProgress) -> Void) async throws -> WebBuild {
        let relay = ProgressRelay(progress)
        relay.send("Importing web client", url.lastPathComponent)
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        let folder = AppPaths.ensure(Self.directory)
        let staging = folder.appendingPathComponent(".import-" + suffix, isDirectory: true)
        let build = try await Task.detached(priority: .userInitiated) { () -> WebBuild in
            defer { try? FileManager.default.removeItem(at: staging) }
            let build = try Files.reading(url) { source in
                try WebBuildImporter.build(from: source, into: staging, suffix: suffix) { detail, fraction in
                    relay.send("Importing web client", detail, fraction)
                }
            }
            try FileManager.default.moveItem(at: staging, to: folder.appendingPathComponent(build.id, isDirectory: true))
            return build
        }.value
        Files.excludeFromBackup(Self.directory)
        builds.append(build)
        save()
        Log.info(.web, "Imported web client \(build.name) (\(build.versionText)\(build.isWasm ? ", WebAssembly" : ""))")
        return build
    }

    func rename(_ build: WebBuild, to name: String) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !name.isEmpty, let index = builds.firstIndex(where: { $0.id == build.id }) else { return }
        builds[index].name = name
        save()
    }

    func delete(_ build: WebBuild) throws {
        let folder = folder(build)
        if Files.exists(folder) { try FileManager.default.removeItem(at: folder) }
        builds.removeAll { $0.id == build.id }
        save()
    }
}
