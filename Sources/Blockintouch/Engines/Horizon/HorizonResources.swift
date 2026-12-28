import Foundation
import SwiftUI

/// Horizon's prepared resources (horizon-prepare output, made on a computer from your own 26.4.1).
@MainActor
final class HorizonResources: ObservableObject {
    static let minecraftVersion = "26.4.1"
    /// Minecraft 26.4.1's data version; Horizon refuses resources with any other.
    private nonisolated static let dataVersion = 5141

    @Published var installedVersions: [String] = []

    init() {}

    func load() {
        let root = AppPaths.ensure(AppPaths.horizonResources)
        Files.excludeFromBackup(root)
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                     options: .skipsHiddenFiles)) ?? []
        installedVersions = folders.filter { (try? Self.validate($0)) != nil }
            .map(\.lastPathComponent).sorted()
    }

    /// Accepts a .zip of the prepared folder, or the folder itself (from Files). Validates it.
    func importResources(from url: URL, progress: @escaping (TaskProgress) -> Void) async throws {
        let relay = ProgressRelay(progress)
        let root = AppPaths.ensure(AppPaths.horizonResources)
        let destination = folder(for: Self.minecraftVersion)
        relay.send("Importing Horizon resources", "Checking")

        try await Task.detached(priority: .userInitiated) {
            try Files.reading(url) { source in
                if Files.isSame(source, destination) {
                    try Self.validate(source)
                    return
                }
                let staging = root.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: staging) }
                let report = { relay.send("Importing Horizon resources", "Copying files", $0) }
                if Files.isDirectory(source) {
                    try Self.copyFolder(source, to: staging, progress: report)
                } else {
                    try Self.unzip(source, to: staging, progress: report)
                }
                try Self.validate(staging)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: staging, to: destination)
            }
        }.value
        load()
    }

    func delete(version: String) {
        guard !version.isEmpty, !version.contains("/"), !version.hasPrefix(".") else { return }
        try? FileManager.default.removeItem(at: folder(for: version))
        load()
    }

    func folder(for version: String) -> URL { AppPaths.horizonResources.appendingPathComponent(version, isDirectory: true) }

    nonisolated static var engineLibraryPath: String {
        (Bundle.main.privateFrameworksPath ?? Bundle.main.bundlePath + "/Frameworks") + "/libhorizon_ios.dylib"
    }

    /// True when Frameworks/libhorizon_ios.dylib shipped in this build of the app.
    var engineIncluded: Bool { FileManager.default.fileExists(atPath: Self.engineLibraryPath) }

    /// horizon-prepare writes horizon-resources.json (what was prepared) and, only once it has
    /// finished, horizon-prepare.json. The game reads block-tags.json and assets/.
    nonisolated static func validate(_ folder: URL) throws {
        let wrong = BlockintouchError.message("These aren't Horizon resources. Zip the folder horizon-prepare made.")
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("horizon-resources.json")),
              let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { throw wrong }
        if let version = manifest["minecraft"] as? String, version != "26.4.1" {
            throw BlockintouchError.message("These resources are for Minecraft \(version). Horizon needs 26.4.1.")
        }
        if let found = manifest["data_version"] as? Int, found != dataVersion {
            throw BlockintouchError.message("These resources don't match Horizon's 26.4.1. Prepare them again.")
        }
        guard Files.exists(folder.appendingPathComponent("horizon-prepare.json")) else {
            throw BlockintouchError.message("Preparation didn't finish. Run horizon-prepare with --complete, then import again.")
        }
        guard Files.exists(folder.appendingPathComponent("block-tags.json")),
              Files.isDirectory(folder.appendingPathComponent("assets"))
        else { throw wrong }
    }

    /// The prepared files may sit at the top of the zip or inside wrapper folders.
    private nonisolated static func unzip(_ source: URL, to staging: URL, progress: (Double) -> Void) throws {
        let archive = try Zip.open(source)
        let members = Zip.files(archive)
        guard let prefix = Zip.root(holding: "horizon-resources.json", in: members, maxDepth: 3) else {
            throw BlockintouchError.message("These aren't Horizon resources. Zip the folder horizon-prepare made.")
        }
        // .local/ holds the preparer's scratch files.
        let wanted = members.filter { !$0.path.dropFirst(prefix.count).hasPrefix(".local/") }
        try Zip.extract(wanted, under: prefix, from: archive, to: staging, progress: progress)
    }

    private nonisolated static func copyFolder(_ source: URL, to staging: URL, progress: (Double) -> Void) throws {
        let manager = FileManager.default
        // The pick may be the prepared folder or a folder around it.
        let children = (try? manager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil,
                                                          options: .skipsHiddenFiles)) ?? []
        guard let root = ([source] + children).first(where: {
            Files.exists($0.appendingPathComponent("horizon-resources.json"))
        }) else {
            throw BlockintouchError.message("That folder has no horizon-resources.json. Pick the folder horizon-prepare made.")
        }
        var files: [String] = []
        if let walker = manager.enumerator(atPath: root.path) {
            while let path = walker.nextObject() as? String {
                let type = walker.fileAttributes?[.type] as? FileAttributeType
                let name = (path as NSString).lastPathComponent
                if type == .typeDirectory && name == ".local" {
                    walker.skipDescendants()
                } else if type == .typeRegular && name != ".DS_Store" {
                    files.append(path)
                }
            }
        }
        try Files.requireSpace(Files.size(root))
        var reported = 0.0
        for (index, path) in files.enumerated() {
            let target = staging.appendingPathComponent(path)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: root.appendingPathComponent(path), to: target)
            let fraction = Double(index + 1) / Double(files.count)
            if fraction - reported >= 0.01 {
                reported = fraction
                progress(fraction)
            }
        }
    }
}
