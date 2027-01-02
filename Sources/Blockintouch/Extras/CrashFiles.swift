// The files crash help reads (latestlog.txt, crash reports), what it remembers, and turning a mod
// off and on again. File work: off the main thread for anything big.

import Foundation
import ZIPFoundation

enum CrashFiles {
    struct Remembered: Codable, Equatable, Sendable {
        var date: Date
        var diagnosis: CrashDiagnosis
    }

    private static func memory(_ instance: URL) -> URL { instance.appendingPathComponent("blockintouch-last-crash.json") }

    /// After a run that ended badly: reads what it left, and keeps the answer with the installation.
    static func examine(log: URL?, instance: URL, since start: Date, engine: EngineKind) -> CrashDiagnosis? {
        var text = log.map { tail($0) } ?? ""
        if let game = newest(instance.appendingPathComponent("logs"), since: start, where: { $0 == "latest.log" }) {
            text = tail(game) + "\n" + text
        }
        let report = newest(instance.appendingPathComponent("crash-reports"), since: start, where: { $0.hasSuffix(".txt") })
        let diagnosis = CrashAnalyzer.diagnose(log: text, report: report.map { head($0) }, engine: engine)
        guard let diagnosis else {
            try? FileManager.default.removeItem(at: memory(instance))
            return nil
        }
        try? JSONEncoder().encode(Remembered(date: start, diagnosis: diagnosis)).write(to: memory(instance), options: .atomic)
        return diagnosis
    }

    static func forget(_ instance: URL) {
        try? FileManager.default.removeItem(at: memory(instance))
    }

    static func hasReport(_ instance: URL, since start: Date) -> Bool {
        newest(instance.appendingPathComponent("crash-reports"), since: start, where: { $0.hasSuffix(".txt") }) != nil
    }

    static func remembered(_ instance: URL) -> Remembered? {
        (try? Data(contentsOf: memory(instance))).flatMap { try? JSONDecoder().decode(Remembered.self, from: $0) }
    }

    /// The last failed run, or a newer crash report the game left since.
    static func latest(_ instance: URL, engine: EngineKind) -> Remembered? {
        let known = remembered(instance)
        guard let file = newest(instance.appendingPathComponent("crash-reports"), since: known?.date ?? .distantPast,
                                where: { $0.hasSuffix(".txt") }),
              known == nil || Files.modified(file) > known!.date.addingTimeInterval(6 * 3600),
              let diagnosis = CrashAnalyzer.diagnose(log: "", report: head(file), engine: engine) else { return known }
        return Remembered(date: Files.modified(file), diagnosis: diagnosis)
    }

    static func newestReport(_ instance: URL) -> URL? {
        newest(instance.appendingPathComponent("crash-reports"), since: .distantPast) { $0.hasSuffix(".txt") }
    }

    private static func newest(_ folder: URL, since start: Date, where matches: (String) -> Bool) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { matches($0.lastPathComponent) && Files.modified($0) >= start }
            .max { Files.modified($0) < Files.modified($1) }
    }

    private static func head(_ file: URL, bytes: Int = 1 << 20) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        return String(decoding: (try? handle.read(upToCount: bytes)) ?? Data(), as: UTF8.self)
    }

    /// The cause is at the end (a log cut off at its start is short), and this runs at app start.
    private static func tail(_ file: URL, bytes: UInt64 = 384 << 10) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: end > bytes ? end - bytes : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }

    // MARK: Mods

    private static func mods(_ instance: URL) -> URL { instance.appendingPathComponent("mods", isDirectory: true) }

    /// The jar in mods/ whose own metadata says `id`; nil when it is bundled inside another one.
    static func jar(ofMod id: String, in instance: URL) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: mods(instance), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "jar" }.first { ids(in: $0).contains(id) }
    }

    static func ids(in jar: URL) -> [String] {
        guard let archive = try? Zip.open(jar) else { return [] }
        func read(_ path: String) -> Data? {
            guard let entry = archive[path], entry.uncompressedSize < 1 << 20 else { return nil }
            var data = Data()
            _ = try? archive.extract(entry) { data.append($0) }
            return data
        }
        var ids: [String] = []
        if let data = read("fabric.mod.json"), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let id = json["id"] as? String { ids.append(id) }
        if let data = read("quilt.mod.json"), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let id = (json["quilt_loader"] as? [String: Any])?["id"] as? String { ids.append(id) }
        for path in ["META-INF/mods.toml", "META-INF/neoforge.mods.toml"] {
            guard let data = read(path) else { continue }
            // only the [[mods]] tables: dependencies name other mods with the same key
            var inMod = false
            for line in String(decoding: data, as: UTF8.self).components(separatedBy: .newlines) {
                let line = line.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") { inMod = line.hasPrefix("[[mods]]") }
                else if inMod, let match = line.firstMatch(of: #/^modId\s*=\s*["']([\w-]+)["']/#) {
                    ids.append(String(match.1))
                }
            }
        }
        return ids
    }

    /// x.jar becomes x.jar.disabled, which no loader reads. Returns the new file.
    @discardableResult
    static func turnOff(_ jar: URL) throws -> URL {
        let target = jar.appendingPathExtension("disabled")
        if Files.exists(target) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.moveItem(at: jar, to: target)
        return target
    }

    static func turnedOff(_ instance: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: mods(instance), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.lowercased().hasSuffix(".jar.disabled") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func turnOn(_ file: URL) throws {
        let target = file.deletingPathExtension()
        guard !Files.exists(target) else {
            throw BlockintouchError.message(target.lastPathComponent + " is there already.")
        }
        try FileManager.default.moveItem(at: file, to: target)
    }
}
