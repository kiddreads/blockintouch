// A Java skin picture: which files are skins, and which parts of one make the player seen from the
// front. Pure numbers; SkinsSheet draws them.

import CoreGraphics
import Foundation

enum SkinFile {
    /// The picture's size from a PNG's header; nil when it isn't a PNG.
    static func pngSize(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data.prefix(24))
        guard bytes.count == 24, Array(bytes[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
              Array(bytes[12..<16]) == Array("IHDR".utf8) else { return nil }
        func number(_ at: Int) -> Int { bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        return (number(16), number(20))
    }

    /// Why Mojang wouldn't take this file as a skin, or nil.
    static func problem(_ data: Data) -> String? {
        guard let size = pngSize(data) else { return "A skin is a PNG picture." }
        guard size.width == 64, size.height == 64 || size.height == 32 else {
            return "A skin is 64×64 pixels (or 64×32 for old ones). This one is \(size.width)×\(size.height)."
        }
        guard data.count <= 1 << 20 else { return "That file is too big to be a skin." }
        return nil
    }

    struct Part: Equatable {
        /// In the skin picture.
        var source: CGRect
        /// On a 16×32 canvas.
        var target: CGRect
        var mirrored = false
    }

    /// The front of the player, body first, then the outer layer.
    static func front(slim: Bool, legacy: Bool) -> [Part] {
        let arm: CGFloat = slim ? 3 : 4
        func part(_ sx: CGFloat, _ sy: CGFloat, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                  mirrored: Bool = false) -> Part {
            Part(source: CGRect(x: sx, y: sy, width: w, height: h), target: CGRect(x: x, y: y, width: w, height: h),
                 mirrored: mirrored)
        }
        var parts = [
            part(8, 8, 4, 0, 8, 8),
            part(20, 20, 4, 8, 8, 12),
            part(44, 20, 4 - arm, 8, arm, 12),
            part(4, 20, 4, 20, 4, 12),
        ]
        if legacy {
            // 64×32 skins have one arm and one leg, mirrored for the other side
            parts += [part(44, 20, 12, 8, arm, 12, mirrored: true), part(4, 20, 8, 20, 4, 12, mirrored: true),
                      part(40, 8, 4, 0, 8, 8)]
        } else {
            parts += [
                part(36, 52, 12, 8, arm, 12),
                part(20, 52, 8, 20, 4, 12),
                part(40, 8, 4, 0, 8, 8),
                part(20, 36, 4, 8, 8, 12),
                part(44, 36, 4 - arm, 8, arm, 12),
                part(52, 52, 12, 8, arm, 12),
                part(4, 36, 4, 20, 4, 12),
                part(4, 52, 8, 20, 4, 12),
            ]
        }
        return parts
    }

    /// The front of a cape in its 64×32 picture (10×16), for any picture scale.
    static func capeFront(width: Int) -> CGRect {
        let unit = CGFloat(max(width, 64)) / 64
        return CGRect(x: unit, y: unit, width: 10 * unit, height: 16 * unit)
    }
}
