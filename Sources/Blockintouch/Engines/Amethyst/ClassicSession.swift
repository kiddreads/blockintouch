// What Classic Java or Geode did while it had the screen. Both send the JVM's and the game's output to
// latestlog.txt in their folder (Documents/Java, Documents/Geode); while Java runs it is copied into blockintouch.log (rate limited,
// secrets masked), and a marker says whether the session ended cleanly, so the next start can
// report what happened.

import Foundation
import UIKit

enum ClassicSession {
    struct Marker: Codable {
        enum Status: String, Codable { case running, exited, closed }
        var started: Date
        var profile: String
        var version: String
        /// Relative to Documents: the container's path changes between installs.
        var gameDirectory: String
        var status: Status = .running
        /// The first line that said Java failed.
        var failure: String?
        var inBackground = false
        /// How JIT stood when Java started.
        var jit: String?
        /// EngineKind; none in markers from before Geode: Classic Java.
        var engine: String?
        /// The app's memory a moment before the end, and when that was.
        var memory: String?
        var lastSeen: Date?

        var kind: EngineKind { engine.flatMap(EngineKind.init(rawValue:)) ?? .amethyst }
        /// The engine's folder in Documents.
        var folder: String { kind == .geode ? "Geode" : "Java" }
        var home: URL { AppPaths.documents.appendingPathComponent(folder, isDirectory: true) }
        var log: URL { home.appendingPathComponent("latestlog.txt") }
    }

    struct Report {
        var title: String
        var message: String
        /// The installation it was, for crash help.
        var profileID: UUID?
    }

    private static var markerFile: URL { Log.directory.appendingPathComponent("classic-session.json") }

    // Everything below `queue` is only touched on it.
    private static let queue = DispatchQueue(label: "com.blockintouch.classic-log", qos: .utility)
    private static var marker: Marker?
    private static var timer: DispatchSourceTimer?
    private static var offset: UInt64 = 0
    private static var partial = Data()
    private static var allowance = 0.0
    private static var refilled = Date()
    private static var skipped = 0
    private static var observed = false
    private static var noted = Date.distantPast

    private static let burst = 600.0
    private static let perSecond = 20.0

    // MARK: While Java runs

    /// Right before the engine takes the screen.
    static func begin(profile: GameProfile, version: String, jit: String) {
        queue.sync {
            let folder = AppPaths.instance(profile).pathComponents.suffix(2).joined(separator: "/")
            marker = Marker(started: Date(), profile: profile.name, version: version, gameDirectory: folder, jit: jit,
                            engine: profile.engine.rawValue)
            save()
            offset = 0
            partial = Data()
            allowance = burst
            refilled = Date()
            skipped = 0
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now() + 0.5, repeating: 0.5)
            source.setEventHandler {
                drain()
                noteMemory()
            }
            source.resume()
            timer?.cancel()
            timer = source
        }
        observe()
    }

    /// The engine didn't start the game.
    static func cancel() {
        queue.sync {
            timer?.cancel()
            timer = nil
            marker = nil
            try? FileManager.default.removeItem(at: markerFile)
        }
    }

    private static func observe() {
        guard !observed else { return }
        observed = true
        // Minecraft's Quit calls exit(0); a crash calls exit with a code after printing why.
        atexit {
            ClassicSession.update(flush: true) { if $0.status == .running { $0.status = .exited } }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            update(flush: true) { if $0.status == .running { $0.status = .closed } }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
            update(flush: true) { $0.inBackground = true }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in
            update(flush: false) { $0.inBackground = false }
        }
    }

    private static func update(flush: Bool, _ change: (inout Marker) -> Void) {
        queue.sync {
            if flush { drain() }
            guard var current = marker else { return }
            change(&current)
            marker = current
            save()
        }
    }

    private static func save() {
        guard let marker else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        _ = AppPaths.ensure(Log.directory)
        try? encoder.encode(marker).write(to: markerFile, options: .atomic)
    }

    /// Every two seconds: a crash iOS makes leaves no other trace of how much memory there was.
    private static func noteMemory() {
        guard marker != nil, Date().timeIntervalSince(noted) >= 2 else { return }
        noted = Date()
        marker?.memory = MemoryNow.text
        marker?.lastSeen = noted
        save()
    }

    /// Copies what Java has written since the last look.
    private static func drain() {
        guard let marker, let handle = try? FileHandle(forReadingFrom: marker.log) else { return }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        if end < offset { offset = 0 }
        // far behind (a flood): keep the newest part
        if end - offset > 1 << 19 {
            Log.notice(.java, "… \((end - offset - (1 << 19)) / 1024) KB of Java output not copied (see \(marker.folder)/latestlog.txt)")
            offset = end - (1 << 19)
            partial = Data()
        }
        guard end > offset, (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: Int(end - offset)), !data.isEmpty else { return }
        offset += UInt64(data.count)
        partial.append(data)
        while let newline = partial.firstIndex(of: UInt8(ascii: "\n")) {
            let line = partial[partial.startIndex..<newline]
            take(String(decoding: line.prefix(2000), as: UTF8.self))
            partial.removeSubrange(partial.startIndex...newline)
        }
        if partial.count > 1 << 16 { partial = Data() }
    }

    private static func take(_ line: String) {
        if line.isEmpty { return }
        let failed = failure(in: line)
        if failed, marker?.failure == nil {
            marker?.failure = Log.redact(line)
            save()
        }
        let now = Date()
        allowance = min(burst, allowance + now.timeIntervalSince(refilled) * perSecond)
        refilled = now
        // errors get through even when the game is chatty
        guard allowance >= 1 || failed else {
            skipped += 1
            return
        }
        allowance -= 1
        if skipped > 0 {
            Log.notice(.java, "… \(skipped) lines not copied (see \(marker?.folder ?? "Java")/latestlog.txt)")
            skipped = 0
        }
        if failed { Log.error(.java, line) } else { Log.info(.java, line) }
    }

    private static func failure(in line: String) -> Bool {
        if line.contains("abort() called") || line.contains("A fatal error has been detected")
            || line.contains("Game crashed!") || line.contains("java.lang.OutOfMemoryError") { return true }
        // Amethyst's "exit(N) called"
        guard let range = line.range(of: #"exit\(-?\d+\) called"#, options: .regularExpression) else { return false }
        return !line[range].hasPrefix("exit(0)")
    }

    // MARK: Next start

    /// Once per process, before Java can start again (that rotates latestlog.txt).
    /// Returns what to tell the player when the last session didn't end cleanly.
    static func recover() -> Report? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: markerFile) else { return nil }
        try? FileManager.default.removeItem(at: markerFile)
        guard let last = try? decoder.decode(Marker.self, from: data) else { return nil }
        let instance = AppPaths.documents.appendingPathComponent(last.gameDirectory)
        // Minecraft can write a crash report and still leave politely
        if last.status == .exited && last.failure == nil && !CrashFiles.hasReport(instance, since: last.started) {
            CrashFiles.forget(instance)
            return nil
        }

        let when = last.started.formatted(date: .abbreviated, time: .shortened)
        let session = "\"\(last.profile)\" \(last.version), started \(when)"
        let engine = last.kind == .geode ? "Geode" : "Classic Java"
        let lines = tail(last.log, last: 60)
        let closedByPlayer = last.status == .closed && last.failure == nil
        // Amethyst's last line before the JVM itself writes anything
        let whileStarting = lines.last.map { $0.contains("Calling JLI_Launch") } ?? false
        if closedByPlayer {
            Log.notice(.java, "Previous \(engine) session was closed from the app switcher (\(session))")
        } else {
            Log.error(.java, "Previous \(engine) session ended unexpectedly (\(session))")
        }
        let reason = last.failure.map { "Java reported: \($0)" }
            ?? (closedByPlayer ? "It was closed while running."
                : last.inBackground ? "iOS ended it while it was in the background."
                : whileStarting ? "It stopped while Java was starting, before Java wrote anything."
                : "Java printed no error: iOS may have ended it (out of memory), or it froze and was closed.")
        Log.notice(.java, reason)
        if let memory = last.memory, let seen = last.lastSeen {
            Log.notice(.java, "Last seen \(Int(seen.timeIntervalSince(last.started))) s after it started: \(memory)")
        }
        if let jit = last.jit { Log.notice(.java, "JIT when Java started: " + jit) }
        write("Last lines of Java's output (\(last.folder)/latestlog.txt)", lines)
        writeReports(since: last.started, gameDirectory: instance, home: last.home)
        if closedByPlayer { return nil }
        LaunchBreadcrumb.endedUnexpectedly(last.kind)
        let profileID = UUID(uuidString: instance.lastPathComponent)
        if let found = CrashFiles.examine(log: last.log, instance: instance, since: last.started, engine: last.kind) {
            Log.notice(.java, "Crash help: \(found.kind.rawValue): \(found.message)")
            return Report(title: found.title, message: "\(found.message)\n\n\(found.advice)", profileID: profileID)
        }
        let final = lines.last.map { "\n\nLast line: " + String(Log.redact($0).prefix(200)) } ?? ""
        return Report(title: "Java closed unexpectedly",
                      message: "Minecraft \(last.version) didn’t close normally. \(String(reason.prefix(300)))\(final)\n\n"
                          + "The details are in Blockintouch’s log.",
                      profileID: profileID)
    }

    /// The JVM's own crash file, Minecraft's crash report and the end of its log.
    private static func writeReports(since start: Date, gameDirectory: URL, home: URL) {
        let manager = FileManager.default
        func newest(in folder: URL, where matches: (String) -> Bool) -> URL? {
            let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            return files.filter { matches($0.lastPathComponent) }
                .compactMap { url -> (URL, Date)? in
                    let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    return date.flatMap { $0 >= start ? (url, $0) : nil }
                }
                .max { $0.1 < $1.1 }?.0
        }
        let places = [gameDirectory, home, home.appendingPathComponent("instances/default"),
                      URL(fileURLWithPath: NSTemporaryDirectory())]
        for folder in places {
            guard let file = newest(in: folder, where: { $0.hasPrefix("hs_err_pid") }) else { continue }
            write("Java's crash file \(file.lastPathComponent)", head(file, first: 60))
            break
        }
        if let file = newest(in: gameDirectory.appendingPathComponent("crash-reports"), where: { $0.hasSuffix(".txt") }) {
            write("Minecraft's crash report \(file.lastPathComponent)", head(file, first: 60))
        }
        if let file = newest(in: gameDirectory.appendingPathComponent("logs"), where: { $0 == "latest.log" }) {
            write("Last lines of Minecraft's latest.log", tail(file, last: 30))
        }
    }

    private static func write(_ title: String, _ lines: [String]) {
        guard !lines.isEmpty else { return }
        Log.notice(.java, "--- \(title) ---")
        for line in lines { Log.info(.java, String(line.prefix(2000))) }
    }

    private static func head(_ file: URL, first: Int) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 1 << 16)) ?? Data()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").prefix(first).map(String.init)
    }

    private static func tail(_ file: URL, last: Int) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: end > 1 << 16 ? end - (1 << 16) : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").suffix(last).map(String.init)
    }
}
