// Blockintouch's original artwork, drawn as code: the app icon (SVG source and PNGs) and the
// launcher's bundled pictures. No game textures or logos are used; every shape is defined here.
//
//   swift tools/art/render.swift <repo root>
//
// Writes Design/icon.svg, Design/icon-1024.png, the AppIcon set in
// Sources/Blockintouch/App/Assets.xcassets, and the PNGs in Resources/. Needs only macOS.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Drawing surface (CoreGraphics and SVG share the same calls)

typealias P = CGPoint
func p(_ x: CGFloat, _ y: CGFloat) -> P { P(x: x, y: y) }

struct RGB {
    var r, g, b: CGFloat, a: CGFloat = 1
    init(_ hex: UInt32, _ a: CGFloat = 1) {
        r = CGFloat((hex >> 16) & 0xFF) / 255; g = CGFloat((hex >> 8) & 0xFF) / 255; b = CGFloat(hex & 0xFF) / 255
        self.a = a
    }
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var svg: String { String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255)) }
}

protocol Canvas: AnyObject {
    func gradient(_ from: RGB, _ to: RGB, _ start: P, _ end: P)
    func fill(_ points: [P], _ color: RGB)
    func stroke(_ points: [P], _ color: RGB, width: CGFloat, closed: Bool)
    func ellipse(_ center: P, _ rx: CGFloat, _ ry: CGFloat, fill: RGB?, stroke: RGB?, width: CGFloat)
}

final class CGCanvas: Canvas {
    let ctx: CGContext
    let width: Int, height: Int
    init(_ width: Int, _ height: Int, gray: Bool = false) {
        self.width = width; self.height = height
        let space = gray ? CGColorSpace(name: CGColorSpace.linearGray)! : CGColorSpace(name: CGColorSpace.sRGB)!
        ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1) // top-left origin, like SVG
        ctx.setLineJoin(.round); ctx.setLineCap(.round)
    }
    func gradient(_ from: RGB, _ to: RGB, _ start: P, _ end: P) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [from.cg, to.cg] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    private func path(_ points: [P], closed: Bool) {
        ctx.beginPath(); ctx.addLines(between: points); if closed { ctx.closePath() }
    }
    func fill(_ points: [P], _ color: RGB) { path(points, closed: true); ctx.setFillColor(color.cg); ctx.fillPath() }
    func stroke(_ points: [P], _ color: RGB, width: CGFloat, closed: Bool) {
        path(points, closed: closed); ctx.setStrokeColor(color.cg); ctx.setLineWidth(width); ctx.strokePath()
    }
    func ellipse(_ c: P, _ rx: CGFloat, _ ry: CGFloat, fill: RGB?, stroke: RGB?, width: CGFloat) {
        let r = CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2)
        if let fill { ctx.setFillColor(fill.cg); ctx.fillEllipse(in: r) }
        if let stroke { ctx.setStrokeColor(stroke.cg); ctx.setLineWidth(width); ctx.strokeEllipse(in: r) }
    }
    func image() -> CGImage { ctx.makeImage()! }
    func save(_ url: URL) { savePNG(image(), url) }
}

func savePNG(_ image: CGImage, _ url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("couldn't write \(url.path)") }
}

final class SVGCanvas: Canvas {
    var body = ""
    var defs = ""
    let size: Int
    init(_ size: Int) { self.size = size }
    private func pts(_ points: [P]) -> String { points.map { String(format: "%.1f,%.1f", $0.x, $0.y) }.joined(separator: " ") }
    private func op(_ c: RGB) -> String { c.a < 1 ? String(format: " fill-opacity=\"%.2f\"", c.a) : "" }
    private func sop(_ c: RGB) -> String { c.a < 1 ? String(format: " stroke-opacity=\"%.2f\"", c.a) : "" }
    func gradient(_ from: RGB, _ to: RGB, _ start: P, _ end: P) {
        defs += String(format: "<linearGradient id=\"bg\" gradientUnits=\"userSpaceOnUse\" x1=\"%.0f\" y1=\"%.0f\" x2=\"%.0f\" y2=\"%.0f\">", start.x, start.y, end.x, end.y)
        defs += "<stop offset=\"0\" stop-color=\"\(from.svg)\"/><stop offset=\"1\" stop-color=\"\(to.svg)\"/></linearGradient>"
        body += "<rect width=\"\(size)\" height=\"\(size)\" fill=\"url(#bg)\"/>\n"
    }
    func fill(_ points: [P], _ color: RGB) { body += "<polygon points=\"\(pts(points))\" fill=\"\(color.svg)\"\(op(color))/>\n" }
    func stroke(_ points: [P], _ color: RGB, width: CGFloat, closed: Bool) {
        let tag = closed ? "polygon" : "polyline"
        body += String(format: "<\(tag) points=\"\(pts(points))\" fill=\"none\" stroke=\"\(color.svg)\"\(sop(color)) stroke-width=\"%.1f\" stroke-linejoin=\"round\" stroke-linecap=\"round\"/>\n", width)
    }
    func ellipse(_ c: P, _ rx: CGFloat, _ ry: CGFloat, fill: RGB?, stroke: RGB?, width: CGFloat) {
        var s = String(format: "<ellipse cx=\"%.1f\" cy=\"%.1f\" rx=\"%.1f\" ry=\"%.1f\"", c.x, c.y, rx, ry)
        s += fill.map { " fill=\"\($0.svg)\"\(op($0))" } ?? " fill=\"none\""
        if let stroke { s += String(format: " stroke=\"\(stroke.svg)\"\(sop(stroke)) stroke-width=\"%.1f\"", width) }
        body += s + "/>\n"
    }
    var document: String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(size)\" height=\"\(size)\" viewBox=\"0 0 \(size) \(size)\">\n"
            + "<!-- Blockintouch app icon. Original artwork, generated by tools/art/render.swift. -->\n"
            + "<defs>\(defs)</defs>\n\(body)</svg>\n"
    }
}

// MARK: - The block

struct BlockLook {
    var top: RGB, topLight: RGB, left: RGB, right: RGB, speck: RGB, band: RGB?, bandDark: RGB?, outline: RGB
    var topPattern: [(Int, Int)] = [(1, 1), (4, 2), (2, 4), (5, 5), (3, 0)]

    static let grass = BlockLook(top: RGB(0x62D84E), topLight: RGB(0x8BEB6A), left: RGB(0x9A6232), right: RGB(0x7A4A24),
                                 speck: RGB(0x5E3A1B), band: RGB(0x56C743), bandDark: RGB(0x45A836), outline: RGB(0x1C1838))
    static let stone = BlockLook(top: RGB(0x8E93A3), topLight: RGB(0xB3B8C6), left: RGB(0x6C7182), right: RGB(0x555A6B),
                                 speck: RGB(0x3E4252), band: nil, bandDark: nil, outline: RGB(0x1C1838))
    static let world = BlockLook(top: RGB(0x3FA9F5), topLight: RGB(0x6FD36A), left: RGB(0x9A6232), right: RGB(0x7A4A24),
                                 speck: RGB(0x5E3A1B), band: RGB(0x56C743), bandDark: RGB(0x45A836), outline: RGB(0x1C1838),
                                 topPattern: [(1, 1), (2, 1), (1, 2), (2, 2), (4, 3), (4, 4), (5, 4), (3, 4), (2, 5)])
}

/// An isometric block. `top` is the y of its top corner, `w` half its width, `s` its side height.
func drawBlock(_ c: Canvas, cx: CGFloat, top: CGFloat, w: CGFloat, s: CGFloat, look: BlockLook, outline: CGFloat) {
    let h = w * 0.56
    let T = p(cx, top), L = p(cx - w, top + h), R = p(cx + w, top + h), C = p(cx, top + 2 * h)
    let BL = p(cx - w, top + h + s), BR = p(cx + w, top + h + s), B = p(cx, top + 2 * h + s)
    let hull = [T, R, BR, B, BL, L]

    // Outline first, fat and round-jointed, so the block reads as one chunky rounded shape.
    if outline > 0 { c.stroke(hull, look.outline, width: outline, closed: true); c.fill(hull, look.outline) }

    c.fill([T, R, C, L], look.top)
    c.fill([L, C, B, BL], look.left)
    c.fill([C, R, BR, B], look.right)

    let n = 6
    func lerp(_ a: P, _ b: P, _ t: CGFloat) -> P { p(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t) }
    func cell(_ origin: P, _ u: P, _ v: P, _ i: Int, _ j: Int) -> [P] {
        func at(_ a: CGFloat, _ b: CGFloat) -> P { p(origin.x + u.x * a + v.x * b, origin.y + u.y * a + v.y * b) }
        let a = CGFloat(i), b = CGFloat(j)
        return [at(a, b), at(a + 1, b), at(a + 1, b + 1), at(a, b + 1)]
    }
    // Top: a few lighter pixels, on a 6×6 grid laid along the face.
    let tu = p((T.x - L.x) / CGFloat(n), (T.y - L.y) / CGFloat(n)), tv = p((C.x - L.x) / CGFloat(n), (C.y - L.y) / CGFloat(n))
    for (i, j) in look.topPattern { c.fill(cell(L, tu, tv, i, j), look.topLight) }

    // Sides: soil specks on a 6×6 grid.
    let lu = p((C.x - L.x) / CGFloat(n), (C.y - L.y) / CGFloat(n)), sv = p(0, s / CGFloat(n))
    let ru = p((R.x - C.x) / CGFloat(n), (R.y - C.y) / CGFloat(n))
    for (i, j) in [(1, 3), (4, 4), (2, 5), (0, 4)] { c.fill(cell(L, lu, sv, i, j), look.speck) }
    for (i, j) in [(1, 4), (4, 3), (3, 5), (5, 5)] { c.fill(cell(C, ru, sv, i, j), look.speck) }

    // Grass hanging over the sides, with a stepped pixel edge.
    if let band = look.band, let bandDark = look.bandDark {
        let depths: [CGFloat] = [1.6, 1, 2, 1.2, 1.8, 1].map { $0 * s / CGFloat(n) }
        func drip(_ a: P, _ b: P, _ color: RGB, _ flip: Bool) {
            var pts = [a, b]
            for k in stride(from: n - 1, through: 0, by: -1) {
                let d = depths[flip ? n - 1 - k : k]
                let p1 = lerp(a, b, CGFloat(k + 1) / CGFloat(n)), p0 = lerp(a, b, CGFloat(k) / CGFloat(n))
                pts.append(p(p1.x, p1.y + d)); pts.append(p(p0.x, p0.y + d))
            }
            c.fill(pts, color)
        }
        drip(L, C, band, false)
        drip(C, R, bandDark, true)
    }

    // Soft inner edges, then the outline again on top so corners stay round.
    if outline > 0 {
        let edge = RGB(0x000000, 0.18)
        c.stroke([L, C, R], edge, width: outline * 0.32, closed: false)
        c.stroke([C, B], edge, width: outline * 0.32, closed: false)
        c.stroke(hull, look.outline, width: outline * 0.6, closed: true)
    }
}

// MARK: - The icon

enum IconVariant { case light, dark, tinted }

func drawIcon(_ c: Canvas, size: CGFloat, variant: IconVariant) {
    let k = size / 1024
    switch variant {
    case .light: c.gradient(RGB(0x3CC8F4), RGB(0x5A33E8), p(0, 0), p(size, size))
    case .dark: c.gradient(RGB(0x1B2140), RGB(0x07080F), p(0, 0), p(size, size))
    case .tinted: c.gradient(RGB(0x000000), RGB(0x000000), p(0, 0), p(size, size))
    }
    // A soft shadow under the block.
    c.ellipse(p(512 * k, 870 * k), 300 * k, 70 * k, fill: RGB(0x0B0820, variant == .light ? 0.28 : 0.5), stroke: nil, width: 0)

    let look: BlockLook = variant == .tinted
        ? BlockLook(top: RGB(0xF2F2F2), topLight: RGB(0xFFFFFF), left: RGB(0x9A9A9A), right: RGB(0x707070), speck: RGB(0x505050),
                    band: RGB(0xD8D8D8), bandDark: RGB(0xBDBDBD), outline: RGB(0x000000))
        : .grass
    let w = 300 * k, top = 180 * k, s = 320 * k
    drawBlock(c, cx: 512 * k, top: top, w: w, s: s, look: look, outline: 44 * k)

    // The touch: a fingertip dot with two ripples, flattened onto the top face.
    let h = w * 0.56
    let centre = p(512 * k, top + h)
    let ring = RGB(0xFFFFFF, 0.95), faint = RGB(0xFFFFFF, 0.6)
    c.ellipse(centre, 200 * k, 200 * k * 0.56, fill: nil, stroke: faint, width: 22 * k)
    c.ellipse(centre, 124 * k, 124 * k * 0.56, fill: nil, stroke: ring, width: 26 * k)
    c.ellipse(p(centre.x, centre.y + 6 * k), 54 * k, 54 * k * 0.56, fill: RGB(0x1C1838, 0.35), stroke: nil, width: 0)
    c.ellipse(centre, 52 * k, 52 * k * 0.56, fill: RGB(0xFFFFFF), stroke: nil, width: 0)
}

// MARK: - Scenery for backgrounds and key art

/// A small isometric island of blocks, drawn back to front.
func drawIsland(_ c: Canvas, origin: P, w: CGFloat, cells: [(Int, Int, Int, BlockLook)], outline: CGFloat) {
    let h = w * 0.56, s = w * 1.06
    for (i, j, z, look) in cells.sorted(by: { ($0.0 + $0.1, $0.2) < ($1.0 + $1.1, $1.2) }) {
        let cx = origin.x + CGFloat(i - j) * w
        let top = origin.y + CGFloat(i + j) * h - CGFloat(z) * s
        drawBlock(c, cx: cx, top: top, w: w, s: s, look: look, outline: outline)
    }
}

func scenery(_ width: Int, _ height: Int, from: UInt32, to: UInt32, island: [(Int, Int, Int, BlockLook)],
             at origin: (CGFloat, CGFloat), block: CGFloat, floaters: [(CGFloat, CGFloat, CGFloat, BlockLook)]) -> CGCanvas {
    let c = CGCanvas(width, height)
    let W = CGFloat(width), H = CGFloat(height)
    c.gradient(RGB(from), RGB(to), p(0, 0), p(W, H))
    // Faint big diamonds for depth.
    for (x, y, r) in [(0.18, 0.3, 0.5), (0.85, 0.8, 0.42), (0.5, 1.05, 0.6)] as [(CGFloat, CGFloat, CGFloat)] {
        let R = r * H
        c.fill([p(x * W, y * H - R * 0.56), p(x * W + R, y * H), p(x * W, y * H + R * 0.56), p(x * W - R, y * H)], RGB(0xFFFFFF, 0.06))
    }
    for (x, y, size, look) in floaters {
        drawBlock(c, cx: x * W, top: y * H, w: size * H, s: size * H * 1.06, look: look, outline: size * H * 0.12)
    }
    drawIsland(c, origin: p(origin.0 * W, origin.1 * H), w: block * H, cells: island, outline: block * H * 0.1)
    return c
}

func grid(_ n: Int, _ look: BlockLook) -> [(Int, Int, Int, BlockLook)] {
    (0..<n).flatMap { i in (0..<n).map { j in (i, j, 0, look) } }
}

// MARK: - Pixel glyphs (white, used as templates)

func glyph(_ rows: [String], scale: Int = 1) -> CGCanvas {
    let h = rows.count, w = rows[0].count
    let c = CGCanvas(w * scale, h * scale)
    for (y, row) in rows.enumerated() {
        for (x, ch) in row.enumerated() where ch == "#" {
            let X = CGFloat(x * scale), Y = CGFloat(y * scale), S = CGFloat(scale)
            c.fill([p(X, Y), p(X + S, Y), p(X + S, Y + S), p(X, Y + S)], RGB(0xFFFFFF))
        }
    }
    return c
}

// MARK: - Main

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let design = root.appendingPathComponent("Design")
let icons = root.appendingPathComponent("Sources/Blockintouch/App/Assets.xcassets/AppIcon.appiconset")
let res = root.appendingPathComponent("Resources")

let svg = SVGCanvas(1024)
drawIcon(svg, size: 1024, variant: .light)
try! FileManager.default.createDirectory(at: design, withIntermediateDirectories: true)
try! svg.document.write(to: design.appendingPathComponent("icon.svg"), atomically: true, encoding: .utf8)

for (variant, name) in [(IconVariant.light, "icon-1024.png"), (.dark, "icon-dark-1024.png"), (.tinted, "icon-tinted-1024.png")] {
    let c = CGCanvas(1024, 1024)
    drawIcon(c, size: 1024, variant: variant)
    var image = c.image()
    if variant == .tinted { // iOS tints a grayscale icon
        let g = CGCanvas(1024, 1024, gray: true)
        g.ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
        image = g.image()
    }
    savePNG(image, icons.appendingPathComponent(name))
    if variant == .light { savePNG(image, design.appendingPathComponent("icon-1024.png")) }
}

// Block glyphs.
for (look, name, ripple) in [(BlockLook.grass, "block-grass.png", false), (.world, "block-world.png", false),
                             (.stone, "block-stone.png", false), (.grass, "block-touch.png", true)] {
    let c = CGCanvas(256, 256)
    drawBlock(c, cx: 128, top: 22, w: 104, s: 106, look: look, outline: 16)
    if ripple {
        let centre = p(128, 22 + 104 * 0.56)
        c.ellipse(centre, 44, 44 * 0.56, fill: nil, stroke: RGB(0xFFFFFF, 0.95), width: 9)
        c.ellipse(centre, 17, 17 * 0.56, fill: RGB(0xFFFFFF), stroke: nil, width: 0)
    }
    c.save(res.appendingPathComponent(name))
}

// Key art and backgrounds (small; the launcher scales them to fill).
let g = BlockLook.grass, st = BlockLook.stone, wd = BlockLook.world
scenery(1200, 600, from: 0x5ED0FF, to: 0x2F5BE0,
        island: grid(3, g) + [(0, 0, 1, g), (1, 0, 1, st), (0, 1, 1, g), (0, 0, 2, g)],
        at: (0.7, 0.3), block: 0.12,
        floaters: [(0.2, 0.18, 0.06, g), (0.36, 0.6, 0.04, st), (0.93, 0.12, 0.035, g)])
    .save(res.appendingPathComponent("art-java.png"))
scenery(1200, 600, from: 0xFF9F5A, to: 0x8A2BE2,
        island: grid(3, st) + [(0, 0, 1, st), (1, 0, 1, g), (0, 1, 1, st), (0, 0, 2, g)],
        at: (0.7, 0.3), block: 0.12,
        floaters: [(0.22, 0.2, 0.06, st), (0.4, 0.62, 0.04, g), (0.92, 0.1, 0.035, st)])
    .save(res.appendingPathComponent("art-bedrock.png"))
scenery(960, 540, from: 0x4338CA, to: 0x111433, island: grid(2, g) + [(0, 0, 1, g)], at: (0.74, 0.42), block: 0.1,
        floaters: [(0.16, 0.22, 0.05, st), (0.3, 0.7, 0.035, g)])
    .save(res.appendingPathComponent("bg-default.png"))
scenery(960, 540, from: 0x14B8A6, to: 0x0E3A5C, island: grid(3, wd), at: (0.72, 0.34), block: 0.1,
        floaters: [(0.18, 0.25, 0.05, wd)])
    .save(res.appendingPathComponent("bg-worlds.png"))
scenery(960, 540, from: 0xC026D3, to: 0x3B0764, island: grid(2, st) + [(0, 0, 1, g), (1, 1, 1, st)], at: (0.72, 0.4), block: 0.1,
        floaters: [(0.2, 0.2, 0.05, g), (0.34, 0.66, 0.035, st)])
    .save(res.appendingPathComponent("bg-mods.png"))

// Pixel glyphs.
glyph(["....#....", "...###...", "..#####..", "..#####..", "..#####..", ".#######.", "#########", ".........", "...###..."])
    .save(res.appendingPathComponent("glyph-bell.png"))
glyph([".#######.", "#########", ".........", ".#######.", ".#.#.#.#.", ".#.#.#.#.", ".#.#.#.#.", ".#.#.#.#.", "..#####.."])
    .save(res.appendingPathComponent("glyph-trash.png"))
glyph(["......##", ".....###", "....###.", "...###..", "..###...", ".###....", "##......", "#......."])
    .save(res.appendingPathComponent("glyph-pencil.png"))
glyph(["...####...", ".########.", "##.##.####", "##########", "#.###.####", "##########", "####...###", "###.....##", ".##.....#.", "...####..."], scale: 2)
    .save(res.appendingPathComponent("glyph-palette.png"))

// The asset catalog.
let catalog = root.appendingPathComponent("Sources/Blockintouch/App/Assets.xcassets")
let info = #"{ "info" : { "author" : "xcode", "version" : 1 } }"#
try! (info + "\n").write(to: catalog.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
let iconContents = """
{
  "images" : [
    { "filename" : "icon-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ],
      "filename" : "icon-dark-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "tinted" } ],
      "filename" : "icon-tinted-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}

"""
try! iconContents.write(to: icons.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("done")
