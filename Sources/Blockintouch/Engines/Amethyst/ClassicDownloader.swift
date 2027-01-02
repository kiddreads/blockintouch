import CryptoKit
import Foundation

/// Fetches everything a Java version needs for Classic Java or Geode from Mojang (and a loader's maven) into
/// Amethyst's game store, before Amethyst's own pass, which then only has to check it.
/// Every file is checked against its size and SHA-1, written in one step (temporary file, then
/// rename), fetched again when damaged, and retried when the network drops.
struct ClassicDownloader: Sendable {
    /// What went wrong, kept whole for the log and the player.
    struct Failure: LocalizedError {
        var file: String
        var url: URL?
        var reason: String
        var errorDescription: String? {
            "Couldn’t download \(file): \(reason)" + (url.map { "\n\($0.absoluteString)" } ?? "")
        }
    }

    /// Classic Java can't start this version; Geode can.
    struct NeedsGeode: LocalizedError {
        var version: String
        var errorDescription: String? {
            "Classic Java can’t run Minecraft \(version) yet: it works up to 1.21.11. "
                + (EmbeddedGeode.dylibIncluded ? "Geode can: same worlds, mods and files. " : "Pick 1.21.11 or older. ")
                + (version == HorizonResources.minecraftVersion
                    ? "Or play \(version) with Horizon, without JIT." : "Horizon plays \(HorizonResources.minecraftVersion), without JIT.")
        }
    }

    /// `fraction` nil while it isn't known.
    typealias Report = @Sendable (_ fraction: Double?, _ detail: String) -> Void

    private struct Item: Sendable {
        var name: String
        var url: URL
        var path: URL
        var sha1: String?
        var size: Int64
    }

    private struct BadFile: Error { var reason: String }
    private struct BadStatus: Error { var code: Int }

    static let manifestURL = URL(string: "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json")!
    private static let resources = "https://resources.download.minecraft.net"
    /// Minecraft is thousands of small files, so the wait for each answer is what costs time.
    /// Measured against Mojang's servers: 32 at once is about twice as fast as 8, and 64 no faster.
    private static let parallel = 32

    let store: URL
    private let session: URLSession

    init(store: URL) {
        self.store = store
        session = Self.session
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 900
        configuration.httpMaximumConnectionsPerHost = parallel
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    // MARK: Network

    /// A small file into memory, retried like the game files.
    static func data(from url: URL, attempts: Int = 5) async throws -> Data {
        try await retrying(url.lastPathComponent, url, attempts: attempts) {
            let (data, response) = try await session.data(from: url)
            try check(response)
            return data
        }
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else { throw BadStatus(code: http.statusCode) }
    }

    private static func retrying<T>(_ file: String, _ url: URL, attempts: Int = 5,
                                    _ work: () async throws -> T) async throws -> T {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            do {
                return try await work()
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                let reason: String
                var transient = true
                switch error {
                case let status as BadStatus:
                    reason = "HTTP \(status.code)"
                    transient = status.code == 408 || status.code == 425 || status.code == 429 || status.code >= 500
                case let bad as BadFile:
                    reason = bad.reason
                case let network as URLError:
                    reason = "\(network.localizedDescription) (network error \(network.code.rawValue))"
                default:
                    reason = error.localizedDescription
                    transient = false // the disk, not the network
                }
                Log.error(.downloads, "\(file): attempt \(attempt) of \(attempts) failed: \(reason) [\(url.absoluteString)]")
                guard transient, attempt < attempts else { throw Failure(file: file, url: url, reason: reason) }
                try await Task.sleep(nanoseconds: UInt64(500_000_000) << UInt64(min(attempt - 1, 4)))
                attempt += 1
            }
        }
    }

    // MARK: Files

    static func sha1(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = Insecure.SHA1()
        while true {
            let done = try autoreleasepool { () -> Bool in
                guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return true }
                hasher.update(data: chunk)
                return false
            }
            if done { break }
        }
        return hex(hasher.finalize())
    }

    private static func hex(_ digest: Insecure.SHA1.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// There, the right size and the right SHA-1. A damaged or partial file is removed.
    private static func isGood(_ item: Item) -> Bool {
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: item.path.path) else { return false }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        var good = size > 0 && (item.size <= 0 || size == item.size)
        if good, let expected = item.sha1 { good = (try? sha1(of: item.path)) == expected.lowercased() }
        if !good {
            Log.notice(.downloads, "\(item.name): the copy on this iPad is damaged or incomplete, fetching it again")
            try? manager.removeItem(at: item.path)
        }
        return good
    }

    /// The ones that aren't there or are damaged, checked on every core at once.
    private static func missing(_ items: [Item]) async throws -> [Item] {
        let workers = max(2, ProcessInfo.processInfo.activeProcessorCount)
        return try await withThrowingTaskGroup(of: [Item].self) { group in
            for worker in 0..<workers {
                group.addTask {
                    var found: [Item] = []
                    for index in stride(from: worker, to: items.count, by: workers) {
                        try Task.checkCancellation()
                        if !isGood(items[index]) { found.append(items[index]) }
                    }
                    return found
                }
            }
            var all: [Item] = []
            for try await found in group { all += found }
            return all
        }
    }

    private func fetch(_ item: Item) async throws {
        try await Self.retrying(item.name, item.url) {
            let (data, response) = try await session.data(from: item.url)
            try Self.check(response)
            if item.size > 0, Int64(data.count) != item.size {
                throw BadFile(reason: "got \(data.count) of \(item.size) bytes")
            }
            if let expected = item.sha1 {
                let got = Self.hex(Insecure.SHA1.hash(data: data))
                if got != expected.lowercased() { throw BadFile(reason: "SHA-1 mismatch (expected \(expected), got \(got))") }
            }
            try FileManager.default.createDirectory(at: item.path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: item.path, options: .atomic)
        }
    }

    private func ensure(_ item: Item) async throws {
        if !Self.isGood(item) { try await fetch(item) }
    }

    /// A path from a downloaded list, kept inside the game store.
    private func inside(_ folder: String, _ relative: String) throws -> URL {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !relative.isEmpty, !parts.contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }) else {
            throw Failure(file: relative, url: nil, reason: "Mojang's file list has a bad path.")
        }
        return store.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(relative)
    }

    private func object(at url: URL) throws -> [String: Any] {
        do {
            if let value = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] { return value }
        } catch {
            Log.error(.downloads, "\(url.lastPathComponent) can't be read: \(error.localizedDescription)")
            throw Failure(file: url.lastPathComponent, url: nil, reason: "it can’t be read (\(error.localizedDescription))")
        }
        throw Failure(file: url.lastPathComponent, url: nil, reason: "it isn’t a file list")
    }

    // MARK: Version

    /// Mojang's version list: fresh, else the copy kept from last time, else nil.
    private func manifest() async throws -> (data: Data?, error: Error?) {
        let kept = store.appendingPathComponent("version_manifest_v2.json")
        do {
            let data = try await Self.data(from: Self.manifestURL, attempts: 3)
            guard (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["versions"] != nil else {
                throw Failure(file: kept.lastPathComponent, url: Self.manifestURL, reason: "the answer isn’t a version list")
            }
            try? FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
            try? data.write(to: kept, options: .atomic)
            return (data, nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let old = try? Data(contentsOf: kept)
            Log.error(.downloads, "Mojang's version list: \(error.localizedDescription)\(old == nil ? "" : " Using the last copy.")")
            return (old, error)
        }
    }

    /// The version JSON of `id`: Mojang's (checked against the list) or a loader profile already in
    /// versions/.
    private func version(_ id: String, in versions: [[String: Any]], listError: Error?) async throws -> [String: Any] {
        let path = try inside("versions", "\(id)/\(id).json")
        if let entry = versions.first(where: { $0["id"] as? String == id }),
           let url = (entry["url"] as? String).flatMap(URL.init(string:)) {
            try await ensure(Item(name: "\(id).json", url: url, path: path, sha1: entry["sha1"] as? String, size: 0))
        } else if !FileManager.default.fileExists(atPath: path.path) {
            if let listError { throw listError }
            throw Failure(file: "\(id).json", url: Self.manifestURL, reason: "Mojang’s version list has no version “\(id)”.")
        }
        return try object(at: path)
    }

    /// Refuses a version Classic Java can't start, before the game is downloaded. The engine brings
    /// LWJGL 3.3.3; Minecraft 26.1 and later needs 3.4, and 26.3 and later its SDL part too, without
    /// which it crashes at the start (NoClassDefFoundError: org/lwjgl/sdl/SDL).
    static func checkEngine(_ version: [String: Any], name: String) throws {
        for library in version["libraries"] as? [[String: Any]] ?? [] {
            let parts = (library["name"] as? String ?? "").split(separator: ":")
            guard parts.count >= 3, parts[0] == "org.lwjgl" else { continue }
            let numbers = parts[2].split(whereSeparator: { $0 == "." || $0 == "-" }).prefix(2).map { Int($0) ?? 0 }
            guard parts[1] == "lwjgl-sdl" || (parts[1] == "lwjgl" && numbers.count == 2 && (numbers[0], numbers[1]) >= (3, 4)) else { continue }
            Log.error(.engines, "Classic Java: \(name) needs \(library["name"] as? String ?? ""), which this engine doesn't have")
            throw NeedsGeode(version: name)
        }
    }

    /// Downloads what's missing or damaged for `versionID`. Returns Mojang's version list for
    /// the engine's own pass.
    func prepare(versionID: String, for engine: EngineKind = .amethyst, report: @escaping Report) async throws -> Data? {
        report(nil, "Mojang’s file lists")
        let list = try await manifest()
        let top = list.data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        let versions = top?["versions"] as? [[String: Any]] ?? []
        var id = versionID
        let latest = top?["latest"] as? [String: String]
        if id == "latest-release" { id = latest?["release"] ?? id }
        if id == "latest-snapshot" { id = latest?["snapshot"] ?? id }

        let own = try await version(id, in: versions, listError: list.error)
        var base = own
        if let parent = own["inheritsFrom"] as? String {
            base = try await version(parent, in: versions, listError: list.error)
        }

        if engine == .amethyst { try Self.checkEngine(base, name: own["inheritsFrom"] as? String ?? id) }

        var items: [String: Item] = [:]
        func add(_ item: Item) { items[item.path.path] = item }

        // The client jar, where Amethyst looks for it.
        if let client = (base["downloads"] as? [String: Any])?["client"] as? [String: Any],
           let url = (client["url"] as? String).flatMap(URL.init(string:)) {
            add(Item(name: "\(id).jar", url: url, path: try inside("versions", "\(id)/\(id).jar"),
                     sha1: client["sha1"] as? String, size: (client["size"] as? NSNumber)?.int64Value ?? 0))
        }

        // Libraries: the loader's replace the game's of the same group and name, as Amethyst does.
        var libraries = base["libraries"] as? [[String: Any]] ?? []
        if own["inheritsFrom"] != nil {
            func key(_ library: [String: Any]) -> String {
                let name = library["name"] as? String ?? ""
                return name.lastIndex(of: ":").map { String(name[..<$0]) } ?? name
            }
            let extra = own["libraries"] as? [[String: Any]] ?? []
            let replaced = Set(extra.map(key))
            libraries = libraries.filter { !replaced.contains(key($0)) } + extra
        }
        for library in libraries {
            if let item = try libraryItem(library) { add(item) }
        }

        // Assets.
        if let index = base["assetIndex"] as? [String: Any], let indexID = index["id"] as? String,
           let url = (index["url"] as? String).flatMap(URL.init(string:)) {
            let path = try inside("assets/indexes", "\(indexID).json")
            try await ensure(Item(name: "assets/indexes/\(indexID).json", url: url, path: path,
                                  sha1: index["sha1"] as? String, size: (index["size"] as? NSNumber)?.int64Value ?? 0))
            let parsed = try object(at: path)
            let mapped = (parsed["map_to_resources"] as? Bool) == true
            for (name, value) in parsed["objects"] as? [String: [String: Any]] ?? [:] {
                // Amethyst leaves the macOS icon out on purpose
                guard !name.hasSuffix("/minecraft.icns"), let hash = value["hash"] as? String, hash.count == 40,
                      let url = URL(string: "\(Self.resources)/\(hash.prefix(2))/\(hash)") else { continue }
                let path = try mapped ? inside("resources", name) : inside("assets/objects", "\(hash.prefix(2))/\(hash)")
                add(Item(name: name, url: url, path: path, sha1: hash, size: (value["size"] as? NSNumber)?.int64Value ?? 0))
            }
        }

        report(nil, "Checking \(items.count) files")
        // The biggest first, so the end isn't one large file on its own.
        let missing = try await Self.missing(Array(items.values))
        try await download(missing.sorted { ($0.size, $1.name) > ($1.size, $0.name) }, report: report)
        return list.data
    }

    /// One library as Amethyst's downloader reads it (tweakVersionJson and downloadClientLibraries),
    /// so both look for the same file. Nil for the ones it skips.
    private func libraryItem(_ library: [String: Any]) throws -> Item? {
        guard let name = library["name"] as? String else { return nil }
        let downloads = library["downloads"] as? [String: Any]
        // platform natives and LWJGL come with Blockintouch
        if downloads?["classifiers"] != nil || library["natives"] != nil || name.hasPrefix("org.lwjgl") { return nil }
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count >= 3 else { return nil }
        let numbers = parts[2].split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]

        var relative: String
        var link: String
        var sha1: String?
        var size: Int64 = 0
        if let artifact = downloads?["artifact"] as? [String: Any] {
            relative = artifact["path"] as? String ?? ""
            link = artifact["url"] as? String ?? ""
            sha1 = artifact["sha1"] as? String
            size = (artifact["size"] as? NSNumber)?.int64Value ?? 0
        } else {
            relative = "\(parts[0].replacingOccurrences(of: ".", with: "/"))/\(parts[1])/\(parts[2])/\(parts[1])-\(parts[2]).jar"
            let maven = (library["url"] as? String)?.replacingOccurrences(of: "http://", with: "https://")
                ?? "https://libraries.minecraft.net/"
            link = maven + relative
            sha1 = (library["checksums"] as? [String])?.first ?? library["sha1"] as? String
            size = (library["size"] as? NSNumber)?.int64Value ?? 0
        }
        // Amethyst's replacements for two old libraries
        if name.hasPrefix("net.java.dev.jna:jna:"), (numbers[0], numbers[1], numbers[2]) <= (5, 13, 0) {
            relative = "net/java/dev/jna/jna/5.13.0/jna-5.13.0.jar"
            link = "https://repo1.maven.org/maven2/" + relative
            sha1 = "1200e7ebeedbe0d10062093f32925a912020e747"
            size = 0
        } else if name.hasPrefix("org.ow2.asm:asm-all:"), numbers[0] < 5 {
            relative = "org/ow2/asm/asm-all/5.0.4/asm-all-5.0.4.jar"
            link = "https://repo1.maven.org/maven2/" + relative
            sha1 = "e6244859997b3d4237a552669279780876228909"
            size = 0
        }
        // no address: the loader's installer makes this one
        guard let url = URL(string: link), url.scheme != nil else { return nil }
        return Item(name: name, url: url, path: try inside("libraries", relative), sha1: sha1, size: size)
    }

    private func download(_ items: [Item], report: @escaping Report) async throws {
        guard !items.isEmpty else { return }
        let total = items.reduce(0) { $0 + $1.size }
        try Files.requireSpace(total + 100_000_000)
        Log.info(.downloads, "Java: downloading \(items.count) files (\(total) bytes)")
        var done: Int64 = 0
        var finished = 0
        var shown = Date.distantPast
        try await withThrowingTaskGroup(of: Int64.self) { group in
            var next = 0
            func addNext() {
                guard next < items.count else { return }
                let item = items[next]
                next += 1
                group.addTask {
                    try await fetch(item)
                    return item.size
                }
            }
            for _ in 0..<Self.parallel { addNext() }
            while let size = try await group.next() {
                done += size
                finished += 1
                if Date().timeIntervalSince(shown) > 0.2 || finished == items.count {
                    shown = Date()
                    let amount = ByteCountFormatter.string(fromByteCount: done, countStyle: .file) + " of "
                        + ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                    let fraction = total > 0 ? Double(done) / Double(total) : Double(finished) / Double(items.count)
                    report(fraction, "\(amount) · \(items.count - finished) files left")
                }
                addNext()
            }
        }
        Log.info(.downloads, "Java: downloads done")
    }
}

/// One download at a time. Play on a version already downloading joins it; another version waits
/// its turn. The download stops only when everyone waiting for it has cancelled.
@MainActor
enum ClassicDownloads {
    typealias Listener = @MainActor (TaskProgress) -> Void

    @MainActor
    private final class Job {
        let version: String
        var listeners: [UUID: Listener] = [:]
        var latest: TaskProgress?
        var task: Task<Void, Error>?

        init(_ version: String) { self.version = version }

        func send(_ value: TaskProgress) {
            latest = value
            for listener in listeners.values { listener(value) }
        }
    }

    private static var current: Job?

    static func run(_ version: String, listener: @escaping Listener,
                    work: @escaping @MainActor (_ send: @escaping @Sendable (TaskProgress) -> Void) async throws -> Void) async throws {
        while let other = current, other.version != version || other.task?.isCancelled == true {
            _ = await other.task?.result
            try Task.checkCancellation()
        }
        let job: Job
        if let running = current {
            job = running
            Log.info(.downloads, "Joining the download of \(version) already running")
        } else {
            job = Job(version)
            current = job
            job.task = Task { @MainActor in
                defer { if current === job { current = nil } }
                try await work { value in
                    DispatchQueue.main.async { MainActor.assumeIsolated { job.send(value) } }
                }
            }
        }
        let id = UUID()
        job.listeners[id] = listener
        if let latest = job.latest { listener(latest) }
        defer { job.listeners[id] = nil }
        let task = job.task
        try await withTaskCancellationHandler {
            try await task?.value
        } onCancel: {
            Task { @MainActor in
                job.listeners[id] = nil
                if job.listeners.isEmpty { job.task?.cancel() }
            }
        }
        try Task.checkCancellation()
    }
}
