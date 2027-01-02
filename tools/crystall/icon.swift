// Draws Geode's icon: a split stone with crystals inside. Original artwork; Crystall's own icon
// and logo aren't used (its FORKS.md).
//
//   swift tools/crystall/icon.swift tools/crystall/GeodeIcon.png

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let side: CGFloat = 512
let context = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
func ring(_ radius: CGFloat, _ bumps: [CGFloat]) -> [CGPoint] {
    bumps.enumerated().map { index, bump in
        let angle = CGFloat(index) / CGFloat(bumps.count) * 2 * .pi + 0.2
        return CGPoint(x: side / 2 + cos(angle) * radius * bump, y: side / 2 + sin(angle) * radius * bump * 0.94)
    }
}
func fill(_ points: [CGPoint], _ hex: UInt32) {
    context.addLines(between: points)
    context.closePath()
    context.setFillColor(color(hex))
    context.fillPath()
}

let bumps: [CGFloat] = [1, 0.94, 1.02, 0.96, 1, 0.93, 1.01, 0.95, 1.02, 0.97, 1, 0.94]
fill(ring(236, bumps), 0x3A4048)
fill(ring(214, bumps), 0x59616B)
fill(ring(190, bumps), 0xE6DCEB)
fill(ring(172, bumps), 0x3B1E63)

// Crystals point at the middle: a light and a dark face each.
let hues: [(UInt32, UInt32)] = [(0xB78BF0, 0x8456CF), (0x8FD6E8, 0x4E9FC4), (0xD3B3F7, 0x9B6FDE)]
for index in 0..<12 {
    let angle = CGFloat(index) / 12 * 2 * .pi + 0.1
    let long: CGFloat = index % 2 == 0 ? 42 : 78
    func at(_ radius: CGFloat, _ turn: CGFloat) -> CGPoint {
        CGPoint(x: side / 2 + cos(angle + turn) * radius, y: side / 2 + sin(angle + turn) * radius * 0.94)
    }
    let hue = hues[index % 3]
    fill([at(168, -0.25), at(118, -0.24), at(long, 0), at(168, 0)], hue.0)
    fill([at(168, 0.25), at(118, 0.24), at(long, 0), at(168, 0)], hue.1)
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let file = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(file, context.makeImage()!, nil)
guard CGImageDestinationFinalize(file) else { fatalError("couldn't write \(output.path)") }
