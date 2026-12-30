// Unified logging: os.Logger, a rotating file in Documents/Logs (visible in Files), a live tail for
// the Logs screen, Horizon's stdout/stderr, and breadcrumbs about the last launch.
// Callable from any thread or actor. Secrets are masked before anything is written.

import Foundation
import os

enum LogLevel: Int, CaseIterable, Comparable, Sendable {
    case debug, info, notice, error
    var name: String { String(describing: self) }
    static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }
}

enum LogCategory: String, CaseIterable, Sendable {
    case launcher, accounts, downloads, engines, horizon, touch, web, jit, java
}

struct LogLine: Identifiable, Sendable {
    var id: Int
    var level: LogLevel
    var category: LogCategory
    var text: String
}

/// The newest lines, in memory, for the Logs screen.
@MainActor
final class LogTail: ObservableObject {
    static let shared = LogTail()
    nonisolated static let limit = 2000
    @Published private(set) var lines: [LogLine] = []

    fileprivate func clear() { lines = [] }

    fileprivate func append(_ new: [LogLine]) {
        var all = lines + new
        if all.count > Self.limit { all.removeFirst(all.count - Self.limit) }
        lines = all
    }
}

enum Log {
    static let verboseKey = "logVerbose"
    /// Debug lines are written only while this is on.
    static var verbose: Bool {
        get { UserDefaults.standard.bool(forKey: verboseKey) }
        set { UserDefaults.standard.set(newValue, forKey: verboseKey) }
    }

    static var directory: URL { AppPaths.documents.appendingPathComponent("Logs", isDirectory: true) }
    private static let fileName = "blockintouch.log"
    private static let maxBytes = 2 * 1024 * 1024
    private static let keptFiles = 5

    // Everything below `queue` is only touched on it.
    private static let queue = DispatchQueue(label: "com.blockintouch.log")
    private static var handle: FileHandle?
    private static var size = 0
    private static var pending: [LogLine] = []
    private static var nextID = 0

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    private static let loggers: [LogCategory: Logger] = Dictionary(uniqueKeysWithValues: LogCategory.allCases.map {
        ($0, Logger(subsystem: "com.blockintouch.app", category: $0.rawValue))
    })

    static func debug(_ category: LogCategory, _ message: @autoclosure () -> String) {
        if verbose { write(.debug, category, message()) }
    }
    static func info(_ category: LogCategory, _ message: @autoclosure () -> String) { write(.info, category, message()) }
    static func notice(_ category: LogCategory, _ message: @autoclosure () -> String) { write(.notice, category, message()) }
    static func error(_ category: LogCategory, _ message: @autoclosure () -> String) { write(.error, category, message()) }

    /// `system: false` skips os.Logger, for captured output that is already on the console
    /// (and could otherwise be mirrored back into the capture).
    fileprivate static func write(_ level: LogLevel, _ category: LogCategory, _ message: String, system: Bool = true) {
        let clean = redact(message)
        if system {
            let type: OSLogType = switch level {
            case .debug: .debug
            case .info: .info
            case .notice: .default
            case .error: .error
            }
            loggers[category]?.log(level: type, "\(clean, privacy: .public)")
        }
        // sync: the line is on disk even if the app dies on the next instruction
        queue.sync {
            let text = "\(stamp.string(from: Date())) [\(level.name)] [\(category.rawValue)] \(clean)"
            append(Data((text + "\n").utf8))
            nextID += 1
            let schedule = pending.isEmpty
            pending.append(LogLine(id: nextID, level: level, category: category, text: text))
            if pending.count > LogTail.limit { pending.removeFirst(pending.count - LogTail.limit) }
            if schedule {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    let batch = queue.sync { () -> [LogLine] in
                        defer { pending = [] }
                        return pending
                    }
                    MainActor.assumeIsolated { LogTail.shared.append(batch) }
                }
            }
        }
    }

    private static func append(_ data: Data) {
        let file = directory.appendingPathComponent(fileName)
        // reopened if the player deleted it in Files
        if handle == nil || !FileManager.default.fileExists(atPath: file.path) { open(file) }
        if size + data.count > maxBytes, size > 0 {
            rotate()
            open(file)
        }
        do {
            try handle?.write(contentsOf: data)
            size += data.count
        } catch {
            handle = nil
        }
    }

    private static func open(_ file: URL) {
        try? handle?.close()
        _ = AppPaths.ensure(directory)
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: file)
        size = Int((try? handle?.seekToEnd()) ?? 0)
    }

    /// blockintouch.log -> blockintouch.1.log -> ... -> blockintouch.4.log
    private static func rotate() {
        try? handle?.close()
        handle = nil
        let manager = FileManager.default
        func url(_ n: Int) -> URL { directory.appendingPathComponent(n == 0 ? fileName : "blockintouch.\(n).log") }
        try? manager.removeItem(at: url(keptFiles - 1))
        for n in stride(from: keptFiles - 2, through: 0, by: -1) {
            try? manager.moveItem(at: url(n), to: url(n + 1))
        }
    }

    /// Deletes the log files and the last-launch note (Settings → Storage).
    static func clear() {
        queue.sync {
            try? handle?.close()
            handle = nil
            size = 0
            pending = []
            try? FileManager.default.removeItem(at: directory)
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { LogTail.shared.clear() } }
    }

    // MARK: - Redaction

    private static let secrets: [(NSRegularExpression, String)] = [
        // JWT / JWE (Minecraft and Xbox tokens)
        (#"eyJ[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]*){2,4}"#, "<redacted>"),
        (#"(?i)\bbearer\s+[^\s"',;]+"#, "Bearer <redacted>"),
        (#"XBL3\.0 x=[^\s"']+"#, "XBL3.0 x=<redacted>"),
        // Microsoft account refresh tokens
        (#"\bM\.[A-Z]\d[A-Za-z0-9_]*\.[A-Za-z0-9!*._$\-]{20,}"#, "<redacted>"),
        // token / access_token / refresh_token / accessToken = value, in JSON, forms or debug prints
        (#"(?i)([A-Za-z_]*token\\?["']?\s*[:=]\s*(?:Optional\()?\\?["']?)[^\s"'\\,&;}\])]+"#, "$1<redacted>"),
        (#"(?i)(--(?:access|refresh)?_?token[\s=,]+)[^\s,\]]+"#, "$1<redacted>"),
        // Minecraft's "(Session ID is token:…)"
        (#"(?i)(session id is )[^)\s]+"#, "$1<redacted>"),
    ].compactMap { pattern, template in (try? NSRegularExpression(pattern: pattern)).map { ($0, template) } }

    static func redact(_ text: String) -> String {
        var result = text
        for (expression, template) in secrets {
            result = expression.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                         withTemplate: template)
        }
        return result
    }

    // MARK: - App start

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "development"
        return "\(version) (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    /// Once per process: a header line, then a look at how the last launch ended.
    static func appStarted() {
        notice(.launcher, "Blockintouch \(appVersion) started, \(ProcessInfo.processInfo.operatingSystemVersionString)")
        LaunchBreadcrumb.recover()
    }
}

// MARK: - Breadcrumbs

/// Logs/last-launch.json. Horizon takes over the process, so this is how the next start knows what happened.
struct LaunchBreadcrumb: Codable {
    enum Status: String, Codable {
        case launching, launched, handedOff, failed, cancelled, exited, endedUnexpectedly
    }

    var time: Date
    var profile: String
    var engine: String
    var version: String
    var arguments: [String] = []
    var status: Status = .launching

    static var file: URL { Log.directory.appendingPathComponent("last-launch.json") }

    static func read() -> LaunchBreadcrumb? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: file)).flatMap { try? decoder.decode(LaunchBreadcrumb.self, from: $0) }
    }

    private func write() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        _ = AppPaths.ensure(Log.directory)
        try? encoder.encode(self).write(to: Self.file, options: .atomic)
    }

    static func begin(_ profile: GameProfile) {
        LaunchBreadcrumb(time: Date(), profile: profile.name, engine: profile.engine.rawValue, version: profile.version).write()
        Log.notice(.engines, "Launching \"\(profile.name)\" (\(profile.engine.rawValue) \(profile.version))")
    }

    static func setArguments(_ arguments: [String]) {
        guard var crumb = read() else { return }
        var safe = arguments
        for index in safe.indices.dropFirst() where safe[index - 1] == "--session-file" { safe[index] = "<redacted>" }
        crumb.arguments = safe.map(Log.redact)
        crumb.write()
        Log.info(.horizon, "Arguments: " + crumb.arguments.joined(separator: " "))
    }

    static func finish(_ status: Status) {
        guard var crumb = read(), crumb.status == .launching || crumb.status == .launched else { return }
        crumb.status = status
        crumb.write()
    }

    /// A session this process can't see the end of (Classic Java) turned out to have failed.
    static func endedUnexpectedly(_ engine: EngineKind) {
        guard var crumb = read(), crumb.engine == engine.rawValue else { return }
        crumb.status = .endedUnexpectedly
        crumb.write()
    }

    fileprivate static func recover() {
        guard var crumb = read(), crumb.status == .launching, crumb.engine == EngineKind.horizon.rawValue else { return }
        crumb.status = .endedUnexpectedly
        crumb.write()
        Log.notice(.horizon, "Previous Horizon session ended unexpectedly (\"\(crumb.profile)\" \(crumb.version))")
    }
}

// MARK: - Horizon output

/// Sends stdout and stderr through a pipe into the log (category horizon), still echoing to the
/// original stderr so the Xcode console keeps working.
enum HorizonOutputCapture {
    private static var started = false

    /// Call once, on the main thread, right before `horizon_ios_run`.
    static func start() {
        guard !started else { return }
        started = true
        Log.notice(.horizon, "Handing the process to Horizon")
        redirect()
        setenv("RUST_BACKTRACE", "1", 0)
        // A game that survives this long counts as launched; dying sooner is reported next start.
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { LaunchBreadcrumb.finish(.launched) }
        atexit {
            fflush(nil)
            usleep(200_000) // let the reader drain the game's last words
            Log.notice(.horizon, "Game exited")
            LaunchBreadcrumb.finish(.exited)
        }
    }

    private static func redirect() {
        var ends: [Int32] = [0, 0]
        let console = dup(STDERR_FILENO)
        guard console >= 0, pipe(&ends) == 0 else {
            Log.error(.horizon, "Couldn't capture the game's output (errno \(errno))")
            return
        }
        fflush(nil)
        dup2(ends[1], STDOUT_FILENO)
        dup2(ends[1], STDERR_FILENO)
        close(ends[1])
        setvbuf(stdout, nil, _IOLBF, 0)
        setvbuf(stderr, nil, _IONBF, 0)

        let input = ends[0]
        let reader = Thread {
            var buffer = [UInt8](repeating: 0, count: 4096)
            var line: [UInt8] = []
            while true {
                let count = read(input, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { break }
                _ = Darwin.write(console, buffer, count)
                for byte in buffer[0..<count] {
                    if byte != UInt8(ascii: "\n") { line.append(byte) }
                    if byte == UInt8(ascii: "\n") || line.count >= 8192 {
                        emit(line)
                        line.removeAll(keepingCapacity: true)
                    }
                }
            }
        }
        reader.name = "horizon-output"
        reader.qualityOfService = .userInitiated
        reader.start()
    }

    private static func emit(_ bytes: [UInt8]) {
        let text = String(decoding: bytes, as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
        if !text.isEmpty { Log.write(.info, .horizon, text, system: false) }
    }
}
