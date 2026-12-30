// The account as the web client sees it: a name, a UUID and skin pixels. Tokens stay in Swift.

#if canImport(UIKit)
import UIKit

struct WebIdentity {
    var name: String?
    var uuid: String?
    /// 64×64 pixels, four bytes each in the client's order (alpha, blue, green, red).
    var skin: Data?
    var slim = false

    /// The account's name and UUID, with the skin Mojang shows for it (kept for offline starts).
    static func of(_ account: MinecraftAccount?) async -> WebIdentity {
        guard let account else { return WebIdentity() }
        var identity = WebIdentity(name: account.name, uuid: account.uuid)
        guard !account.isOffline else { return identity }
        let cache = JSONStore.url("web-skin-\(account.uuid).json")
        var address = account.skinURL
        var slim = false
        // the public profile says which arm width the skin is for; no sign-in is sent
        if let url = URL(string: "https://sessionserver.mojang.com/session/minecraft/profile/" + account.uuid),
           let data = await fetch(url, limit: 64 << 10),
           let profile = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let encoded = (profile["properties"] as? [[String: Any]])?.first(where: { $0["name"] as? String == "textures" })?["value"] as? String,
           let decoded = Data(base64Encoded: encoded),
           let textures = ((try? JSONSerialization.jsonObject(with: decoded)) as? [String: Any])?["textures"] as? [String: Any],
           let found = textures["SKIN"] as? [String: Any] {
            address = found["url"] as? String ?? address
            slim = (found["metadata"] as? [String: Any])?["model"] as? String == "slim"
        }
        if let address, let url = textureURL(address), let png = await fetch(url, limit: 128 << 10),
           let pixels = pixels(png: png) {
            identity.skin = pixels
            identity.slim = slim
            try? JSONEncoder().encode(Saved(skin: pixels, slim: slim)).write(to: cache, options: .atomic)
        } else if let data = try? Data(contentsOf: cache), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            identity.skin = saved.skin
            identity.slim = saved.slim
        }
        return identity
    }

    private struct Saved: Codable {
        var skin: Data
        var slim: Bool
    }

    private static func textureURL(_ address: String) -> URL? {
        let secure = address.hasPrefix("http://") ? "https://" + address.dropFirst(7) : address
        guard secure.hasPrefix("https://textures.minecraft.net/") else { return nil }
        return URL(string: secure)
    }

    private static func fetch(_ url: URL, limit: Int) async -> Data? {
        let request = URLRequest(url: url, timeoutInterval: 6)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= limit else { return nil }
        return data
    }

    /// A skin PNG (64×64, or the older 64×32) as the client's 64×64 pixels.
    static func pixels(png: Data) -> Data? {
        guard let image = UIImage(data: png)?.cgImage, image.width == 64, image.height == 64 || image.height == 32 else { return nil }
        let height = image.height
        var rgba = [UInt8](repeating: 0, count: 64 * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 64, height: height, bitsPerComponent: 8, bytesPerRow: 256,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: height))
            return true
        }
        guard drawn else { return nil }
        var out = [UInt8](repeating: 0, count: 64 * 64 * 4)
        func copy(_ sx: Int, _ sy: Int, _ dx: Int, _ dy: Int, _ width: Int, _ rows: Int, mirrored: Bool) {
            for y in 0..<rows {
                for x in 0..<width {
                    let from = ((sy + y) * 64 + sx + x) * 4
                    let to = ((dy + y) * 64 + dx + (mirrored ? width - 1 - x : x)) * 4
                    let alpha = Int(rgba[from + 3])
                    let plain = { (value: UInt8) in alpha == 0 ? 0 : UInt8(min(Int(value) * 255 / alpha, 255)) }
                    out[to] = UInt8(alpha)
                    out[to + 1] = plain(rgba[from + 2])
                    out[to + 2] = plain(rgba[from + 1])
                    out[to + 3] = plain(rgba[from])
                }
            }
        }
        copy(0, 0, 0, 0, 64, height, mirrored: false)
        if height == 32 {
            // the old layout has one arm and one leg: the other side is their mirror
            for (dx, dy, sx, sy, width, rows) in [
                (20, 48, 4, 16, 4, 4), (24, 48, 8, 16, 4, 4), (16, 52, 8, 20, 4, 12), (20, 52, 4, 20, 4, 12),
                (24, 52, 0, 20, 4, 12), (28, 52, 12, 20, 4, 12), (36, 48, 44, 16, 4, 4), (40, 48, 48, 16, 4, 4),
                (32, 52, 48, 20, 4, 12), (36, 52, 44, 20, 4, 12), (40, 52, 40, 20, 4, 12), (44, 52, 52, 20, 4, 12),
            ] {
                copy(sx, sy, dx, dy, width, rows, mirrored: true)
            }
        }
        return Data(out)
    }
}
#endif
