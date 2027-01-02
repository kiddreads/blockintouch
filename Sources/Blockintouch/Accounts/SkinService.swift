// The skin and capes of the signed-in player, through Mojang's official profile endpoints with the
// account's own Minecraft token. Requests carry that token: they are never logged, and the answers
// aren't either.

import Foundation

struct PlayerTextures: Equatable, Sendable {
    struct Skin: Equatable, Sendable {
        var url: URL
        var slim: Bool
        var active: Bool
    }
    struct Cape: Equatable, Identifiable, Sendable {
        var id: String
        var name: String
        var url: URL
        var active: Bool
    }

    var skins: [Skin] = []
    var capes: [Cape] = []

    var skin: Skin? { skins.first(where: \.active) ?? skins.first }
    var cape: Cape? { capes.first(where: \.active) }
}

enum SkinService {
    private static let base = "https://api.minecraftservices.com/minecraft/profile"
    private static let session = URLSession(configuration: .ephemeral)

    struct Refused: LocalizedError {
        var status: Int
        var errorDescription: String? {
            switch status {
            case 401: "Mojang didn’t accept the sign-in. Sign in again in Accounts."
            case 403, 404: "This account has no Java profile to change."
            case 429: "Mojang asks to slow down. Wait a minute, then try again."
            case 400: "Mojang didn’t accept that. Check the picture and try again."
            default: "Mojang’s skin service didn’t work (HTTP \(status)). Try again."
            }
        }
    }

    // MARK: Requests

    private static func request(_ path: String, _ method: String, token: String) -> URLRequest {
        var request = URLRequest(url: URL(string: base + path)!, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("Blockintouch", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func profileRequest(token: String) -> URLRequest { request("", "GET", token: token) }

    static func uploadRequest(_ png: Data, slim: Bool, token: String, boundary: String) -> URLRequest {
        var request = request("/skins", "POST", token: token)
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        var body = Data()
        func text(_ value: String) { body.append(Data(value.utf8)) }
        text("--\(boundary)\r\nContent-Disposition: form-data; name=\"variant\"\r\n\r\n\(slim ? "slim" : "classic")\r\n")
        text("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"skin.png\"\r\n"
             + "Content-Type: image/png\r\n\r\n")
        body.append(png)
        text("\r\n--\(boundary)--\r\n")
        request.httpBody = body
        return request
    }

    /// Back to the default skin.
    static func resetRequest(token: String) -> URLRequest { request("/skins/active", "DELETE", token: token) }

    /// Nil takes the cape off.
    static func capeRequest(_ id: String?, token: String) -> URLRequest {
        var request = request("/capes/active", id == nil ? "DELETE" : "PUT", token: token)
        if let id {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["capeId": id])
        }
        return request
    }

    // MARK: Answers

    static func textures(from data: Data) throws -> PlayerTextures {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["id"] is String else {
            throw BlockintouchError.message("Mojang sent an unexpected answer.")
        }
        var textures = PlayerTextures()
        for entry in json["skins"] as? [[String: Any]] ?? [] {
            guard let url = secure(entry["url"]) else { continue }
            textures.skins.append(.init(url: url, slim: (entry["variant"] as? String)?.uppercased() == "SLIM",
                                        active: entry["state"] as? String == "ACTIVE"))
        }
        for entry in json["capes"] as? [[String: Any]] ?? [] {
            guard let id = entry["id"] as? String, let url = secure(entry["url"]) else { continue }
            textures.capes.append(.init(id: id, name: entry["alias"] as? String ?? "Cape", url: url,
                                        active: entry["state"] as? String == "ACTIVE"))
        }
        return textures
    }

    /// Mojang writes http addresses and serves the same over https.
    static func secure(_ value: Any?) -> URL? {
        guard var address = value as? String else { return nil }
        if address.hasPrefix("http://") { address = "https://" + address.dropFirst("http://".count) }
        guard let url = URL(string: address), url.scheme == "https" else { return nil }
        return url
    }

    @discardableResult
    static func send(_ request: URLRequest) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code != .cancelled {
            throw BlockintouchError.message("Mojang couldn’t be reached. Check your connection and try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Refused(status: status) }
        return data
    }

    /// A texture picture; these are public and need no token.
    static func picture(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 2 << 20 else {
            throw BlockintouchError.message("A texture couldn’t be loaded.")
        }
        return data
    }
}
