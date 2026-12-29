import Foundation

/// JSON state files in AppPaths.state, written atomically.
enum JSONStore {
    static func url(_ name: String) -> URL {
        AppPaths.ensure(AppPaths.state).appendingPathComponent(name)
    }

    /// Moves (or copies) a file this build can't fully read next to itself, never over an earlier one.
    static func setAside(_ file: URL, copy: Bool = false) {
        let manager = FileManager.default
        var aside = file.appendingPathExtension("damaged")
        var n = 2
        while manager.fileExists(atPath: aside.path) {
            if copy && manager.contentsEqual(atPath: file.path, andPath: aside.path) { return }
            aside = file.appendingPathExtension("damaged\(n)")
            n += 1
        }
        if copy {
            try? manager.copyItem(at: file, to: aside)
        } else {
            try? manager.moveItem(at: file, to: aside)
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, fromJSON object: Any) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: object))
    }

    /// A file with a "schemaVersion" (none means 0). `step` takes version n's JSON to n + 1, in memory:
    /// the file changes only at the next write. Nil when missing; a file that can't be migrated or
    /// decoded is set aside like a damaged one.
    static func read<T>(_ name: String, schema: Int, step: (Int, Any) -> Any?,
                        decode: ([String: Any]) throws -> T) -> T? {
        let file = url(name)
        guard let data = try? Data(contentsOf: file) else { return nil }
        do {
            var json = try JSONSerialization.jsonObject(with: data)
            var version = (json as? [String: Any])?["schemaVersion"] as? Int ?? 0
            // A newer build wrote this: keep its copy, since saving would drop what we don't know.
            if version > schema { setAside(file, copy: true) }
            while version < schema, let next = step(version, json) {
                json = next
                version += 1
            }
            guard version >= schema, let object = json as? [String: Any] else {
                throw BlockintouchError.message("\(name) can't be migrated.")
            }
            return try decode(object)
        } catch {
            setAside(file)
            return nil
        }
    }

    /// Nil when the file is missing or unreadable. A damaged file is set aside, not overwritten.
    static func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let file = url(name)
        guard let data = try? Data(contentsOf: file) else { return nil }
        do {
            let value = try JSONDecoder().decode(type, from: data)
            // Entries left out would be gone after the next write.
            if let partly = value as? PartlyDecoded, partly.dropped > 0 { setAside(file, copy: true) }
            return value
        } catch {
            setAside(file)
            return nil
        }
    }

    static func write<T: Encodable>(_ value: T, to name: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url(name), options: .atomic)
    }
}

protocol PartlyDecoded {
    var dropped: Int { get }
}

/// Decodes an array, dropping the entries that no longer decode instead of losing all of them.
struct LossyArray<Element: Decodable>: Decodable, PartlyDecoded {
    var elements: [Element]
    var dropped = 0

    private struct Entry: Decodable {
        var value: Element?
        init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var found: [Element] = []
        while !container.isAtEnd {
            if let value = try container.decode(Entry.self).value { found.append(value) } else { dropped += 1 }
        }
        elements = found
    }
}

/// Carries a UI progress closure into background work; calls it on the main thread, in order.
final class ProgressRelay: @unchecked Sendable {
    private let handler: (TaskProgress) -> Void

    init(_ handler: @escaping (TaskProgress) -> Void) { self.handler = handler }

    func send(_ title: String, _ detail: String = "", _ fraction: Double? = nil) {
        let progress = TaskProgress(title: title, detail: detail, fraction: fraction)
        if Thread.isMainThread {
            handler(progress)
        } else {
            DispatchQueue.main.async { self.handler(progress) }
        }
    }
}

enum Files {
    /// A single safe path component made from an arbitrary name.
    static func safeName(_ name: String, fallback: String = "Untitled") -> String {
        let banned = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        var clean = name.components(separatedBy: banned).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix(".") { clean.removeFirst() }
        clean = String(clean.prefix(80))
        return clean.isEmpty ? fallback : clean
    }

    /// `directory/name`, or `name 2`, `name 3` ... when that is taken.
    static func unused(_ name: String, in directory: URL) -> URL {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var candidate = directory.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    static func size(_ url: URL) -> Int64 {
        if !isDirectory(url) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    static func modified(_ url: URL) -> Date {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.modificationDate] as? Date ?? .distantPast
    }

    static func isSame(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Big re-importable files stay out of iCloud backups.
    static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    static func requireSpace(_ bytes: Int64) throws {
        let values = try? AppPaths.documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values?.volumeAvailableCapacityForImportantUsage, free > 0, free < bytes {
            let needed = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            throw BlockintouchError.message("Not enough free space. This needs \(needed).")
        }
    }

    /// Reads a file or folder picked in Files: security scope plus a coordinated read, so
    /// iCloud and other providers download it first. Call off the main thread.
    static func reading<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            result = Result { try body(readable) }
        }
        if let result { return try result.get() }
        throw BlockintouchError.message("That file couldn't be opened. Make sure it is downloaded, then try again.")
    }

    static func copy(_ source: URL, to destination: URL, progress: (Double) -> Void) throws {
        let total = max(size(source), 1)
        try requireSpace(total)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw BlockintouchError.message("Couldn't write to Blockintouch's folder.")
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var done: Int64 = 0
        var reported = 0.0
        var more = true
        while more {
            try autoreleasepool {
                guard let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty else { more = false; return }
                try output.write(contentsOf: chunk)
                done += Int64(chunk.count)
                let fraction = min(Double(done) / Double(total), 1)
                if fraction - reported >= 0.01 {
                    reported = fraction
                    progress(fraction)
                }
            }
        }
    }
}
