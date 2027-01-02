// Puts a modpack's files into an empty game folder: the listed downloads, each checked, then the
// pack's own files on top. The caller turns that folder into an installation only when all of it
// worked, and deletes it otherwise.

import Foundation
import ZIPFoundation

enum PackBuilder {
    /// The plan inside a pack's zip, whichever kind it is.
    static func read(_ pack: URL) throws -> PackPlan {
        let archive = try Zip.open(pack)
        func data(_ name: String) throws -> Data? {
            guard let entry = archive[name] else { return nil }
            guard entry.uncompressedSize <= 16 << 20 else { throw BlockintouchError.message("This modpack’s index is too big.") }
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            return data
        }
        if let index = try data(PackPlan.indexName) { return try PackPlan.mrpack(index) }
        if let manifest = try data(PackPlan.manifestName) { return try PackPlan.curseforge(manifest) }
        throw BlockintouchError.message("That file isn’t a modpack. Pick a Modrinth .mrpack or a CurseForge modpack .zip.")
    }

    /// `found` are folders to look in, by checksum, for files CurseForge doesn't hand out to apps.
    /// Returns what to tell the player.
    static func build(_ plan: PackPlan, pack: URL, into folder: URL, curse: CurseForge?, found: [URL],
                      progress: @escaping @Sendable (TaskProgress) -> Void) async throws -> [String] {
        let title = "Installing " + plan.name
        var notes: [String] = []
        var downloads: [ContentWeb.Download] = []
        var worlds: [URL] = []
        var copies: [(from: URL, to: URL)] = []
        /// Where CurseForge's files came from, so they can be updated later.
        var records: [ContentRecord] = []

        func inside(_ path: String) -> URL { folder.appendingPathComponent(path) }

        for file in plan.files {
            downloads.append(ContentWeb.Download(name: file.path, urls: file.urls, target: inside(file.path), size: file.size,
                                                 checksum: file.sha512, hash: .sha512))
        }

        if !plan.curseFiles.isEmpty {
            guard let curse else { _ = try CurseForgeKey.client(); return [] }
            progress(TaskProgress(title: title, detail: "Asking CurseForge for \(plan.curseFiles.count) files"))
            var files: [Int: CurseForge.File] = [:]
            var mods: [Int: CurseForge.Mod] = [:]
            for start in stride(from: 0, to: plan.curseFiles.count, by: 100) {
                let chunk = plan.curseFiles[start..<min(start + 100, plan.curseFiles.count)]
                files.merge(try await curse.files(ids: chunk.map(\.fileID))) { first, _ in first }
                mods.merge(try await curse.mods(chunk.map(\.projectID))) { first, _ in first }
            }
            var blocked: [ContentBlocked.File] = []
            var skipped = 0
            for wanted in plan.curseFiles {
                guard let file = files[wanted.fileID] else {
                    if wanted.required {
                        throw BlockintouchError.message("CurseForge no longer has one of this pack’s files (project \(wanted.projectID)).")
                    }
                    skipped += 1
                    continue
                }
                let mod = mods[wanted.projectID]
                let release = file.release
                let target: URL
                let kinds: [ContentKind] = [.mod, .resourcePack, .shaderPack]
                if let mod, let kind = kinds.first(where: { CurseForge.classID($0) == mod.classId }) {
                    records.append(ContentRecord(kind: kind, world: nil, fileName: release.fileName, source: .curseforge,
                                                 projectID: release.projectID, title: mod.name, versionID: release.versionID,
                                                 version: release.version, published: release.published))
                }
                switch mod?.classId {
                case CurseForge.classID(.resourcePack): target = inside("resourcepacks/" + release.fileName)
                case CurseForge.classID(.shaderPack): target = inside("shaderpacks/" + release.fileName)
                case CurseForge.classID(.dataPack): target = inside("datapacks/" + release.fileName)
                case CurseForge.classID(.world):
                    target = inside(".worlds/" + release.fileName)
                    worlds.append(target)
                default: target = inside("mods/" + release.fileName + (wanted.required ? "" : ".disabled"))
                }
                if let url = release.url, ContentWeb.allowedDownload(url) {
                    downloads.append(ContentWeb.Download(name: release.fileName, urls: [url], target: target, size: release.size,
                                                         checksum: release.checksum, hash: .sha1))
                } else if let local = local(release, in: found) {
                    copies.append((local, target))
                } else if wanted.required {
                    blocked.append(ContentBlocked.File(name: mod.map { "\($0.name) (\(release.fileName))" } ?? release.fileName,
                                                       page: CurseForge.page(of: mod, fileID: release.versionID)))
                    if mod?.classId == CurseForge.classID(.world) { worlds.removeLast() }
                } else {
                    skipped += 1
                    if mod?.classId == CurseForge.classID(.world) { worlds.removeLast() }
                }
            }
            if !blocked.isEmpty { throw ContentBlocked(files: blocked) }
            if skipped > 0 { notes.append("\(skipped) optional files weren’t available.") }
        }

        let total = downloads.reduce(Int64(0)) { $0 + $1.size }
        try Files.requireSpace(total + 100 << 20)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let count = downloads.count
        progress(TaskProgress(title: title, detail: count == 0 ? "" : "0 of \(count) files", fraction: 0))
        try await ContentWeb.fetch(downloads) { files, bytes in
            let fraction = total > 0 ? min(1, Double(bytes) / Double(total)) : Double(files) / Double(max(count, 1))
            progress(TaskProgress(title: title, detail: "\(files) of \(count) files", fraction: fraction))
        }
        try Task.checkCancellation()
        for copy in copies {
            try FileManager.default.createDirectory(at: copy.to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: copy.to)
            try FileManager.default.copyItem(at: copy.from, to: copy.to)
        }

        progress(TaskProgress(title: title, detail: "Unpacking the pack’s own files"))
        for overrides in plan.overrides {
            try unpack(pack, folder: overrides, into: folder)
        }
        for world in worlds {
            try JavaContent(instance: folder).installWorld(world, name: world.deletingPathExtension().lastPathComponent)
        }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(".worlds"))
        let content = JavaContent(instance: folder)
        for record in records { content.remember(record) }
        return notes
    }

    /// The same file, already downloaded by the player.
    private static func local(_ release: ContentRelease, in folders: [URL]) -> URL? {
        guard !release.checksum.isEmpty else { return nil }
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let match = files.first(where: { ContentWeb.matches($0, size: release.size, checksum: release.checksum, hash: .sha1) }) {
                return match
            }
        }
        return nil
    }

    /// Copies everything under `folder/` of the zip over the game folder. A path that would leave it
    /// stops the whole pack.
    static func unpack(_ pack: URL, folder: String, into destination: URL) throws {
        let archive = try Zip.open(pack)
        let prefix = folder + "/"
        var chosen: [(entry: Entry, path: String)] = []
        var bytes: Int64 = 0
        for entry in archive where entry.path.hasPrefix(prefix) && entry.type != .directory {
            let relative = String(entry.path.dropFirst(prefix.count))
            if relative.isEmpty || Zip.isClutter(relative) { continue }
            guard entry.type == .file, let clean = ContentRules.safeRelativePath(relative) else {
                throw BlockintouchError.message("This modpack wants to write outside its folder (\(entry.path)), so it wasn’t installed.")
            }
            chosen.append((entry, clean))
            bytes += Int64(clamping: entry.uncompressedSize)
        }
        try Files.requireSpace(bytes)
        for (entry, path) in chosen {
            try Task.checkCancellation()
            try autoreleasepool {
                let target = destination.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if Files.exists(target) { try FileManager.default.removeItem(at: target) }
                _ = try archive.extract(entry, to: target)
            }
        }
    }
}
