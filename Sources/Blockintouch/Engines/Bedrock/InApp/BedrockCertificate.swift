import Foundation
import Security
#if canImport(UIKit)
import UIKit
#endif

/// The signing certificate Blockintouch signs Minecraft with on the iPad, so iOS lets it load it
/// without JIT. It must be the one this copy of Blockintouch is signed with (the same team), which
/// SideStore hands over on request, like LiveContainer's "Import Certificate from SideStore".
/// Kept in the Keychain only.
enum BedrockCertificate {
    struct Info: Equatable, Sendable {
        var team: String
        var expires: Date?
    }

    private static let service = "Blockintouch signing certificate"
    private static let dataAccount = "p12"
    private static let passwordAccount = "password"

    /// The URL that asks SideStore for its certificate; it answers on blockintouch://certificate.
    static var sideStoreRequest: URL? {
        let callback = "blockintouch://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)"
        guard let encoded = callback.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "sidestore://certificate?callback_template=" + encoded)
    }

    // MARK: Stored certificate

    static var isStored: Bool { (try? read(dataAccount)) != nil }

    static func stored() -> (data: Data, password: String)? {
        guard let base64 = try? read(dataAccount), let data = Data(base64Encoded: base64) else { return nil }
        return (data, (try? read(passwordAccount)) ?? "")
    }

    static func storedIdentity() -> SecIdentity? {
        guard let stored = stored() else { return nil }
        return try? identity(from: stored.data, password: stored.password)
    }

    static func storedInfo() -> Info? {
        guard let identity = storedIdentity() else { return nil }
        return Info(team: BTCodeSigner.team(of: identity) ?? "", expires: BTCodeSigner.expiry(of: identity))
    }

    /// Checks it opens and belongs to this app's team, then keeps it.
    @discardableResult
    static func save(_ data: Data, password: String) throws -> Info {
        let identity = try identity(from: data, password: password)
        let team = BTCodeSigner.team(of: identity) ?? ""
        if let own = BTGuestTeamIdentifier(), !team.isEmpty, own != team {
            throw BlockintouchError.message("That certificate is for team \(team), but Blockintouch is signed by team \(own). Use the certificate of the store that installed Blockintouch.")
        }
        try write(data.base64EncodedString(), account: dataAccount)
        try write(password, account: passwordAccount)
        return Info(team: team, expires: BTCodeSigner.expiry(of: identity))
    }

    static func remove() {
        delete(dataAccount)
        delete(passwordAccount)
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

    // MARK: PKCS#12

    static func identity(from data: Data, password: String) throws -> SecIdentity {
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: password] as CFDictionary
        if SecPKCS12Import(data as CFData, options, &items) == errSecSuccess,
           let list = items as? [[String: Any]],
           let value = list.first?[kSecImportItemIdentity as String] {
            return value as! SecIdentity // swiftlint:disable:this force_cast
        }
        // Security can't read some exports (LiveContainer has its own reader for those).
        do {
            return try PKCS12Parser.identity(with: data, password: password)
        } catch {
            throw BlockintouchError.message("That certificate couldn't be opened. Check its password.")
        }
    }

    // MARK: Keychain

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func write(_ value: String, account: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(account).merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw BlockintouchError.message("The Keychain couldn't keep the certificate (error \(status)).")
        }
    }

    private static func read(_ account: String) throws -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw BlockintouchError.message("The Keychain couldn't read the certificate (error \(status)).")
        }
        return String(data: data, encoding: .utf8)
    }

    private static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
