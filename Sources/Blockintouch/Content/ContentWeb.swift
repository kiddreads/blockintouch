// Talking to the content sources: requests with readable errors, and downloads that are checked
// against the size and checksum their source lists before they count.

import CryptoKit
import Foundation

enum ContentWeb {
    static var userAgent: String {
        // Modrinth asks clients to name themselves.
        "Blockintouch/" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")
    }

    /// Files downloaded at the same time.
    static let parallel = 6

    static func request(_ url: URL, headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    static func service(_ url: URL?) -> String {
        let host = url?.host?.lowercased() ?? ""
        if isHost(host, under: "modrinth.com") { return "Modrinth" }
        if isHost(host, under: "curseforge.com") || isHost(host, under: "forgecdn.net") { return "CurseForge" }
        return host.isEmpty ? "The server" : host
    }

    static func isHost(_ host: String, under domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    // MARK: Errors

    static func statusError(_ code: Int, _ url: URL?) -> BlockintouchError {
        let name = service(url)
        switch code {
        case 429: return .message("\(name) is getting too many requests. Wait a minute and try again.")
        case 401, 403:
            return .message(name == "CurseForge" ? "CurseForge didn’t accept your API key. Check it, or enter a new one."
                                                 : "\(name) refused the request (\(code)).")
        case 404: return .message("\(name) doesn’t have that any more.")
        default: return .message("\(name) answered \(code). Try again later.")
        }
    }

    static func readable(_ error: Error, _ url: URL?) -> Error {
        guard let network = error as? URLError else { return error }
        switch network.code {
        case .cancelled: return CancellationError()
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed, .dataNotAllowed,
             .internationalRoamingOff, .cannotConnectToHost:
            return BlockintouchError.message("You’re offline. Connect to the internet and try again.")
        case .timedOut: return BlockintouchError.message("\(service(url)) didn’t answer in time. Try again.")
        default: return BlockintouchError.message("\(service(url)) couldn’t be reached: \(network.localizedDescription)")
        }
    }

    // MARK: Small requests

    static func get(_ url: URL, headers: [String: String] = [:], limit: Int = 32 << 20) async throws -> Data {
        try await send(request(url, headers: headers), limit: limit)
    }

    static func post(_ url: URL, json: Any, headers: [String: String] = [:], limit: Int = 32 << 20) async throws -> Data {
        var request = request(url, headers: headers)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: json)
        return try await send(request, limit: limit)
    }

    private static func send(_ request: URLRequest, limit: Int) async throws -> Data {
        var waited = false
        while true {
            let data: Data, response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch {
                throw readable(error, request.url)
            }
            let http = response as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            // A short wait the server asks for is worth taking once.
            if code == 429, !waited, let wait = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init), wait <= 10 {
                waited = true
                try await Task.sleep(nanoseconds: UInt64(max(1, wait)) * 1_000_000_000)
                continue
            }
            guard code == 200 else { throw statusError(code, request.url) }
            guard data.count <= limit else { throw BlockintouchError.message("The server sent too much. Try again later.") }
            return data
        }
    }

    // MARK: Downloads

    static func checksum(_ file: URL, _ hash: ContentHash) throws -> String {
        func digest<H: HashFunction>(_ hasher: H) throws -> String {
            var hasher = hasher
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            while true {
                let more = try autoreleasepool { () -> Bool in
                    guard let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                    hasher.update(data: chunk)
                    return true
                }
                if !more { break }
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        switch hash {
        case .sha1: return try digest(Insecure.SHA1())
        case .sha256: return try digest(SHA256())
        case .sha512: return try digest(SHA512())
        }
    }

    /// `size` 0 means unknown.
    static func matches(_ file: URL, size: Int64, checksum expected: String, hash: ContentHash) -> Bool {
        guard Files.exists(file), size <= 0 || Files.size(file) == size else { return false }
        return (try? checksum(file, hash)) == expected.lowercased()
    }

    /// Writes `target` only when what arrived has the listed size and checksum.
    static func download(_ url: URL, to target: URL, size: Int64, checksum: String, hash: ContentHash,
                         headers: [String: String] = [:]) async throws {
        guard url.scheme?.lowercased() == "https" else {
            throw BlockintouchError.message("This download points somewhere unexpected, so it was skipped.")
        }
        guard !checksum.isEmpty else {
            throw BlockintouchError.message("\(service(url)) lists no checksum for \(target.lastPathComponent), so it was skipped.")
        }
        var attempt = 1
        while true {
            try Task.checkCancellation()
            var failure: Error
            var again = true
            do {
                let (file, response) = try await URLSession.shared.download(for: request(url, headers: headers))
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                defer { try? FileManager.default.removeItem(at: file) }
                if code != 200 {
                    again = code == 429 || code >= 500
                    failure = statusError(code, url)
                } else if !matches(file, size: size, checksum: checksum, hash: hash) {
                    failure = BlockintouchError.message("\(target.lastPathComponent) didn’t match its checksum. Try again.")
                } else {
                    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if Files.exists(target) { try FileManager.default.removeItem(at: target) }
                    try FileManager.default.moveItem(at: file, to: target)
                    return
                }
            } catch let error as URLError {
                failure = readable(error, url)
            }
            if failure is CancellationError { throw failure }
            guard again, attempt < 3 else { throw failure }
            try await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
            attempt += 1
        }
    }

    /// Where a single project download may come from.
    static func allowedDownload(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        guard url.scheme?.lowercased() == "https" else { return false }
        return host == "cdn.modrinth.com" || host == "dl.playhorizon.dev"
            || host == "github.com" && url.path.contains("/releases/download/")
            || isHost(host, under: "forgecdn.net") || isHost(host, under: "curseforge.com")
    }

    /// A release's file, in the temporary folder, only when it is the listed one.
    static func download(_ release: ContentRelease) async throws -> URL {
        guard let url = release.url, allowedDownload(url) else {
            throw BlockintouchError.message("This download points somewhere unexpected, so it was skipped.")
        }
        try Files.requireSpace(release.size)
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("content-\(UUID().uuidString)")
        try await download(url, to: target, size: release.size, checksum: release.checksum, hash: release.hash)
        return target
    }

    struct Download: Sendable {
        var name: String
        /// Tried in order.
        var urls: [URL]
        var target: URL
        var size: Int64
        var checksum: String
        var hash: ContentHash
    }

    /// Several files at once. `progress` gets the files and bytes that have arrived.
    static func fetch(_ downloads: [Download], progress: @escaping @Sendable (_ files: Int, _ bytes: Int64) -> Void) async throws {
        try await withThrowingTaskGroup(of: Int64.self) { group in
            var next = 0, files = 0
            var bytes: Int64 = 0
            func add() {
                let item = downloads[next]
                next += 1
                group.addTask {
                    var failure: Error = BlockintouchError.message("\(item.name) has no download address.")
                    for url in item.urls {
                        do {
                            if !matches(item.target, size: item.size, checksum: item.checksum, hash: item.hash) {
                                try await download(url, to: item.target, size: item.size, checksum: item.checksum, hash: item.hash)
                            }
                            return Files.size(item.target)
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            failure = error
                        }
                    }
                    throw failure
                }
            }
            while next < min(parallel, downloads.count) { add() }
            while let size = try await group.next() {
                files += 1
                bytes += size
                progress(files, bytes)
                if next < downloads.count { add() }
            }
        }
    }

    // MARK: Dates

    /// ISO 8601 with or without fractions of a second.
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let plain = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: plain)
    }
}
