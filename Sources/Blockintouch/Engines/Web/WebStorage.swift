// Each installation's browser storage (worlds, settings), in its own WebKit data store: reached
// through an empty page of the game's origin, for the player's name, export, import and backups.

#if canImport(UIKit)
import UIKit
import WebKit
import ZIPFoundation

struct WebWorld: Identifiable, Hashable {
    var database: String
    var store: String
    var prefix: String
    var name: String
    var id: String { database + "/" + prefix }

    var object: [String: Any] { ["db": database, "store": store, "prefix": prefix, "name": name] }
}

@MainActor
final class WebStorage: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    static let saveExtension = "btsave"
    private static let marker = "bt.json"

    let web: WKWebView
    private let token = WebOptions.newToken()
    private var loading: CheckedContinuation<Void, Error>?
    private var navigation: WKNavigation?
    private var writer: Archive?
    private var written = 0
    private var writeError: Error?

    /// A new web view on the installation's data store, still on its empty page.
    static func open(profile: UUID, web: WKWebView? = nil) async throws -> WebStorage {
        let host = WebServerHost.shared
        try await host.start()
        let storage = WebStorage(web: web ?? WKWebView(frame: .zero, configuration: WebViewSetup.configuration(profile: profile)))
        host.mount(storage.token, .init())
        do {
            try await storage.load(host.url(storage.token, "__prepare"))
            _ = try await storage.web.evaluateJavaScript(try WebScripts.resource("web-saves") + "\n;true")
        } catch {
            storage.finish()
            throw error
        }
        return storage
    }

    private init(web: WKWebView) {
        self.web = web
        super.init()
        web.navigationDelegate = self
        web.configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "btSave")
    }

    /// Lets go of the web view (which then may load the game) and of the server address.
    func finish() {
        web.navigationDelegate = nil
        web.configuration.userContentController.removeScriptMessageHandler(forName: "btSave", contentWorld: .page)
        WebServerHost.shared.unmount(token)
    }

    private func load(_ url: URL) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            loading = done
            navigation = web.load(URLRequest(url: url, timeoutInterval: 15))
        }
    }

    /// Only for our own load: a view started ahead of time may still report its blank page.
    private func loaded(_ finished: WKNavigation?, _ error: Error?) {
        guard finished === navigation else { return }
        let waiting = loading
        loading = nil
        if let error { waiting?.resume(throwing: error) } else { waiting?.resume() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded(navigation, nil) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loaded(navigation, error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loaded(navigation, error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loaded(navigation, BlockintouchError.message("The browser engine stopped. Try again."))
    }

    private func call(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        do {
            return try await web.callAsyncJavaScript(body, arguments: arguments, contentWorld: .page)
        } catch {
            let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
            Log.error(.web, "Saves: \(message)")
            throw BlockintouchError.message("The saves couldn't be read or written. \(message)")
        }
    }

    /// Writes the name, skin and chosen settings before a start. Returns the game's key bindings.
    func prepare(_ arguments: [String: Any]) async throws -> Any? {
        try await call("return await window.__btSaves.prepare(a);", ["a": arguments])
    }

    func worlds() async throws -> [WebWorld] {
        let found = try await call("return await window.__btSaves.worlds();") as? [[String: Any]] ?? []
        return found.compactMap { entry in
            guard let database = entry["db"] as? String, let store = entry["store"] as? String,
                  let prefix = entry["prefix"] as? String, let name = entry["name"] as? String else { return nil }
            return WebWorld(database: database, store: store, prefix: prefix, name: name)
        }
    }

    // MARK: - export

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let writer, let text = message.body as? String else {
            return replyHandler(nil, "not saving")
        }
        do {
            written += 1
            try Self.add(Data(text.utf8), as: String(format: "%06d.json", written), to: writer)
            replyHandler(true, nil)
        } catch {
            writeError = error
            replyHandler(nil, "couldn't write the file")
        }
    }

    private static func add(_ data: Data, as name: String, to archive: Archive) throws {
        try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { position, size in
            data.subdata(in: Int(position)..<Int(position) + size)
        }
    }

    /// All of the installation's storage, or one world, as a .btsave file at `url`.
    func export(to url: URL, world: WebWorld? = nil) async throws {
        try? FileManager.default.removeItem(at: url)
        let archive = try Archive(url: url, accessMode: .create)
        try Self.add(try JSONSerialization.data(withJSONObject: ["format": 1, "world": world?.name ?? ""]), as: Self.marker, to: archive)
        writer = archive
        written = 0
        writeError = nil
        defer { writer = nil }
        do {
            _ = try await call("return await window.__btSaves.dump(world);", ["world": world?.object ?? NSNull()])
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw writeError ?? error
        }
    }

    // MARK: - import

    private static func information(_ archive: Archive) -> [String: Any]? {
        guard let entry = archive[marker], entry.uncompressedSize < 4096 else { return nil }
        var data = Data()
        _ = try? archive.extract(entry) { data.append($0) }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// The world's name when the file holds a single world; nil for a whole installation's saves.
    static func worldName(in url: URL) -> String? {
        guard let archive = try? Zip.open(url), let name = information(archive)?["world"] as? String, !name.isEmpty else { return nil }
        return name
    }

    /// Reads a .btsave: a whole-installation file replaces everything; a world is added beside the
    /// others. Returns the added world's name.
    @discardableResult
    func restore(from url: URL) async throws -> String? {
        let wrong = BlockintouchError.message("That isn't a Java (Web) save file.")
        let archive = try Zip.open(url)
        func read(_ entry: Entry) throws -> Data {
            guard entry.uncompressedSize < 64 << 20 else { throw wrong }
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            return data
        }
        guard let info = Self.information(archive), info["format"] as? Int == 1 else { throw wrong }
        let entries = archive.filter { $0.path != Self.marker && $0.path.hasSuffix(".json") }.sorted { $0.path < $1.path }
        var added: String?
        if let world = info["world"] as? String, !world.isEmpty {
            // the last message names the world's folder
            guard let last = entries.last,
                  let message = (try? JSONSerialization.jsonObject(with: try read(last))) as? [String: Any],
                  let prefix = message["prefix"] as? String, let name = message["name"] as? String else { throw wrong }
            added = try await call("return await window.__btSaves.chooseFolder(target);",
                                   ["target": ["prefix": prefix, "name": name]]) as? String
        } else {
            _ = try await call("await window.__btSaves.wipe(); return true;")
        }
        for entry in entries {
            let text = String(decoding: try read(entry), as: UTF8.self)
            _ = try await call("return await window.__btSaves.apply(text);", ["text": text])
        }
        return added
    }
}

/// Where the web client's storage lives, and the copies of it Blockintouch keeps.
@MainActor
enum WebSaves {
    static var backups: URL { AppPaths.documents.appendingPathComponent("Web Backups", isDirectory: true) }
    static var exports: URL { AppPaths.documents.appendingPathComponent("Web Exports", isDirectory: true) }
    static var downloads: URL { AppPaths.documents.appendingPathComponent("Web Downloads", isDirectory: true) }
    private static let keptBackups = 3

    private static func folderName(_ profile: GameProfile) -> String {
        Files.safeName(profile.name) + " " + profile.id.uuidString.prefix(8)
    }

    static func worlds(_ profile: GameProfile) async throws -> [WebWorld] {
        let storage = try await WebStorage.open(profile: profile.id)
        defer { storage.finish() }
        return try await storage.worlds()
    }

    static func export(_ profile: GameProfile, world: WebWorld? = nil) async throws -> URL {
        let storage = try await WebStorage.open(profile: profile.id)
        defer { storage.finish() }
        let name = Files.safeName(world?.name ?? profile.name, fallback: "Saves") + "." + WebStorage.saveExtension
        let url = AppPaths.ensure(exports).appendingPathComponent(name)
        try await storage.export(to: url, world: world)
        return url
    }

    static func restore(_ profile: GameProfile, from url: URL) async throws -> String? {
        // a copy first: the picked file may sit in iCloud or another app
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".btsave")
        defer { try? FileManager.default.removeItem(at: copy) }
        try await Task.detached {
            try Files.reading(url) { try Files.copy($0, to: copy) { _ in } }
        }.value
        let storage = try await WebStorage.open(profile: profile.id)
        defer { storage.finish() }
        return try await storage.restore(from: copy)
    }

    /// A copy of the storage in Documents, keeping the last few.
    static func backUp(_ profile: GameProfile) async {
        let task = UIApplication.shared.beginBackgroundTask(withName: "Backing up worlds")
        defer { UIApplication.shared.endBackgroundTask(task) }
        do {
            let storage = try await WebStorage.open(profile: profile.id)
            defer { storage.finish() }
            guard try await !storage.worlds().isEmpty else { return }
            let folder = AppPaths.ensure(backups.appendingPathComponent(folderName(profile), isDirectory: true))
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
            let url = folder.appendingPathComponent(formatter.string(from: Date()) + "." + WebStorage.saveExtension)
            let partial = url.appendingPathExtension("part")
            try await storage.export(to: partial)
            try FileManager.default.moveItem(at: partial, to: url)
            let kept = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                .filter { $0.hasSuffix("." + WebStorage.saveExtension) }.sorted()
            for name in kept.dropLast(keptBackups) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
            Log.info(.web, "Backed up \(profile.name)'s saves")
        } catch {
            Log.error(.web, "Backup of \(profile.name) failed: \(error.localizedDescription)")
        }
    }

    /// Where WebKit keeps the installation's data store, when it can be seen. For sizes only.
    static func dataFolder(_ id: UUID) -> URL? {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("WebKit")
        let bundle = Bundle.main.bundleIdentifier ?? ""
        for base in [library.appendingPathComponent("WebsiteDataStore"),
                     library.appendingPathComponent(bundle).appendingPathComponent("WebsiteDataStore")] {
            for name in [id.uuidString, id.uuidString.lowercased()] {
                let folder = base.appendingPathComponent(name)
                if Files.isDirectory(folder) { return folder }
            }
        }
        return nil
    }

    /// Removes the installation's worlds and settings. Nothing may be showing its data store.
    static func delete(_ id: UUID) async throws {
        WebEngine.releasePrewarmed(id)
        // WebKit releases a data store a moment after its last web view goes
        for attempt in 0... {
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: id)
                return
            } catch {
                if attempt == 5 { throw BlockintouchError.message("The saves are still in use. Restart Blockintouch, then delete them.") }
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    static func stored() async -> [UUID] { await WKWebsiteDataStore.allDataStoreIdentifiers }
}

/// How every Java (Web) view is set up.
@MainActor
enum WebViewSetup {
    static func configuration(profile: UUID) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: profile)
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.dataDetectorTypes = []
        configuration.preferences.isTextInteractionEnabled = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        unlockFrameRate(configuration.preferences)
        return configuration
    }

    /// Safari holds pages at 60 Hz unless a feature switch says otherwise. The switch is private
    /// WebKit API, so it is looked up and simply skipped when it isn't there.
    private static func unlockFrameRate(_ preferences: WKPreferences) {
        let list = NSSelectorFromString("_features"), set = NSSelectorFromString("_setEnabled:forFeature:")
        let type: AnyObject = WKPreferences.self
        guard type.responds(to: list), preferences.responds(to: set),
              let features = type.perform(list)?.takeUnretainedValue() as? [NSObject] else { return }
        for feature in features {
            guard feature.responds(to: NSSelectorFromString("key")),
                  feature.value(forKey: "key") as? String == "PreferPageRenderingUpdatesNear60FPSEnabled" else { continue }
            typealias Setter = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
            unsafeBitCast(preferences.method(for: set), to: Setter.self)(preferences, set, false, feature)
        }
    }
}
#endif
