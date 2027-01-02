import Foundation
import CryptoKit

/// Prepares Horizon's resources on the iPad, without a computer and without Java.
///
/// Horizon's own preparer runs Mojang's code on a JVM to compute its tables (block facts,
/// collision, models, world generator data...). Those tables are the same for every player, so
/// CI computes them once (`horizon-prepare pack-facts`, .github/workflows/facts.yml) into a
/// "facts" archive. Here we download the player's own files from Mojang (the client jar, the
/// asset index and its objects, each checked against Mojang's SHA-1), the facts archive, and
/// call `horizon_prepare::facts::assemble` through PrepareKit's C entry point
/// (`libblockintouch_prepare.dylib`), which writes the resources folder. Sounds are moved, not
/// copied, from the download store into the resources, so they never take double the space.
final class HorizonPreparer: @unchecked Sendable {
    static let minecraft = "26.4.1" // HorizonResources.minecraftVersion
    /// The release CI attaches the facts archive to (facts.yml: horizon-facts-<mc>-<commit7>).
    static let factsTag = "horizon-facts-26.4.1-ec103f7"
    static let factsName = "horizon-facts-26.4.1.zip"
    static var factsURL: URL {
        URL(string: "https://github.com/kiddreads/blockintouch/releases/download/\(factsTag)/\(factsName)")!
    }
    /// research-lock.json at the pinned Horizon commit: the version JSON and client jar.
    static let versionSHA1 = "2e78ccd27d8b41f8450ba452a9d47689ee544578"
    static let clientSHA1 = "c51ee711a01fe08367403248f57ab6be85b372ac"
    private static let manifestURL = URL(string: "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json")!
    private static let objectsURL = "https://resources.download.minecraft.net"

    /// What a download will fetch, shown before it starts.
    struct Plan: Sendable {
        var downloadBytes: Int64     // still to download
        var totalBytes: Int64        // everything, including what's already here
        var soundBytes: Int64
        var files: Int
        /// Free space needed: the download plus the unpacked game files.
        var neededBytes: Int64 { downloadBytes + 450_000_000 }
        var factsAvailable: Bool
    }

    private struct Remote: Sendable {
        var url: URL
        var path: URL
        var sha1: String?
        var size: Int64
    }

    /// Download store: Application Support (not visible in Files, not backed up).
    static var work: URL {
        AppPaths.support.appendingPathComponent("horizon-download/\(minecraft)", isDirectory: true)
    }
    /// A facts archive the player imported from Files, used when the release has none.
    static var importedFacts: URL { work.appendingPathComponent(factsName) }

    /// Files fetched at once: as in ClassicDownloader, about twice as fast as 8.
    private static let parallel = 32
    /// Up to this size a file is fetched whole, into memory; bigger ones continue where they stopped.
    private static let wholeLimit: Int64 = 4 << 20

    private let session: URLSession
    private let includeSounds: Bool

    init(includeSounds: Bool = true) {
        self.includeSounds = includeSounds
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 6 * 3600
        configuration.httpMaximumConnectionsPerHost = Self.parallel
        session = URLSession(configuration: configuration)
    }

    // MARK: Plan

    private struct Resolved: Sendable {
        var client: Remote
        var assetIndex: URL
        var assetIndexID: String
        var objects: [Remote]          // unique by hash
        var sounds: [(name: String, hash: String)]
        var facts: Remote?
    }

    private func resolve() async throws -> Resolved {
        let work = AppPaths.ensure(Self.work)
        Files.excludeFromBackup(work)
        // Horizon pins this version JSON (research-lock.json's manifest_sha1). Mojang sometimes
        // republishes a version's JSON; the pinned one stays at its package URL.
        let versionFile = work.appendingPathComponent("\(Self.minecraft).json")
        let pinnedURL = URL(string: "https://piston-meta.mojang.com/v1/packages/\(Self.versionSHA1)/\(Self.minecraft).json")!
        do {
            try await fetch(Remote(url: pinnedURL, path: versionFile, sha1: Self.versionSHA1, size: 0), report: { _ in })
        } catch {
            let manifest = try await json(Self.manifestURL)
            guard let versions = manifest["versions"] as? [[String: Any]],
                  let entry = versions.first(where: { $0["id"] as? String == Self.minecraft }),
                  let versionURL = (entry["url"] as? String).flatMap(URL.init(string:))
            else { throw BlockintouchError.message("Mojang's version list has no Minecraft \(Self.minecraft).") }
            try await fetch(Remote(url: versionURL, path: versionFile, sha1: entry["sha1"] as? String, size: 0), report: { _ in })
        }
        let version = try object(Data(contentsOf: versionFile))
        guard let downloads = version["downloads"] as? [String: Any],
              let client = downloads["client"] as? [String: Any],
              let clientURL = (client["url"] as? String).flatMap(URL.init(string:)),
              let index = version["assetIndex"] as? [String: Any],
              let indexID = index["id"] as? String, !indexID.contains("/"),
              let indexURL = (index["url"] as? String).flatMap(URL.init(string:))
        else { throw BlockintouchError.message("Mojang's \(Self.minecraft) file list looks wrong. Try again later.") }

        let indexFile = work.appendingPathComponent("assets/indexes/\(indexID).json")
        try await fetch(Remote(url: indexURL, path: indexFile, sha1: index["sha1"] as? String, size: 0), report: { _ in })
        let objectsJSON = try object(Data(contentsOf: indexFile))["objects"] as? [String: [String: Any]] ?? [:]
        var seen = Set<String>()
        var objects: [Remote] = []
        var sounds: [(String, String)] = []
        for (name, info) in objectsJSON.sorted(by: { $0.key < $1.key }) {
            guard let hash = info["hash"] as? String, hash.count == 40 else { continue }
            let size = (info["size"] as? NSNumber)?.int64Value ?? 0
            let isSound = name == "minecraft/sounds.json" || name.hasPrefix("minecraft/sounds/")
            if isSound {
                guard includeSounds else { continue }
                sounds.append((name, hash))
            }
            guard seen.insert(hash).inserted,
                  let url = URL(string: "\(Self.objectsURL)/\(hash.prefix(2))/\(hash)") else { continue }
            objects.append(Remote(url: url, path: Self.objectPath(hash), sha1: hash, size: size))
        }
        let clientRemote = Remote(url: clientURL, path: work.appendingPathComponent("\(Self.minecraft).jar"),
                                  sha1: client["sha1"] as? String,
                                  size: (client["size"] as? NSNumber)?.int64Value ?? 0)
        return Resolved(client: clientRemote, assetIndex: indexFile, assetIndexID: indexID,
                        objects: objects, sounds: sounds, facts: await factsRemote())
    }

    /// The facts archive: an imported one, else the release's (nil when it isn't published).
    private func factsRemote() async -> Remote? {
        let local = Self.importedFacts
        var request = URLRequest(url: Self.factsURL)
        request.httpMethod = "HEAD"
        if let (_, response) = try? await session.data(for: request),
           let http = response as? HTTPURLResponse, http.statusCode == 200 {
            return Remote(url: Self.factsURL, path: local, sha1: nil, size: max(0, http.expectedContentLength))
        }
        if Files.exists(local) {
            return Remote(url: Self.factsURL, path: local, sha1: nil, size: Files.size(local))
        }
        return nil
    }

    func plan() async throws -> Plan {
        let resolved = try await resolve()
        var all = [resolved.client] + resolved.objects
        if let facts = resolved.facts { all.append(facts) }
        let missing = all.filter { !Files.exists($0.path) }
        let soundHashes = Set(resolved.sounds.map(\.hash))
        return Plan(downloadBytes: missing.reduce(0) { $0 + $1.size },
                    totalBytes: all.reduce(0) { $0 + $1.size },
                    soundBytes: resolved.objects.filter { soundHashes.contains($0.sha1 ?? "") }.reduce(0) { $0 + $1.size },
                    files: all.count,
                    factsAvailable: resolved.facts != nil)
    }

    // MARK: Prepare

    /// Downloads what's missing (resumable: finished files are kept and checked, the big ones
    /// continue where they stopped), assembles into a staging folder, then swaps it in.
    func prepare(into destination: URL, progress: @escaping (TaskProgress) -> Void) async throws {
        let relay = ProgressRelay(progress)
        let title = "Downloading Minecraft \(Self.minecraft)"
        relay.send(title, "Checking Mojang's files")
        Log.info(.downloads, "Horizon prepare: resolving \(Self.minecraft)")
        let resolved = try await resolve()
        guard let facts = resolved.facts else {
            throw BlockintouchError.message(
                "Blockintouch couldn't get Horizon's prepared tables for \(Self.minecraft), so it can't prepare "
                + "Minecraft. Check your connection and try again later.")
        }
        let library = try PrepareKit.load()

        var all = [resolved.client, facts] + resolved.objects
        let total = max(1, all.reduce(0) { $0 + $1.size })
        try Files.requireSpace(all.filter { !Files.exists($0.path) }.reduce(0) { $0 + $1.size } + 450_000_000)

        // Downloads: 0 ... 0.8 of the bar, by bytes.
        let counter = ByteCounter()
        let start = Date()
        let report: @Sendable (Int64) -> Void = { delta in
            let done = counter.add(delta)
            let rate = Double(done) / max(1, Date().timeIntervalSince(start))
            let left = ByteCountFormatter.string(fromByteCount: max(0, total - done), countStyle: .file)
            relay.send(title, "\(left) left · \(ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file))/s",
                       0.8 * Double(done) / Double(total))
        }
        // Already-finished files count as done.
        all.removeAll { remote in
            if Files.exists(remote.path) && (remote.sha1 == nil || Files.size(remote.path) == remote.size || remote.size == 0) {
                report(remote.size)
                return true
            }
            return false
        }
        // The biggest first, so the end isn't one large file on its own.
        all.sort { $0.size > $1.size }
        try await withThrowingTaskGroup(of: Void.self) { group in
            var queue = all[...]
            for _ in 0..<min(Self.parallel, queue.count) {
                let next = queue.removeFirst()
                group.addTask { try await self.fetch(next, report: report) }
            }
            while try await group.next() != nil {
                try Task.checkCancellation()
                if let next = queue.popFirst() {
                    group.addTask { try await self.fetch(next, report: report) }
                }
            }
        }
        Log.info(.downloads, "Horizon prepare: downloads done (\(resolved.objects.count) objects)")

        // Assemble: 0.8 ... 0.95.
        let root = AppPaths.ensure(AppPaths.horizonResources)
        let staging = root.appendingPathComponent(".prepare-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        relay.send("Preparing Minecraft \(Self.minecraft)", "Building Horizon's game files", 0.8)
        try await Task.detached(priority: .userInitiated) {
            try library.assemble(facts: facts.path, clientJar: resolved.client.path, assetIndex: resolved.assetIndex,
                                 assetsDir: Self.work.appendingPathComponent("assets"), output: staging) { fraction, line in
                if let line { Log.info(.horizon, "prepare: \(line)") }
                if fraction >= 0 {
                    relay.send("Preparing Minecraft \(Self.minecraft)", line ?? "Building Horizon's game files",
                               0.8 + 0.15 * Double(fraction))
                }
            }
        }.value

        // Sounds: 0.95 ... 1, moved out of the store.
        relay.send("Preparing Minecraft \(Self.minecraft)", "Adding sounds", 0.95)
        try Self.placeSounds(resolved.sounds, into: staging)
        try HorizonResources.validate(staging)

        let manager = FileManager.default
        if Files.exists(destination) {
            let old = root.appendingPathComponent(".old-\(UUID().uuidString)", isDirectory: true)
            try manager.moveItem(at: destination, to: old)
            try manager.moveItem(at: staging, to: destination)
            try? manager.removeItem(at: old)
        } else {
            try manager.moveItem(at: staging, to: destination)
        }
        // The prepared folder has everything; keep only the small files for a quick repair.
        try? manager.removeItem(at: Self.work.appendingPathComponent("assets/objects"))
        try? manager.removeItem(at: resolved.client.path)
        relay.send("Minecraft \(Self.minecraft) is ready", "", 1)
        Log.notice(.downloads, "Horizon prepare: \(Self.minecraft) ready at \(destination.lastPathComponent)")
    }

    /// Removes everything downloaded for preparing (not the prepared resources).
    static func clearDownloads() {
        try? FileManager.default.removeItem(at: work)
    }

    /// Accepts a facts archive picked in Files, for when the release has none.
    static func importFacts(from url: URL) throws {
        try Files.reading(url) { source in
            guard source.pathExtension.lowercased() == "zip" else {
                throw BlockintouchError.message("Pick the \(factsName) file.")
            }
            let target = importedFacts
            Files.excludeFromBackup(AppPaths.ensure(target.deletingLastPathComponent()))
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: source, to: target)
        }
    }

    // MARK: Files

    private static func objectPath(_ hash: String) -> URL {
        work.appendingPathComponent("assets/objects/\(hash.prefix(2))/\(hash)")
    }

    /// Moves each sound object to `assets/<name>`; a hash several names share is copied for all
    /// but its last name.
    private static func placeSounds(_ sounds: [(name: String, hash: String)], into staging: URL) throws {
        let manager = FileManager.default
        var remaining: [String: Int] = [:]
        for sound in sounds { remaining[sound.hash, default: 0] += 1 }
        for sound in sounds {
            let parts = sound.name.split(separator: "/")
            guard !parts.contains(where: { $0 == ".." || $0 == "." }) else { continue }
            let source = objectPath(sound.hash)
            let target = staging.appendingPathComponent("assets").appendingPathComponent(sound.name)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? manager.removeItem(at: target)
            remaining[sound.hash, default: 1] -= 1
            if remaining[sound.hash] == 0 {
                try manager.moveItem(at: source, to: target)
            } else {
                try manager.copyItem(at: source, to: target)
            }
        }
    }

    private func json(_ url: URL) async throws -> [String: Any] {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw BlockintouchError.message("Mojang's servers didn't answer. Check your connection and try again.")
        }
        return try object(data)
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BlockintouchError.message("A downloaded list was damaged. Try again.")
        }
        return value
    }

    /// Downloads `remote` to its path through a `.part` file, continuing a partial one with a
    /// Range request, and checks its SHA-1 when Mojang gives one.
    private func fetch(_ remote: Remote, report: @escaping @Sendable (Int64) -> Void) async throws {
        let manager = FileManager.default
        if Files.exists(remote.path) {
            if let sha1 = remote.sha1, (try? Self.sha1(of: remote.path)) != sha1 {
                try? manager.removeItem(at: remote.path)
            } else {
                return
            }
        }
        try manager.createDirectory(at: remote.path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = remote.path.appendingPathExtension("part")
        var lastError: Error?
        for attempt in 0..<4 {
            try Task.checkCancellation()
            do {
                var request = URLRequest(url: remote.url)
                let have = Files.exists(part) ? Files.size(part) : 0
                if have == 0, let sha1 = remote.sha1, remote.size > 0, remote.size <= Self.wholeLimit {
                    let (data, response) = try await session.data(for: request)
                    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                    if http.statusCode == 404 { throw BlockintouchError.message("\(remote.url.lastPathComponent) isn't on the server.") }
                    guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
                    guard Insecure.SHA1.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha1 else {
                        throw BlockintouchError.message("\(remote.path.lastPathComponent) arrived damaged.")
                    }
                    try data.write(to: remote.path, options: .atomic)
                    report(Int64(data.count))
                    return
                }
                if have > 0 { request.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if http.statusCode == 404 { throw BlockintouchError.message("\(remote.url.lastPathComponent) isn't on the server.") }
                guard http.statusCode == 200 || http.statusCode == 206 else { throw URLError(.badServerResponse) }
                if http.statusCode == 200 || !Files.exists(part) {
                    manager.createFile(atPath: part.path, contents: nil)
                }
                let handle = try FileHandle(forWritingTo: part)
                defer { try? handle.close() }
                try handle.seekToEnd()
                var buffer = Data()
                buffer.reserveCapacity(1 << 18)
                for try await byte in bytes {
                    buffer.append(byte)
                    if buffer.count >= 1 << 18 {
                        try handle.write(contentsOf: buffer)
                        report(Int64(buffer.count))
                        buffer.removeAll(keepingCapacity: true)
                    }
                }
                try handle.write(contentsOf: buffer)
                report(Int64(buffer.count))
                try handle.close()
                if let sha1 = remote.sha1, try Self.sha1(of: part) != sha1 {
                    try? manager.removeItem(at: part)
                    throw BlockintouchError.message("\(remote.path.lastPathComponent) arrived damaged.")
                }
                try? manager.removeItem(at: remote.path)
                try manager.moveItem(at: part, to: remote.path)
                return
            } catch let error as BlockintouchError where error.localizedDescription.contains("isn't on the server") {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                Log.error(.downloads, "\(remote.url.lastPathComponent) attempt \(attempt + 1): \(error.localizedDescription)")
                try? await Task.sleep(nanoseconds: UInt64(1 + attempt) * 1_500_000_000)
            }
        }
        throw lastError ?? URLError(.cannotLoadFromNetwork)
    }

    static func sha1(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = Insecure.SHA1()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Bytes downloaded so far, from several downloads at once.
private final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 0
    func add(_ delta: Int64) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        value += delta
        return value
    }
}

/// PrepareKit (PrepareKit/ in this repo): `libblockintouch_prepare.dylib`, loaded when needed.
struct PrepareKit: @unchecked Sendable {
    typealias Callback = @convention(c) (UnsafeMutableRawPointer?, Float, UnsafePointer<CChar>?) -> Void
    typealias Assemble = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?,
                                         UnsafePointer<CChar>?, UnsafePointer<CChar>?, Callback?,
                                         UnsafeMutableRawPointer?) -> UnsafeMutablePointer<CChar>?
    typealias Free = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

    let assembleFunction: Assemble
    let free: Free

    static var path: String {
        (Bundle.main.privateFrameworksPath ?? Bundle.main.bundlePath + "/Frameworks") + "/libblockintouch_prepare.dylib"
    }
    static var included: Bool { FileManager.default.fileExists(atPath: path) }

    static func load() throws -> PrepareKit {
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "it isn't in this build"
            throw BlockintouchError.message("Blockintouch's preparer couldn't be loaded (\(reason)). Update Blockintouch.")
        }
        guard let assemble = dlsym(handle, "bit_prepare_assemble"), let free = dlsym(handle, "bit_prepare_free") else {
            throw BlockintouchError.message("This build's preparer is too old. Update Blockintouch.")
        }
        return PrepareKit(assembleFunction: unsafeBitCast(assemble, to: Assemble.self),
                          free: unsafeBitCast(free, to: Free.self))
    }

    private final class Box {
        let handler: (Float, String?) -> Void
        init(_ handler: @escaping (Float, String?) -> Void) { self.handler = handler }
    }

    /// Runs `horizon_prepare::facts::assemble`. Blocks; call off the main thread.
    func assemble(facts: URL, clientJar: URL, assetIndex: URL, assetsDir: URL, output: URL,
                  progress: @escaping (Float, String?) -> Void) throws {
        let box = Unmanaged.passRetained(Box(progress))
        defer { box.release() }
        let callback: Callback = { context, fraction, message in
            guard let context else { return }
            let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
            box.handler(fraction, message.map { String(cString: $0) })
        }
        let error = facts.path.withCString { f in
            clientJar.path.withCString { c in
                assetIndex.path.withCString { i in
                    assetsDir.path.withCString { a in
                        output.path.withCString { o in
                            assembleFunction(f, c, i, a, o, callback, box.toOpaque())
                        }
                    }
                }
            }
        }
        if let error {
            let message = String(cString: error)
            free(error)
            Log.error(.horizon, "prepare failed: \(message)")
            throw BlockintouchError.message("Preparing Horizon's files failed: \(message)")
        }
    }
}
