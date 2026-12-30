// tools/touch-pack-check (run.sh): what an imported pack resolves to.
import CoreGraphics
import Foundation
import ImageIO

struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element]
    init(from decoder: Decoder) throws { elements = try [Element](from: decoder) }
}

let unpacked = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
var failures: [String] = []

/// The file's pixels as Core Graphics draws them (premultiplied), to compare a picture with.
func drawn(_ source: TouchPackSource) -> (width: Int, height: Int, pixels: [UInt8])? {
    guard let file = CGImageSourceCreateWithURL(source.file as CFURL, nil),
          var image = CGImageSourceCreateImageAtIndex(file, 0, nil) else { return nil }
    if let crop = source.crop {
        let k = CGFloat(image.width) / 256
        guard let part = image.cropping(to: crop.applying(CGAffineTransform(scaleX: k, y: k))) else { return nil }
        image = part
    }
    let own = image.colorSpace.flatMap { $0.model == .indexed ? $0.baseColorSpace : $0 }
    let space = own?.model == .rgb ? own! : CGColorSpace(name: CGColorSpace.sRGB)!
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let made = pixels.withUnsafeMutableBytes { bytes -> Bool in
        guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return false }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
    }
    return made ? (image.width, image.height, pixels) : nil
}

/// The picture's rectangles painted back are the texture's pixels (within premultiplying's rounding).
func check(_ source: TouchPackSource, _ label: String) -> String {
    guard let picture = TouchPackLibrary.picture(source), let original = drawn(source) else {
        failures.append("\(label): unreadable")
        return "unreadable"
    }
    if picture.width == original.width && picture.height == original.height {
        var painted = [UInt32](repeating: 0, count: picture.width * picture.height)
        for r in picture.rects {
            for y in r.y..<r.y + r.h {
                for x in r.x..<r.x + r.w { painted[y * picture.width + x] = r.argb }
            }
        }
        var wrong = 0
        for (i, value) in painted.enumerated() {
            let a = Int(value >> 24)
            let want = [a] + [16, 8, 0].map { (Int((value >> UInt32($0)) & 255) * a + 127) / 255 }
            if zip(want, original.pixels[i * 4..<i * 4 + 4]).contains(where: { abs($0 - Int($1)) > 1 }) { wrong += 1 }
        }
        if wrong > 0 { failures.append("\(label): \(wrong) pixels differ from the texture") }
    }
    return picture.rects.isEmpty ? "clear (invisible, still touchable)" : "\(picture.width)×\(picture.height), \(picture.rects.count) rects"
}

do {
    let packs = try TouchPackLibrary.install(unpacked: unpacked, into: root)
    // Importing again replaces, never doubles.
    _ = try TouchPackLibrary.install(unpacked: unpacked, into: root)
    if TouchPackLibrary.installed(in: root).count != packs.count { failures.append("a second import doubled the packs") }
    for pack in packs {
        print("\(pack.name) (\(pack.shortName), v\(pack.version)) → TouchPacks/\(pack.id)")
        print("  F1: \(pack.f1.map { "offset \($0.x), size \($0.size)" } ?? "not placed by the pack")")
        for style in pack.styles {
            let folder = root.appendingPathComponent(pack.id)
            let textures = TouchPackLibrary.textures(in: folder, style: style.folder)
            for dpad in [false, true] {
                print("\n  [\(pack.title(style))] folder '\(style.folder)', \(dpad ? "D-pad" : "joystick") layouts")
                let sources = TouchPackLibrary.resolve(textures, dpad: dpad, f1Texture: nil)
                for (key, source) in sources.sorted(by: { $0.key < $1.key }) {
                    let path = source.file.path.components(separatedBy: "/\(pack.id)/").last ?? source.file.path
                    let crop = source.crop.map { " @\(Int($0.minX)),\(Int($0.minY))" } ?? ""
                    let what = check(source, "\(pack.title(style)) \(key)")
                    // The D-pad's list shows only what differs from the joystick's.
                    let same = dpad && TouchPackLibrary.resolve(textures, dpad: false, f1Texture: nil)[key] == source
                    if !same { print("    \(key.padding(toLength: 28, withPad: " ", startingAt: 0)) \(path)\(crop)  \(what)") }
                }
                let missing = TouchPackLibrary.wanted(dpad: dpad, f1Texture: nil).map(\.key).filter { sources[$0] == nil }
                if !dpad { print("    own art (no texture): \(missing.joined(separator: " "))") }
                let choice = TouchPackChoice(pack: pack.id, style: style.folder)
                guard let skin = TouchPackLibrary.skin(choice, dpad: dpad, in: root),
                      JSONSerialization.isValidJSONObject(skin.pictures),
                      let data = try? JSONSerialization.data(withJSONObject: skin.pictures) else {
                    failures.append("\(pack.title(style)): no skin"); continue
                }
                if !dpad { print("    Horizon gets \(skin.pictures.count) pictures, \(data.count / 1024) KB") }
            }
        }
        try TouchPackLibrary.rename(pack.id, to: "Renamed", in: root)
        if TouchPackLibrary.installed(in: root).first(where: { $0.id == pack.id })?.shortName != "Renamed" {
            failures.append("rename didn't stick")
        }
        try TouchPackLibrary.remove(pack.id, from: root)
    }
    if !TouchPackLibrary.installed(in: root).isEmpty { failures.append("remove left packs behind") }
} catch {
    failures.append(error.localizedDescription)
}

if failures.isEmpty {
    print("\ntouch-pack-check: OK")
} else {
    failures.forEach { print("FAIL", $0) }
    exit(1)
}
