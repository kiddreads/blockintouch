import Foundation
import Security

/// The signing certificate Minecraft is signed with on the iPad (LiveContainer's JIT-less mode). It
/// must be the one this copy of Blockintouch is signed with (the same team); SideStore hands it over
/// on request, like LiveContainer's "Import Certificate from SideStore".
///
/// Kept where LiveContainer keeps it (LCCertificateData / LCCertificatePassword in its app-group
/// defaults, which are Blockintouch's own defaults here), so LiveContainer's code finds it.
enum BedrockCertificate {
    struct Info: Equatable, Sendable {
        var team: String
        var expires: Date?
    }

    /// LiveContainer's LCUtils.appGroupUserDefault.
    static var defaults: UserDefaults { UserDefaults(suiteName: LCSharedUtils.appGroupID()) ?? .standard }

    /// The URL that asks SideStore for its certificate; it answers on blockintouch://certificate.
    static var sideStoreRequest: URL? {
        let callback = "blockintouch://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)"
        guard let encoded = callback.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "sidestore://certificate?callback_template=" + encoded)
    }

    // MARK: Stored certificate

    static func stored() -> (data: Data, password: String)? {
        guard let data = defaults.data(forKey: "LCCertificateData"),
              let password = defaults.string(forKey: "LCCertificatePassword") else { return nil }
        return (data, password)
    }

    static func storedInfo() -> Info? {
        guard let stored = stored() else { return nil }
        let expires = defaults.object(forKey: "BTCertificateExpires") as? Date
        return Info(team: BTCertificateTeam(stored.data, stored.password) ?? "", expires: expires)
    }

    /// Checks it opens (ZSign) and belongs to this app's team, then keeps it the way LiveContainer does.
    @discardableResult
    static func save(_ data: Data, password: String) throws -> Info {
        guard let team = BTCertificateTeam(data, password) else {
            throw BlockintouchError.message("That certificate couldn't be opened. Check its password.")
        }
        if let own = BTGuestTeamIdentifier(), !team.isEmpty, own != team {
            throw BlockintouchError.message("That certificate is for team \(team), but Blockintouch is signed by team \(own). Use the certificate of the store that installed Blockintouch.")
        }
        defaults.set(data, forKey: "LCCertificateData")
        defaults.set(password, forKey: "LCCertificatePassword")
        defaults.set(Date(), forKey: "LCCertificateUpdateDate")
        defaults.removeObject(forKey: "BTCertificateExpires")
        UserDefaults.standard.set(LCSharedUtils.appGroupID(), forKey: "LCAppGroupID")
        // expiry comes from Apple's OCSP answer; shown when it arrives
        BTCertificateCheck { _, expires, _ in
            if let expires { defaults.set(expires, forKey: "BTCertificateExpires") }
        }
        return Info(team: team, expires: nil)
    }

    static func remove() {
        defaults.set(nil, forKey: "LCCertificateData")
        defaults.set(nil, forKey: "LCCertificatePassword")
        defaults.set(nil, forKey: "LCCertificateUpdateDate")
        defaults.removeObject(forKey: "BTCertificateExpires")
        UserDefaults.standard.set(nil, forKey: "LCAppGroupID")
    }

    /// Earlier Blockintouch builds kept the certificate in the Keychain: moved over once, so it
    /// doesn't have to be imported again.
    static func migrateFromKeychain() {
        let service = "Blockintouch signing certificate"
        func read(_ account: String) -> String? {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                        kSecAttrAccount as String: account, kSecReturnData as String: true,
                                        kSecMatchLimit as String: kSecMatchLimitOne]
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        guard let base64 = read("p12") else { return }
        if stored() == nil, let data = Data(base64Encoded: base64) {
            _ = try? save(data, password: read("password") ?? "")
        }
        for account in ["p12", "password"] {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                        kSecAttrAccount as String: account]
            SecItemDelete(query as CFDictionary)
        }
    }

    /// blockintouch://certificate?cert=<base64>&password=<password>, from SideStore (or siboot).
    /// SideStore puts the base64 in as it is, so it's read from the raw string.
    static func certificate(fromCallback url: URL) -> (data: Data, password: String)? {
        guard url.scheme?.lowercased() == "blockintouch", url.host?.lowercased() == "certificate" else { return nil }
        let raw = url.absoluteString
        guard let certStart = raw.range(of: "cert=") else { return nil }
        let rest = raw[certStart.upperBound...]
        let certText: Substring
        var password = ""
        if let split = rest.range(of: "&password=") {
            certText = rest[..<split.lowerBound]
            password = String(rest[split.upperBound...])
            password = password.removingPercentEncoding ?? password
        } else {
            certText = rest
        }
        var base64 = String(certText)
        if Data(base64Encoded: base64) == nil {
            base64 = (base64.removingPercentEncoding ?? base64).replacingOccurrences(of: " ", with: "+")
        }
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters), !data.isEmpty else { return nil }
        return (data, password)
    }
}
