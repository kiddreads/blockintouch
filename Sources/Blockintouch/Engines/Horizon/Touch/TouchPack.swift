// Reads a Bedrock touch controls resource pack the player imported (.mcpack, or the packs inside an
// .mcaddon) and turns its textures into pictures Horizon can draw. Blockintouch ships none of these
// pictures: they stay the player's own files, in Application Support/TouchPacks on the device.
// No app-only types here, so tools/touch-pack-check runs this exact code on a Mac.

import Accelerate
import CoreGraphics
import Foundation
import ImageIO

/// One of a pack's looks: a subpack, or the pack itself when it has none (folder "").
struct TouchPackStyle: Hashable, Sendable {
    var folder: String
    var title: String
}

/// An imported pack, as it sits in its folder.
struct TouchPack: Identifiable, Hashable, Sendable {
    /// The folder's name.
    var id: String
    var name: String
    /// What the style buttons start with.
    var shortName: String
    var version: String
    var styles: [TouchPackStyle]
    /// The pack's own F1 button: its centre's offset right of the screen's top middle and its side,
    /// in Bedrock's GUI units. Nil when the pack doesn't place one.
    var f1: TouchPackF1?

    func title(_ style: TouchPackStyle) -> String {
        style.title.isEmpty ? shortName : "\(shortName) – \(style.title)"
    }
}

/// A texture a button uses: a whole file, or a part of a sheet (in the sheet's 256-wide units).
struct TouchPackSource: Hashable, Sendable {
    var file: URL
    var crop: CGRect? = nil
}

enum TouchPackError: LocalizedError {
    case noPack

    var errorDescription: String? {
        "No touch control textures found. Pick a Bedrock resource pack (.mcpack or .mcaddon) that changes the touch buttons."
    }
}

enum TouchPackLibrary {
    /// Our own record beside the pack's files: the name the player gave it.
    private static let record = "blockintouch.json"
    private static let textureTypes = ["tga", "png", "jpg", "jpeg"]

    // MARK: - what a button takes

    /// What Horizon asks for (the key mapping a button sends, "pause", a D-pad arm or the joystick,
    /// with `@state` for what the player is doing) and the pack textures for it, best first. A
    /// "_pressed" texture beside the one chosen is its held look.
    static func wanted(dpad: Bool, f1Texture: String?) -> [(key: String, textures: [String])] {
        // The D-pad's screen is the classic one (gui/controls); the joystick's is the newer one (ui).
        func either(_ name: String) -> [String] {
            dpad ? ["gui/controls/\(name)", "ui/\(name)"] : ["ui/\(name)", "gui/controls/\(name)"]
        }
        var list: [(String, [String])] = [
            ("key.attack", ["ui/attack"]),
            ("key.use", ["ui/interact"]),
            ("key.jump", dpad ? ["gui/controls/jump", "gui/controls/jump_dpad", "ui/jump"] : ["ui/jump", "gui/controls/jump"]),
            ("key.sneak", dpad ? ["gui/controls/sneak_dpad", "gui/controls/sneak", "ui/sneak"] : ["ui/sneak", "gui/controls/sneak"]),
            ("key.sprint", ["ui/sprint"]),
            ("key.sprint@disable", ["ui/sprint_disable"]),
            ("key.pickItem", ["ui/pick_block"]),
            ("key.use@mount", ["ui/mount"]),
            ("key.use@horse", ["ui/horse_ride", "ui/mount"]),
            ("key.use@box", ["ui/box_ride", "ui/mount"]),
            ("key.sneak@horse", ["ui/horse_exit", "gui/controls/dismount"]),
            ("key.sneak@box", ["ui/box_exit", "gui/controls/dismount"]),
            ("key.jump@fly", either("flyingascend")),
            ("key.sneak@fly", either("flyingdescend")),
            ("key.jump@water", either("waterascend")),
            ("key.sneak@water", either("waterdescend")),
            ("key.togglePerspective", ["ui/perspective"]),
            ("key.toggleGui", [f1Texture, "ui/pm5/f1_button", "ui/pandamine5/hide_gui", "ui/f1_button", "ui/hide_gui"].compactMap { $0 }),
            ("stick.frame", ["ui/joystick_frame"]),
            ("stick.knob", ["ui/joystick_knob"]),
        ]
        for arm in ["up", "down", "left", "right", "up_left", "up_right", "down_left", "down_right"] {
            list.append((arm, ["gui/controls/\(arm)"]))
        }
        return list
    }

    /// The buttons Bedrock takes from its sheet of GUI sprites, textures/gui/gui.
    private static let sheet: [(key: String, crop: CGRect)] = [
        ("pause", CGRect(x: 200, y: 64, width: 18, height: 18)),
        ("key.chat", CGRect(x: 200, y: 82, width: 18, height: 18)),
    ]

    /// The textures a style plays with, by what Horizon asks for (`key` and `key:pressed`).
    static func resolve(_ textures: [String: URL], dpad: Bool, f1Texture: String?) -> [String: TouchPackSource] {
        var out: [String: TouchPackSource] = [:]
        for (key, names) in wanted(dpad: dpad, f1Texture: f1Texture) {
            guard let name = names.first(where: { textures[$0.lowercased()] != nil }) else { continue }
            out[key] = TouchPackSource(file: textures[name.lowercased()]!)
            if let pressed = textures[name.lowercased() + "_pressed"] {
                out[key + ":pressed"] = TouchPackSource(file: pressed)
            }
        }
        if let gui = textures["gui/gui"] {
            for (key, crop) in sheet { out[key] = TouchPackSource(file: gui, crop: crop) }
        }
        return out
    }

    // MARK: - reading a pack

    /// A style's textures, keyed by path under textures/ without the extension: the subpack's file
    /// wins over the base pack's, as Bedrock layers them.
    static func textures(in pack: URL, style: String) -> [String: URL] {
        var index: [String: URL] = [:]
        var layers = [pack.appendingPathComponent("textures", isDirectory: true)]
        if !style.isEmpty { layers.append(pack.appendingPathComponent("subpacks/\(style)/textures", isDirectory: true)) }
        for layer in layers {
            var found: [String: (rank: Int, url: URL)] = [:]
            for (path, url) in files(under: layer) {
                let ext = (path as NSString).pathExtension.lowercased()
                guard let rank = textureTypes.firstIndex(of: ext) else { continue }
                let name = (path as NSString).deletingPathExtension.lowercased()
                if found[name].map({ rank < $0.rank }) ?? true { found[name] = (rank, url) }
            }
            for (name, file) in found { index[name] = file.url }
        }
        return index
    }

    /// Every regular file below `folder`, by its path from there.
    private static func files(under folder: URL) -> [(path: String, url: URL)] {
        guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return [] }
        var out: [(String, URL)] = []
        while let path = walker.nextObject() as? String {
            guard walker.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
            out.append((path, folder.appendingPathComponent(path)))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    /// Bedrock's JSON: comments and trailing commas allowed.
    private static func json(_ url: URL) -> [String: Any]? {
        guard var data = try? Data(contentsOf: url), data.count < 2_000_000 else { return nil }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = Data(data.dropFirst(3)) }
        return (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])) as? [String: Any]
    }

    /// A name without Bedrock's § colour codes and private-use glyphs: its first line.
    static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var skip = false
        for scalar in text.unicodeScalars {
            if skip { skip = false; continue }
            if scalar == "§" { skip = true; continue }
            if (0xE000...0xF8FF).contains(scalar.value) { continue }
            out.append(scalar)
        }
        return String(out).components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
    }

    /// "Old Touch Controls & Top Buttons" reads "Old + Top" on a style button.
    static func styleTitle(_ name: String) -> String {
        clean(name)
            .replacingOccurrences(of: "& Top Buttons", with: "+ Top")
            .split(separator: " ")
            .filter { !["touch", "controls", "buttons"].contains($0.lowercased()) }
            .joined(separator: " ")
    }

    /// "PandaMine's Enhanced Touch Controls" is "PandaMine".
    static func shortName(_ name: String) -> String {
        for possessive in ["'s ", "’s "] {
            if let range = name.range(of: possessive), range.lowerBound > name.startIndex {
                return String(name[..<range.lowerBound].prefix(24))
            }
        }
        return String(name.prefix(24)).trimmingCharacters(in: .whitespaces)
    }

    /// The pack in `folder`; nil unless it is a resource pack.
    static func read(_ folder: URL) -> TouchPack? {
        guard let manifest = json(folder.appendingPathComponent("manifest.json")),
              let header = manifest["header"] as? [String: Any],
              (manifest["modules"] as? [[String: Any]])?.contains(where: { $0["type"] as? String == "resources" }) == true
        else { return nil }
        let given = (json(folder.appendingPathComponent(record))?["name"] as? String).map { String($0.prefix(40)) }
        let title = clean(header["name"] as? String ?? "")
        let name = given ?? (title.isEmpty ? "Touch pack" : title)
        var styles: [TouchPackStyle] = []
        // Bedrock's slider runs from the last listed to the first.
        for subpack in ((manifest["subpacks"] as? [[String: Any]]) ?? []).reversed() {
            guard let style = subpack["folder_name"] as? String, isComponent(style),
                  !styles.contains(where: { $0.folder == style }) else { continue }
            let title = styleTitle(subpack["name"] as? String ?? "")
            styles.append(TouchPackStyle(folder: style, title: String((title.isEmpty ? style : title).prefix(40))))
        }
        if styles.isEmpty { styles = [TouchPackStyle(folder: "", title: "")] }
        let version = (header["version"] as? [Any])?.map { "\($0)" }.joined(separator: ".") ?? header["version"] as? String ?? ""
        return TouchPack(id: folder.lastPathComponent, name: name, shortName: given ?? shortName(name),
                         version: version, styles: styles, f1: f1(in: folder))
    }

    private static func f1(in folder: URL) -> TouchPackF1? {
        guard let variables = json(folder.appendingPathComponent("ui/_global_variables.json")),
              variables["$f1_enabled"] as? Bool != false,
              variables.keys.contains(where: { $0.hasPrefix("$f1") }) else { return nil }
        let offset = (variables["$f1_offset"] as? [NSNumber])?.first?.doubleValue
        let size = (variables["$f1_size"] as? [NSNumber])?.first?.doubleValue
        return TouchPackF1(x: min(max(offset ?? 48.5, -300), 300), size: min(max(size ?? 18, 8), 60))
    }

    private static func f1Texture(in folder: URL) -> String? {
        let name = json(folder.appendingPathComponent("ui/_global_variables.json"))?["$f1_texture"] as? String
        return name.map { $0.hasPrefix("textures/") ? String($0.dropFirst("textures/".count)) : $0 }
    }

    private static func isComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
    }

    /// The imported packs under `root`, by name.
    static func installed(in root: URL) -> [TouchPack] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                    options: [.skipsHiddenFiles])) ?? []
        return folders.compactMap(read).sorted {
            ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id)
        }
    }

    // MARK: - importing

    /// A pack found in what was unzipped.
    private struct Found {
        var folder: URL
        var pack: TouchPack
        var header: [String: Any]
        /// Every texture file's path in the pack, with its bytes.
        var textureFiles: [String: Data]
        var fileCount: Int
    }

    /// Copies every touch pack under `unpacked` (an unzipped .mcpack or .mcaddon) into `root`.
    /// Importing a pack again replaces it. Variants of one pack whose textures are all the same (an
    /// .mcaddon's "F1" and "No F1") become one: the F1 button is a setting here.
    static func install(unpacked: URL, into root: URL) throws -> [TouchPack] {
        var found: [Found] = []
        for (path, url) in files(under: unpacked) where (path as NSString).lastPathComponent.lowercased() == "manifest.json" {
            guard path.split(separator: "/").count <= 5 else { continue }
            let folder = url.deletingLastPathComponent()
            guard let pack = read(folder), let header = json(url)?["header"] as? [String: Any] else { continue }
            guard pack.styles.contains(where: {
                !resolve(textures(in: folder, style: $0.folder), dpad: false, f1Texture: f1Texture(in: folder)).isEmpty
            }) else { continue }
            let all = files(under: folder)
            var textureFiles: [String: Data] = [:]
            for (path, url) in all where (path.hasPrefix("textures/") || path.hasPrefix("subpacks/"))
                && textureTypes.contains((path as NSString).pathExtension.lowercased()) {
                textureFiles[path] = try Data(contentsOf: url)
            }
            found.append(Found(folder: folder, pack: pack, header: header, textureFiles: textureFiles, fileCount: all.count))
        }
        // The fuller variant first, so the plainer one is the one dropped.
        found.sort { ($0.textureFiles.count, $0.fileCount) > ($1.textureFiles.count, $1.fileCount) }
        var kept: [Found] = []
        for candidate in found where !kept.contains(where: { other in
            other.pack.styles.map(\.folder) == candidate.pack.styles.map(\.folder)
                && candidate.textureFiles.allSatisfy { other.textureFiles[$0.key] == $0.value }
        }) {
            kept.append(candidate)
        }
        guard !kept.isEmpty else { throw TouchPackError.noPack }

        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        var installed: [TouchPack] = []
        for item in kept {
            let id = folderName(item.header["uuid"] as? String ?? item.pack.name)
            let destination = root.appendingPathComponent(id, isDirectory: true)
            let staging = root.appendingPathComponent(".\(id).new", isDirectory: true)
            try? manager.removeItem(at: staging)
            defer { try? manager.removeItem(at: staging) }
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
            for part in ["manifest.json", "textures", "subpacks", "ui"] {
                let source = item.folder.appendingPathComponent(part)
                if manager.fileExists(atPath: source.path) {
                    try manager.copyItem(at: source, to: staging.appendingPathComponent(part))
                }
            }
            let renamed = destination.appendingPathComponent(record)
            if manager.fileExists(atPath: renamed.path) {
                try manager.copyItem(at: renamed, to: staging.appendingPathComponent(record))
            }
            try? manager.removeItem(at: destination)
            try manager.moveItem(at: staging, to: destination)
            if let pack = read(destination) { installed.append(pack) }
        }
        return installed
    }

    private static func folderName(_ wanted: String) -> String {
        let safe = String(wanted.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? Character($0) : "-"
        }.prefix(64))
        return safe.isEmpty ? "pack" : safe
    }

    static func rename(_ id: String, to name: String, in root: URL) throws {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard isComponent(id), !name.isEmpty else { return }
        let data = try JSONSerialization.data(withJSONObject: ["name": name])
        try data.write(to: root.appendingPathComponent(id).appendingPathComponent(record), options: .atomic)
    }

    static func remove(_ id: String, from root: URL) throws {
        guard isComponent(id) else { return }
        try FileManager.default.removeItem(at: root.appendingPathComponent(id, isDirectory: true))
    }

    // MARK: - pictures for Horizon

    /// The pictures of `choice`, or nil when that pack or style is gone (the built-in art then).
    static func skin(_ choice: TouchPackChoice, dpad: Bool, in root: URL) -> TouchPackSkin? {
        guard isComponent(choice.pack) else { return nil }
        let folder = root.appendingPathComponent(choice.pack, isDirectory: true)
        guard let pack = read(folder), pack.styles.contains(where: { $0.folder == choice.style }) else { return nil }
        let sources = resolve(textures(in: folder, style: choice.style), dpad: dpad, f1Texture: f1Texture(in: folder))
        var made: [TouchPackSource: [String: Any]] = [:]
        var pictures: [String: [String: Any]] = [:]
        for (key, source) in sources {
            if made[source] == nil { made[source] = picture(source)?.encoded }
            pictures[key] = made[source]
        }
        return TouchPackSkin(pictures: pictures, f1: pack.f1)
    }

    /// The most a side of a picture, and the rectangles one picture may take to draw.
    private static let largestSide = 128, mostRects = 6000

    struct Picture {
        var width: Int
        var height: Int
        /// x, y, width, height and the colour as ARGB. None for a fully clear texture.
        var rects: [(x: Int, y: Int, w: Int, h: Int, argb: UInt32)]

        /// Sixteen hex digits a rectangle: x, y, w, h (two each), then the colour.
        var encoded: [String: Any] {
            let digits = Array("0123456789abcdef".utf8)
            var text: [UInt8] = []
            text.reserveCapacity(rects.count * 16)
            func put(_ value: UInt32, _ count: Int) {
                for i in stride(from: count - 1, through: 0, by: -1) { text.append(digits[Int((value >> (UInt32(i) * 4)) & 15)]) }
            }
            for r in rects {
                put(UInt32(r.x), 2); put(UInt32(r.y), 2); put(UInt32(r.w), 2); put(UInt32(r.h), 2); put(r.argb, 8)
            }
            return ["w": width, "h": height, "rects": String(decoding: text, as: UTF8.self)]
        }
    }

    /// The texture's own pixels (not premultiplied, no colour conversion) as solid rectangles:
    /// drawn scaled with hard edges, that is nearest-neighbour. Larger textures are sampled down.
    static func picture(_ source: TouchPackSource) -> Picture? {
        guard let file = CGImageSourceCreateWithURL(source.file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any],
              let fullWidth = properties[kCGImagePropertyPixelWidth] as? Int,
              let fullHeight = properties[kCGImagePropertyPixelHeight] as? Int,
              fullWidth > 0, fullHeight > 0, fullWidth <= 2048, fullHeight <= 2048,
              var image = CGImageSourceCreateImageAtIndex(file, 0, nil) else { return nil }
        if let crop = source.crop {
            let scale = CGFloat(image.width) / 256
            let part = CGRect(x: crop.minX * scale, y: crop.minY * scale, width: crop.width * scale, height: crop.height * scale)
            guard CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(part),
                  let cropped = image.cropping(to: part) else { return nil }
            image = cropped
        }
        guard let pixels = argb(image) else { return nil }
        var side = min(max(image.width, image.height), largestSide)
        while true {
            let shrink = Double(side) / Double(max(image.width, image.height))
            let width = max(Int((Double(image.width) * shrink).rounded()), 1)
            let height = max(Int((Double(image.height) * shrink).rounded()), 1)
            var sampled: [[UInt32]] = []
            sampled.reserveCapacity(height)
            for y in 0..<height {
                // The source pixel under this one's middle.
                let line: Int = (y * 2 + 1) * image.height / (height * 2)
                var row: [UInt32] = []
                row.reserveCapacity(width)
                for x in 0..<width {
                    let column: Int = (x * 2 + 1) * image.width / (width * 2)
                    row.append(pixels[line * image.width + column])
                }
                sampled.append(row)
            }
            let rects = rectangles(sampled)
            if rects.count <= mostRects || side <= 16 {
                return Picture(width: width, height: height, rects: rects)
            }
            side /= 2
        }
    }

    /// Rows from the top, one ARGB value a pixel.
    private static func argb(_ image: CGImage) -> [UInt32]? {
        let own = image.colorSpace.flatMap { $0.model == .indexed ? $0.baseColorSpace : $0 }
        guard let space = own?.model == .rgb ? own : CGColorSpace(name: CGColorSpace.sRGB),
              var format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: space,
                                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.first.rawValue))
        else { return nil }
        var buffer = vImage_Buffer()
        guard vImageBuffer_InitWithCGImage(&buffer, &format, nil, image, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
              let data = buffer.data else { return nil }
        defer { free(data) }
        var out: [UInt32] = []
        out.reserveCapacity(image.width * image.height)
        for y in 0..<image.height {
            let row = data.advanced(by: y * buffer.rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in 0..<image.width {
                let p = row + x * 4
                out.append(UInt32(p[0]) << 24 | UInt32(p[1]) << 16 | UInt32(p[2]) << 8 | UInt32(p[3]))
            }
        }
        return out
    }

    /// Runs of one colour along each row, joined downwards where the next row has the same run.
    private static func rectangles(_ rows: [[UInt32]]) -> [(x: Int, y: Int, w: Int, h: Int, argb: UInt32)] {
        struct Run: Hashable { var x: Int, w: Int, argb: UInt32 }
        var out: [(x: Int, y: Int, w: Int, h: Int, argb: UInt32)] = []
        var open: [Run: Int] = [:]
        for (y, row) in rows.enumerated() {
            var next: [Run: Int] = [:]
            var x = 0
            while x < row.count {
                let start = x
                let colour = row[x]
                while x < row.count && row[x] == colour { x += 1 }
                if colour >> 24 == 0 { continue }
                let run = Run(x: start, w: x - start, argb: colour)
                if let index = open[run] {
                    out[index].h += 1
                    next[run] = index
                } else {
                    next[run] = out.count
                    out.append((start, y, x - start, 1, colour))
                }
            }
            open = next
        }
        return out
    }
}
