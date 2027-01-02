// The worlds of one installation (saves/): read level.dat, back up, restore, duplicate, rename,
// delete. Nothing here replaces or removes a world before its successor is safely in place.
// All of it is file work: call it off the main thread.

import Foundation
import ZIPFoundation

struct WorldInfo: Identifiable, Hashable, Sendable {
    var id: String { folder.path }
    var folder: URL
    var name: String
    var mode: String = ""
    var cheats = false
    var lastPlayed: Date?
    /// The Minecraft version that saved it last.
    var version: String?
    var bytes: Int64 = 0
    var icon: URL?
    /// level.dat couldn't be read.
    var damaged = false

    var folderName: String { folder.lastPathComponent }
}

struct WorldBackup: Identifiable, Hashable, Sendable {
    var id: String { file.path }
    var file: URL
    var made: Date
    var bytes: Int64
}

enum WorldStore {
    static func saves(_ instance: URL) -> URL { instance.appendingPathComponent("saves", isDirectory: true) }

    /// "World Backups/<name> <start of id>". A renamed installation keeps its folder.
    static func backupsFolder(in documents: URL, name: String, id: UUID) -> URL {
        let all = documents.appendingPathComponent("World Backups", isDirectory: true)
        let tag = String(id.uuidString.prefix(8))
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: all.path))?.first { $0.hasSuffix(" " + tag) }
        return all.appendingPathComponent(existing ?? Files.safeName(name, fallback: "Worlds") + " " + tag, isDirectory: true)
    }

    /// Most recently played first. Hidden folders (work in progress) aren't worlds.
    static func list(_ instance: URL) -> [WorldInfo] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: saves(instance), includingPropertiesForKeys: nil,
                                                                     options: .skipsHiddenFiles)) ?? []
        return folders.filter { Files.isDirectory($0) }.compactMap { folder -> WorldInfo? in
            let level = folder.appendingPathComponent("level.dat")
            let old = folder.appendingPathComponent("level.dat_old")
            guard Files.exists(level) || Files.exists(old) else { return nil }
            var info = info(level) ?? {
                var unreadable = WorldInfo(folder: folder, name: folder.lastPathComponent)
                unreadable.damaged = true
                return unreadable
            }()
            info.folder = folder
            if info.name.isEmpty { info.name = folder.lastPathComponent }
            if info.lastPlayed == nil { info.lastPlayed = Files.modified(level) }
            let icon = folder.appendingPathComponent("icon.png")
            info.icon = Files.exists(icon) ? icon : nil
            info.bytes = Files.size(folder)
            return info
        }
        .sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
    }

    // MARK: level.dat

    private static func document(_ level: URL) throws -> NBTDocument {
        try NBT.read(Data(contentsOf: level))
    }

    /// Nil when level.dat can't be read.
    static func info(_ level: URL) -> WorldInfo? {
        guard let data = (try? document(level))?.root["Data"]?.compound else { return nil }
        var info = WorldInfo(folder: level.deletingLastPathComponent(), name: data["LevelName"]?.text ?? "")
        let hardcore = data["hardcore"]?.number == 1
            || data["difficulty_settings"]?.compound?["hardcore"]?.number == 1
        switch data["GameType"]?.number {
        case 0: info.mode = hardcore ? "Hardcore" : "Survival"
        case 1: info.mode = "Creative"
        case 2: info.mode = "Adventure"
        case 3: info.mode = "Spectator"
        default: info.mode = ""
        }
        info.cheats = data["allowCommands"]?.number == 1
        if let played = data["LastPlayed"]?.number, played > 0 {
            info.lastPlayed = Date(timeIntervalSince1970: Double(played) / 1000)
        }
        info.version = data["Version"]?.compound?["Name"]?.text
        return info
    }

    /// Changes the world's name inside level.dat; the folder keeps its name, as in Minecraft.
    static func rename(_ world: URL, to name: String) throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 200 else {
            throw BlockintouchError.message("Give the world a shorter name that isn’t empty.")
        }
        let level = world.appendingPathComponent("level.dat")
        let original = try Data(contentsOf: level)
        var document = try NBT.read(original)
        guard var data = document.root["Data"]?.compound else { throw NBT.Damaged() }
        data["LevelName"] = .string(NBTString(clean))
        document.root["Data"] = .compound(data)
        var out = NBT.write(document)
        if NBT.isGzip(original) { out = try NBT.gzip(out) }
        // Minecraft's own habit: the previous level.dat stays as level.dat_old
        try SafeFile.replace(level, with: out, keeping: world.appendingPathComponent("level.dat_old"))
    }

    // MARK: Copies

    /// A copy under a free folder name, renamed so the two can be told apart in the game.
    @discardableResult
    static func duplicate(_ world: URL) throws -> URL {
        let saves = world.deletingLastPathComponent()
        try Files.requireSpace(Files.size(world))
        let staging = saves.appendingPathComponent(".copy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.copyItem(at: world, to: staging)
        let name = info(staging.appendingPathComponent("level.dat"))?.name ?? world.lastPathComponent
        // a world whose level.dat can't be read is still copied
        try? rename(staging, to: String(name.prefix(60)) + " copy")
        let target = Files.unused(world.lastPathComponent + " copy", in: saves)
        try FileManager.default.moveItem(at: staging, to: target)
        return target
    }

    /// Zips the world, its folder included, into `backups`.
    static func backup(_ world: URL, into backups: URL, date: Date = Date()) throws -> URL {
        let manager = FileManager.default
        try Files.requireSpace(Files.size(world))
        try manager.createDirectory(at: backups, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH.mm"
        // built under a hidden name: a half-written zip never looks like a backup
        let staging = backups.appendingPathComponent(".\(UUID().uuidString).part")
        defer { try? manager.removeItem(at: staging) }
        try manager.zipItem(at: world, to: staging, shouldKeepParent: true, compressionMethod: .deflate)
        let target = Files.unused("\(Files.safeName(world.lastPathComponent, fallback: "World")) \(stamp.string(from: date)).zip", in: backups)
        try manager.moveItem(at: staging, to: target)
        return target
    }

    static func backups(in folder: URL) -> [WorldBackup] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                   options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "zip" }
            .map { WorldBackup(file: $0, made: Files.modified($0), bytes: Files.size($0)) }
            .sorted { $0.made > $1.made }
    }

    /// Unpacks a world zip (a backup or one from elsewhere) into `saves`. A world already under the
    /// same folder name is never touched unless `replacing`, and then it is renamed, not removed.
    @discardableResult
    static func restore(_ zip: URL, into saves: URL, replacing: Bool = false) throws -> URL {
        let manager = FileManager.default
        let archive = try Zip.open(zip)
        let members = Zip.files(archive)
        guard let prefix = Zip.root(holding: "level.dat", in: members, maxDepth: 2) else {
            throw BlockintouchError.message("There is no Minecraft world in that zip.")
        }
        try manager.createDirectory(at: saves, withIntermediateDirectories: true)
        let staging = saves.appendingPathComponent(".restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        try Zip.extract(members, under: prefix, from: archive, to: staging) { _ in }
        guard info(staging.appendingPathComponent("level.dat")) != nil else {
            throw BlockintouchError.message("That world’s level.dat is damaged, so nothing was changed.")
        }

        var folderName = prefix.split(separator: "/").last.map(String.init)
            ?? zip.deletingPathExtension().lastPathComponent
        folderName = Files.safeName(folderName, fallback: "World")
        let wanted = saves.appendingPathComponent(folderName, isDirectory: true)
        if replacing && Files.exists(wanted) {
            let aside = Files.unused(folderName + " (before restore)", in: saves)
            try manager.moveItem(at: wanted, to: aside)
            do {
                try manager.moveItem(at: staging, to: wanted)
            } catch {
                try? manager.moveItem(at: aside, to: wanted)
                throw error
            }
            return wanted
        }
        let target = Files.unused(folderName, in: saves)
        try manager.moveItem(at: staging, to: target)
        return target
    }

    /// Removes a world; only a folder directly inside `saves`.
    static func delete(_ world: URL, in saves: URL) throws {
        guard Files.isSame(world.deletingLastPathComponent(), saves), world.lastPathComponent != "..",
              Files.isDirectory(world) else {
            throw BlockintouchError.message("That isn’t a world of this installation.")
        }
        try FileManager.default.removeItem(at: world)
    }
}

/// Replaces a small file in one step, so a crash leaves either the old one or the new one.
enum SafeFile {
    static func replace(_ file: URL, with data: Data, keeping previous: URL? = nil) throws {
        let manager = FileManager.default
        let staging = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent)-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: staging) }
        try data.write(to: staging)
        // on disk before the old one goes
        if let handle = try? FileHandle(forUpdating: staging) {
            try? handle.synchronize()
            try? handle.close()
        }
        if let previous, manager.fileExists(atPath: file.path) {
            try? manager.removeItem(at: previous)
            try manager.copyItem(at: file, to: previous)
        }
        guard rename(staging.path, file.path) == 0 else {
            throw BlockintouchError.message("\(file.lastPathComponent) couldn’t be saved. Free some space and try again.")
        }
    }
}
