import Foundation

/// "Repair world" for a Horizon save. The black, torn triangles some worlds showed after being
/// opened again came from the terrain renderer on the iPad's GPU (horizon-patch/ios-terrain-lists.patch
/// fixes that), not from the save itself: Horizon writes level.dat and player data to a temporary file
/// and renames it, so a save cut short keeps the last whole file. Nothing in a world needs fixing for
/// that, but this clears what a world keeps only for drawing, and puts back a file a save left empty:
/// - the far-terrain caches (`far/*.hlod` in each dimension), which Horizon builds again;
/// - `level.dat` or a player's `.dat` that is missing or empty while its `_old` copy is whole.
enum HorizonWorldRepair {
    struct Report: Sendable {
        var clearedCaches = 0
        var restored: [String] = []

        var summary: String {
            var parts: [String] = []
            if clearedCaches > 0 {
                parts.append("Cleared \(clearedCaches) far-terrain cache folder\(clearedCaches == 1 ? "" : "s"); Horizon draws them again.")
            }
            if !restored.isEmpty {
                parts.append("Put back from the last good copy: " + restored.joined(separator: ", ") + ".")
            }
            return parts.isEmpty ? "Nothing needed repairing." : parts.joined(separator: " ")
        }
    }

    static func repair(_ world: URL) throws -> Report {
        guard Files.isDirectory(world) else {
            throw BlockintouchError.message("This world's folder is gone.")
        }
        var report = Report()
        let files = FileManager.default

        // Far-terrain caches: a folder named "far" holding only .hlod files, beside a dimension's
        // region folder. Anything else in it is not Horizon's cache, so it stays.
        for far in folders(named: "far", in: world, depth: 4) {
            let contents = (try? files.contentsOfDirectory(at: far, includingPropertiesForKeys: nil)) ?? []
            guard contents.allSatisfy({ $0.pathExtension == "hlod" }) else { continue }
            try files.removeItem(at: far)
            report.clearedCaches += 1
        }

        // A .dat file missing or empty, with a non-empty `_old` beside it: the save that would have
        // replaced it did not finish.
        var candidates = [world.appendingPathComponent("level.dat")]
        for folder in ["playerdata", "players/data"] {
            let dir = world.appendingPathComponent(folder, isDirectory: true)
            let olds = (try? files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            candidates += olds.filter { $0.pathExtension == "dat_old" }
                .map { $0.deletingPathExtension().appendingPathExtension("dat") }
        }
        for dat in candidates {
            let old = dat.deletingPathExtension().appendingPathExtension("dat_old")
            guard Files.exists(old), Files.size(old) > 0, !Files.exists(dat) || Files.size(dat) == 0 else { continue }
            if Files.exists(dat) { try files.removeItem(at: dat) }
            try files.copyItem(at: old, to: dat)
            report.restored.append(dat.path.replacingOccurrences(of: world.path + "/", with: ""))
        }
        return report
    }

    private static func folders(named name: String, in root: URL, depth: Int) -> [URL] {
        guard depth > 0 else { return [] }
        let children = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)) ?? []
        return children.filter { Files.isDirectory($0) && !isLink($0) }.flatMap { child in
            child.lastPathComponent == name ? [child] : folders(named: name, in: child, depth: depth - 1)
        }
    }

    private static func isLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }
}
