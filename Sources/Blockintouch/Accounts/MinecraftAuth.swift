// Microsoft device code -> Xbox user token -> XSTS -> Minecraft services, ported from
// Blockintosh's scripts/launcher_java_auth.py. Requests and responses carry secrets: never log them.

import Foundation

enum MinecraftAuth {
    static let defaultClient = "00000000402b5328"
    private static let scope = "service::user.auth.xboxlive.com::MBI_SSL"
    private static let connectURL = "https://login.live.com/oauth20_connect.srf"
    private static let tokenURL = "https://login.live.com/oauth20_token.srf"
    private static let userAuthURL = "https://user.auth.xboxlive.com/user/authenticate"
    private static let xstsURL = "https://xsts.auth.xboxlive.com/xsts/authorize"
    private static let services = "https://api.minecraftservices.com"
    private static let hosts = ["login.live.com", "user.auth.xboxlive.com",
                                "xsts.auth.xboxlive.com", "api.minecraftservices.com"]
    private static let limit = 1024 * 1024

    /// XSTS refusals (XErr) the player can act on.
    private static let xstsErrors: [Int: String] = [
        2148916233: "This Microsoft account has no Xbox profile yet. Sign in once at xbox.com to create one, then try again.",
        2148916235: "Xbox Live is not available in this account's country or region.",
        2148916236: "This account needs adult verification on xbox.com before it can play.",
        2148916237: "This account needs adult verification on xbox.com before it can play.",
        2148916238: "This is a child account. An adult must add it to a Microsoft family group before it can play.",
    ]

    struct Unreachable: LocalizedError {
        /// Why the transport failed, to tell "no network" from other failures.
        var code: URLError.Code? = nil
        var errorDescription: String? { "Microsoft sign-in could not be reached. Check your connection and try again." }
    }

    private struct HTTPFailure: LocalizedError {
        var status: Int
        var payload: [String: Any]
        var errorDescription: String? { "Sign-in failed (HTTP \(status)). Try again." }
    }

    struct Device {
        var deviceCode: String
        var userCode: String
        var url: URL
        var expires: Date
        var interval: Int
    }

    struct Tokens {
        var refresh: String
        var access: String
    }

    struct Session {
        var token: String
        var xuid: String?
        var gamertag: String?
    }

    struct Profile {
        var id: String      // 32 hex digits, no dashes
        var name: String
        var skin: String?
    }

    // MARK: - Requests

    private enum Body {
        case none
        case form([String: String])
        case json([String: Any])
    }

    private static let session = URLSession(configuration: .ephemeral)

    private static func request(_ address: String, body: Body = .none,
                                headers: [String: String] = [:]) async throws -> [String: Any] {
        guard let url = URL(string: address), url.scheme == "https", hosts.contains(url.host ?? "") else {
            throw BlockintouchError.message("Blockintouch does not sign in through that address.")
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Blockintouch", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var isForm = false
        switch body {
        case .none:
            break
        case .form(let fields):
            isForm = true
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            let encoded = fields.map { key, value in
                "\(key.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")="
                    + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
            }.joined(separator: "&")
            request.httpMethod = "POST"
            request.httpBody = Data(encoded.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        case .json(let object):
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: object)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw Unreachable(code: (error as? URLError)?.code)
        }
        guard data.count <= limit, let status = (response as? HTTPURLResponse)?.statusCode else {
            throw BlockintouchError.message("Microsoft sign-in returned an unexpected response.")
        }
        let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if status >= 400 && !(isForm && payload["error"] != nil) {
            throw HTTPFailure(status: status, payload: payload)
        }
        return payload
    }

    private static func text(_ value: Any?, limit: Int = 32767) -> String? {
        guard let value = value as? String, !value.isEmpty, value.count <= limit, !value.contains("\0") else { return nil }
        return value
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        return (value as? String).flatMap { Int($0) }
    }

    // MARK: - Microsoft device code

    static func deviceCode(client: String) async throws -> Device {
        let payload = try await request(connectURL, body: .form(
            ["client_id": client, "scope": scope, "response_type": "device_code"]))
        let address = text(payload["verification_uri"]) ?? "https://www.microsoft.com/link"
        let allowed = ["microsoft.com", "www.microsoft.com", "login.live.com", "account.live.com"]
        let expires = integer(payload["expires_in"]) ?? 900
        let interval = max(1, integer(payload["interval"]) ?? 5)
        guard let device = text(payload["device_code"]),
              let code = text(payload["user_code"]),
              code.range(of: "^[A-Za-z0-9-]{4,32}$", options: .regularExpression) != nil,
              let url = URL(string: address), url.scheme == "https", allowed.contains(url.host ?? ""),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              (1...3600).contains(expires), interval <= 60
        else { throw BlockintouchError.message("Microsoft did not provide a valid sign-in code. Try again.") }
        return Device(deviceCode: device, userCode: code, url: url,
                      expires: Date().addingTimeInterval(Double(expires)), interval: interval)
    }

    /// Waits for the player to enter the code. Throws CancellationError when the task is cancelled.
    static func poll(_ device: Device, client: String) async throws -> Tokens {
        var interval = device.interval
        while Date() < device.expires {
            try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            if Date() >= device.expires { break }
            let response: [String: Any]
            do {
                response = try await request(tokenURL, body: .form(
                    ["client_id": client, "grant_type": "device_code", "device_code": device.deviceCode]))
            } catch is Unreachable {
                continue  // iPadOS drops connections while the player is over in Safari.
            } catch let failure as HTTPFailure where failure.status == 429 || failure.status >= 500 {
                interval += 5
                continue
            }
            switch response["error"] as? String {
            case nil:
                guard let access = text(response["access_token"]), let refresh = text(response["refresh_token"]) else {
                    throw BlockintouchError.message("Microsoft sign-in returned an unexpected response.")
                }
                return Tokens(refresh: refresh, access: access)
            case "authorization_pending":
                continue
            case "slow_down":
                interval += 5
            case "authorization_declined", "access_denied":
                throw BlockintouchError.message("Microsoft sign-in was declined. Start again when ready.")
            default:
                throw BlockintouchError.message("Microsoft sign-in expired or was rejected. Start again.")
            }
        }
        throw BlockintouchError.message("The sign-in code expired. Start again for a new code.")
    }

    static func refresh(_ refreshToken: String, client: String) async throws -> Tokens {
        let payload = try await request(tokenURL, body: .form(
            ["client_id": client, "scope": scope, "grant_type": "refresh_token", "refresh_token": refreshToken]))
        let error = payload["error"] as? String
        if let error, ["invalid_grant", "interaction_required", "consent_required"].contains(error) {
            throw BlockintouchError.message("Microsoft ended this sign-in. Sign in again in Accounts.")
        }
        guard error == nil, let access = text(payload["access_token"]), let refresh = text(payload["refresh_token"]) else {
            throw BlockintouchError.message("Microsoft could not renew the sign-in. Try again.")
        }
        return Tokens(refresh: refresh, access: access)
    }

    // MARK: - Xbox and Minecraft services

    private static func xboxUserToken(_ access: String) async throws -> String {
        let refused = BlockintouchError.message("Xbox Live did not accept this Microsoft account. Try again.")
        do {
            let payload = try await request(userAuthURL, body: .json([
                "Properties": ["AuthMethod": "RPS", "SiteName": "user.auth.xboxlive.com", "RpsTicket": "t=" + access],
                "RelyingParty": "http://auth.xboxlive.com", "TokenType": "JWT",
            ]), headers: ["x-xbl-contract-version": "1"])
            guard let token = text(payload["Token"]) else { throw refused }
            return token
        } catch is HTTPFailure {
            throw refused
        }
    }

    private static func xsts(_ userToken: String, relyingParty: String) async throws -> (token: String, claims: [String: Any]) {
        let payload: [String: Any]
        do {
            payload = try await request(xstsURL, body: .json([
                "Properties": ["SandboxId": "RETAIL", "UserTokens": [userToken]],
                "RelyingParty": relyingParty, "TokenType": "JWT",
            ]), headers: ["x-xbl-contract-version": "1"])
        } catch let failure as HTTPFailure {
            let code = integer(failure.payload["XErr"])
            throw BlockintouchError.message(code.flatMap { xstsErrors[$0] }
                ?? "Xbox Live refused this account (\(code ?? failure.status)).")
        }
        let claims = ((payload["DisplayClaims"] as? [String: Any])?["xui"] as? [[String: Any]])?.first ?? [:]
        guard let token = text(payload["Token"]), text(claims["uhs"], limit: 64) != nil else {
            throw BlockintouchError.message("Xbox Live returned an unexpected response.")
        }
        return (token, claims)
    }

    private static func minecraftToken(_ xstsToken: String, uhs: String) async throws -> String {
        let payload: [String: Any]
        do {
            payload = try await request(services + "/authentication/login_with_xbox", body: .json(
                ["identityToken": "XBL3.0 x=\(uhs);\(xstsToken)", "ensureLegacyEnabled": true]))
        } catch let failure as HTTPFailure {
            switch failure.status {
            case 403: throw BlockintouchError.message("Minecraft services refused this sign-in (HTTP 403). Blockintouch may need an update.")
            case 429: throw BlockintouchError.message("Minecraft services are limiting sign-ins. Wait a minute and try again.")
            default: throw BlockintouchError.message("Minecraft services could not be reached (HTTP \(failure.status)).")
            }
        }
        guard let token = text(payload["access_token"]) else {
            throw BlockintouchError.message("Minecraft services returned an unexpected response.")
        }
        return token
    }

    /// Microsoft access token -> Minecraft token, XUID and gamertag.
    static func chain(_ access: String) async throws -> Session {
        let user = try await xboxUserToken(access)
        let (token, claims) = try await xsts(user, relyingParty: "rp://api.minecraftservices.com/")
        let xbox = (try? await xsts(user, relyingParty: "http://xboxlive.com"))?.claims ?? [:]
        let minecraft = try await minecraftToken(token, uhs: text(claims["uhs"], limit: 64) ?? "")
        let xuid = text(xbox["xid"], limit: 20).flatMap { $0.allSatisfy(\.isNumber) ? $0 : nil }
        return Session(token: minecraft, xuid: xuid, gamertag: text(xbox["gtg"], limit: 64))
    }

    private static func entitled(_ token: String) async throws -> Bool {
        do {
            let payload = try await request(services + "/entitlements/mcstore",
                                            headers: ["Authorization": "Bearer " + token])
            let items = payload["items"] as? [[String: Any]] ?? []
            return items.contains { ["product_minecraft", "game_minecraft"].contains($0["name"] as? String ?? "") }
        } catch is HTTPFailure {
            return false
        }
    }

    /// The Java profile. Throws when the account has none, saying whether it owns the game.
    static func profile(_ token: String) async throws -> Profile {
        let payload: [String: Any]
        do {
            payload = try await request(services + "/minecraft/profile", headers: ["Authorization": "Bearer " + token])
        } catch let failure as HTTPFailure {
            guard failure.status == 404 else {
                throw BlockintouchError.message("Minecraft services could not load the Java profile (HTTP \(failure.status)).")
            }
            if try await entitled(token) {
                throw BlockintouchError.message("This account owns Java Edition but has no profile name yet. Choose one at minecraft.net, then sign in again.")
            }
            throw BlockintouchError.message("This Microsoft account does not own Minecraft: Java Edition.")
        }
        guard let name = text(payload["name"], limit: 16),
              name.range(of: "^[A-Za-z0-9_]{1,16}$", options: .regularExpression) != nil,
              let id = text(payload["id"], limit: 32),
              id.range(of: "^[0-9a-fA-F]{32}$", options: .regularExpression) != nil
        else { throw BlockintouchError.message("Minecraft services returned an unexpected Java profile.") }
        let skins = payload["skins"] as? [[String: Any]] ?? []
        var skin = skins.first { $0["state"] as? String == "ACTIVE" }?["url"] as? String
        // Mojang hands out http:// texture addresses, which App Transport Security blocks.
        if let url = skin, url.hasPrefix("http://textures.minecraft.net/") { skin = "https" + url.dropFirst(4) }
        if skin?.hasPrefix("https://textures.minecraft.net/") != true { skin = nil }
        return Profile(id: id.lowercased(), name: name, skin: skin)
    }
}
