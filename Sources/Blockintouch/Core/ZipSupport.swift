import Foundation
import ZIPFoundation

/// Careful unzipping: no path escapes, no symlinks, no macOS clutter.
enum Zip {
    struct Member {
        var path: String   // cleaned, relative, "/"-separated
        var entry: Entry
    }

    static func open(_ url: URL) throws -> Archive {
        do {
            return try Archive(url: url, accessMode: .read)
        } catch {
            throw BlockintouchError.message("That file isn't a readable zip.")
        }
    }

    /// The regular files of the archive with safe paths.
    static func files(_ archive: Archive) -> [Member] {
        var members: [Member] = []
        for entry in archive where entry.type == .file {
            guard let path = safePath(entry.path), !isClutter(path) else { continue }
            members.append(Member(path: path, entry: entry))
        }
        return members
    }

    static func safePath(_ path: String) -> String? {
        guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }

    static func isClutter(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0 == "__MACOSX" || $0 == ".DS_Store" || $0.hasPrefix("._") }
    }

    /// The folder ("" or "a/b/") holding the shallowest file called `name`, at most `maxDepth` folders down.
    static func root(holding name: String, in members: [Member], maxDepth: Int) -> String? {
        var best: (depth: Int, prefix: String)?
        for member in members {
            let parts = member.path.split(separator: "/")
            guard let last = parts.last, last == Substring(name), parts.count - 1 <= maxDepth else { continue }
            if best == nil || parts.count - 1 < best!.depth {
                best = (parts.count - 1, parts.dropLast().map { $0 + "/" }.joined())
            }
        }
        return best?.prefix
    }

    /// Extracts the members under `prefix` into `destination`, without the prefix.
    static func extract(_ members: [Member], under prefix: String, from archive: Archive,
                        to destination: URL, progress: (Double) -> Void) throws {
        let chosen = members.filter { $0.path.hasPrefix(prefix) }
        let total = max(chosen.reduce(Int64(0)) { $0 + Int64(clamping: $1.entry.uncompressedSize) }, 1)
        try Files.requireSpace(total)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        var done: Int64 = 0
        var reported = 0.0
        for member in chosen {
            try autoreleasepool {
                let target = destination.appendingPathComponent(String(member.path.dropFirst(prefix.count)))
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !Files.exists(target) {
                    _ = try archive.extract(member.entry, to: target)
                }
            }
            done += Int64(clamping: member.entry.uncompressedSize)
            let fraction = min(Double(done) / Double(total), 1)
            if fraction - reported >= 0.01 {
                reported = fraction
                progress(fraction)
            }
        }
    }
}
