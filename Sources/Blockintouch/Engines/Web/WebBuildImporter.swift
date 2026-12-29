// Turns what the player picked (an offline .html, a zip or a folder) into a build folder. Only the
// player's own files are ever used: Blockintouch ships and downloads no game code.

import Foundation
import ZIPFoundation

enum WebBuildImporter {
    static let unrecognised = "That isn’t a browser build of Minecraft. Pick your offline .html file, or a zip or folder holding it."
    private static let unpackedName = "bt-unpacked.html"
    private static let assetFolder = "bt-assets"

    /// Fills `destination` (which must not exist yet) from `source`. Call off the main thread.
    static func build(from source: URL, into destination: URL, suffix: String,
                      progress: (String, Double?) -> Void) throws -> WebBuild {
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        let ext = source.pathExtension.lowercased()
        var inner = "" // the folder inside a zip, which often names the version

        if Files.isDirectory(source) {
            progress("Copying", nil)
            try copyFolder(source, to: destination)
        } else if ext == "zip" {
            let archive = try Zip.open(source)
            let members = Zip.files(archive)
            guard let prefix = root(in: members) else { throw BlockintouchError.message(unrecognised) }
            inner = prefix
            try Zip.extract(members, under: prefix, from: archive, to: destination) { progress("Unpacking", $0) }
        } else if ext == "html" || ext == "htm" {
            try Files.copy(source, to: destination.appendingPathComponent("index.html")) { progress("Copying", $0) }
        } else {
            throw BlockintouchError.message(unrecognised)
        }

        progress("Reading", nil)
        let entry = try entryPage(in: destination)
        let page = destination.appendingPathComponent(entry)
        let text = try Data(contentsOf: page, options: .mappedIfSafe)
        guard looksRight(text, folder: destination) else { throw BlockintouchError.message(unrecognised) }

        let version = version(page: text, fileName: source.lastPathComponent + " " + inner)
        var build = WebBuild(id: version + "~" + suffix, name: name(for: source, version: version), version: version)
        build.entry = entry
        build.isWasm = isWasm(page: text, folder: destination)
        build.namespace = namespace(page: text, version: version)
        if let slim = try unpack(text) {
            progress("Unpacking assets", nil)
            let folder = destination.appendingPathComponent(assetFolder)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            for (index, asset) in slim.assets.enumerated() {
                try asset.write(to: folder.appendingPathComponent("asset\(index).bin"))
            }
            // beside the page it came from, so its relative addresses still work
            let folderPath = (entry as NSString).deletingLastPathComponent
            guard folderPath.isEmpty else { build.bytes = Files.size(destination); return build }
            try slim.page.write(to: destination.appendingPathComponent(unpackedName))
            build.unpacked = unpackedName
        }
        build.bytes = Files.size(destination)
        return build
    }

    // MARK: - finding the files

    private static func copyFolder(_ source: URL, to destination: URL) throws {
        let manager = FileManager.default
        let base = source.resolvingSymlinksInPath().standardizedFileURL.path
        guard let walker = manager.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                              options: [.skipsHiddenFiles]) else {
            throw BlockintouchError.message("That folder couldn't be read.")
        }
        var files: [(URL, String)] = []
        var total: Int64 = 0
        for case let file as URL in walker {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            let path = file.resolvingSymlinksInPath().standardizedFileURL.path
            guard path.hasPrefix(base + "/"), let relative = Zip.safePath(String(path.dropFirst(base.count + 1))) else { continue }
            files.append((file, relative))
            total += Int64(values.fileSize ?? 0)
            guard files.count <= 4000 else {
                throw BlockintouchError.message("That folder has too many files. Pick the folder holding only the build.")
            }
        }
        try Files.requireSpace(total)
        for (file, relative) in files {
            let target = destination.appendingPathComponent(relative)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: file, to: target)
        }
    }

    /// The zip folder holding the page, or the loader files.
    private static func root(in members: [Zip.Member]) -> String? {
        if let prefix = Zip.root(holding: "index.html", in: members, maxDepth: 3) { return prefix }
        let marks = members.filter {
            let path = $0.path.lowercased()
            return path.hasSuffix(".html") || path.hasSuffix(".htm") || path.hasSuffix("classes.js") || path.hasSuffix("bootstrap.js")
        }
        guard let shallowest = marks.min(by: { $0.path.split(separator: "/").count < $1.path.split(separator: "/").count }) else { return nil }
        return shallowest.path.split(separator: "/").dropLast().map { $0 + "/" }.joined()
    }

    private static func entryPage(in folder: URL) throws -> String {
        let manager = FileManager.default
        let names = try manager.contentsOfDirectory(atPath: folder.path).sorted()
        if let index = names.first(where: { $0.lowercased() == "index.html" }) { return index }
        let pages = names.filter { $0.lowercased().hasSuffix(".html") || $0.lowercased().hasSuffix(".htm") }
        if let page = pages.max(by: { Files.size(folder.appendingPathComponent($0)) < Files.size(folder.appendingPathComponent($1)) }) {
            return page
        }
        // a bare loader folder: write the few lines of page the build expects
        let script = names.first { $0 == "bootstrap.js" } ?? names.first { $0 == "classes.js" }
        let assets = names.first { $0.lowercased().hasSuffix(".epw") } ?? names.first { $0.lowercased().hasSuffix(".epk") }
        guard let script, let assets else { throw BlockintouchError.message(unrecognised) }
        let page = """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>Eaglercraft</title>
        <style>html,body,#game_frame{margin:0;width:100%;height:100%;overflow:hidden;background:#000}</style>
        <script src="\(script)"></script>
        <script>
        "use strict";
        window.addEventListener("load", function () {
          window.eaglercraftXOpts = window.eaglercraftXOpts || { container: "game_frame", assetsURI: "\(assets)" };
          if (typeof main === "function") main();
        });
        </script></head><body id="game_frame"></body></html>
        """
        try Data(page.utf8).write(to: folder.appendingPathComponent("index.html"))
        return "index.html"
    }

    // MARK: - reading the build

    private static func contains(_ data: Data, _ word: String) -> Bool { data.range(of: Data(word.utf8)) != nil }

    private static func looksRight(_ page: Data, folder: URL) -> Bool {
        let words = ["eaglercraftXOpts", "minecraftOpts", "eaglercraft", "Eaglercraft"]
        if words.contains(where: { contains(page, $0) }) { return true }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.contains { $0.lowercased().hasSuffix(".epk") || $0.lowercased().hasSuffix(".epw") }
    }

    private static func isWasm(page: Data, folder: URL) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        if names.contains(where: { $0.hasSuffix(".wasm") || $0.hasSuffix(".epw") }) { return true }
        return contains(page, "WebAssembly.") && contains(page, "epw")
    }

    static func matches(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// The page's title first, then its opening text, then the file's name.
    static func version(page: Data, fileName: String) -> String {
        let head = String(decoding: page.prefix(300_000), as: UTF8.self)
        let number = #"(1\.\d{1,2}(?:\.\d{1,2})?)"#
        let title = matches("<title>([^<]{0,120})</title>", in: head) ?? ""
        let found = matches(number, in: title)
            ?? matches(#"(?:Eaglercraft(?:X)?|Minecraft)[ _\-]{0,3}"# + number, in: head)
            ?? matches(number, in: fileName.replacingOccurrences(of: "_", with: " "))
        guard let found else { return contains(page, "minecraftOpts") && !contains(page, "eaglercraftXOpts") ? "1.5.2" : "Unknown" }
        // EaglercraftX calls itself "1.8"; the game inside is 1.8.8
        return found == "1.8" ? "1.8.8" : found == "1.12" ? "1.12.2" : found == "1.5" ? "1.5.2" : found
    }

    static func namespace(page: Data, version: String) -> String {
        let marker = Data("localStorageNamespace".utf8)
        if let range = page.range(of: marker) {
            let around = String(decoding: page[range.lowerBound..<min(range.lowerBound + 120, page.endIndex)], as: UTF8.self)
            if let value = matches(#"localStorageNamespace["']?\s*:\s*["']([A-Za-z0-9_.\-]{1,60})["']"#, in: around) { return value }
        }
        let parts = version.split(separator: ".")
        if parts.count >= 2 && !version.hasPrefix("1.8") { return "_eaglercraft_\(parts[0]).\(parts[1])" }
        return "_eaglercraftX"
    }

    private static func name(for source: URL, version: String) -> String {
        let stem = source.deletingPathExtension().lastPathComponent
        let plain = ["index", "classes", "game", "download", "offline"].contains(stem.lowercased())
        if plain || stem.isEmpty { return version == "Unknown" ? "Web client" : "Web client \(version)" }
        return String(stem.replacingOccurrences(of: "_", with: " ").prefix(60))
    }

    // MARK: - unpacking

    /// Offline pages carry their assets as huge base64 text, which the browser engine would parse and
    /// decode on every start. Decode them once: each big data URL becomes a small relative address,
    /// and the build's own loader fetches it as it would fetch a file.
    static func unpack(_ page: Data) throws -> (page: Data, assets: [Data])? {
        let marker = Data("data:application/octet-stream;base64,".utf8)
        var out = Data()
        var assets: [Data] = []
        var copied = page.startIndex
        var search = page.startIndex
        while search < page.endIndex, let found = page.range(of: marker, in: search..<page.endIndex) {
            search = found.upperBound
            guard found.lowerBound > page.startIndex else { continue }
            let quote = page[found.lowerBound - 1]
            guard quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'"),
                  let end = page[found.upperBound...].firstIndex(of: quote), end - found.upperBound > 1_000_000,
                  let decoded = Data(base64Encoded: page[found.upperBound..<end]) else { continue }
            out.append(page[copied..<found.lowerBound])
            out.append(Data("\(assetFolder)/asset\(assets.count).bin".utf8))
            assets.append(decoded)
            copied = end
            search = end
        }
        guard !assets.isEmpty else { return nil }
        out.append(page[copied...])
        return (out, assets)
    }
}
