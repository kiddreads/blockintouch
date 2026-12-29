// Refresh tokens: the Keychain, with an encrypted fallback copy in Application Support.
//
// The fallback is there because re-signing the app under a new team prefix orphans its Keychain
// items. Be clear about what it is: the AES key is stored in the Keychain and ALSO in a file beside
// the data, so anyone who can read this app's container can decrypt it. That is obfuscation, not
// strong protection. The folder is left out of backups.

import CryptoKit
import Foundation

enum TokenStore {
    private static let keyAccount = "token-fallback-key"
    private static var folder: URL { AppPaths.state.appendingPathComponent("vault", isDirectory: true) }
    private static var vaultFile: URL { folder.appendingPathComponent("tokens.bin") }
    private static var keyFile: URL { folder.appendingPathComponent("tokens.key") }

    /// Throws only when neither copy could be written.
    static func save(_ token: String, account: String) throws {
        var tokens = fallback()
        tokens[account] = token
        let kept = write(tokens)
        do {
            try Keychain.save(token, account: account)
        } catch {
            if !kept { throw error }
        }
    }

    /// The Keychain's token; if it is gone or unreadable, the fallback's, put back in the Keychain.
    static func read(account: String) throws -> String? {
        var failure: Error?
        do {
            if let token = try Keychain.read(account: account) {
                var tokens = fallback()
                if tokens[account] != token {
                    tokens[account] = token
                    _ = write(tokens)
                }
                return token
            }
        } catch {
            failure = error
        }
        if let token = fallback()[account] {
            try? Keychain.save(token, account: account)
            return token
        }
        if let failure { throw failure }
        return nil
    }

    /// Only for the player removing an account.
    static func delete(account: String) {
        Keychain.delete(account: account)
        var tokens = fallback()
        if tokens.removeValue(forKey: account) != nil { _ = write(tokens) }
    }

    /// Keychain first, then the file; either may be missing.
    private static func keys() -> [Data] {
        let stored = (try? Keychain.read(account: keyAccount)).flatMap { Data(base64Encoded: $0) }
        let file = try? Data(contentsOf: keyFile)
        return [stored, file].compactMap { $0 }.filter { $0.count == 32 }
    }

    private static func fallback() -> [String: String] {
        guard let data = try? Data(contentsOf: vaultFile),
              let box = try? AES.GCM.SealedBox(combined: data) else { return [:] }
        for key in keys() {
            if let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key)),
               let tokens = try? JSONDecoder().decode([String: String].self, from: plain) {
                return tokens
            }
        }
        return [:]
    }

    private static func write(_ tokens: [String: String]) -> Bool {
        var directory = AppPaths.ensure(folder)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        // on the folder, so atomic rewrites of the files inside stay excluded; no exclusion, no copy
        do { try directory.setResourceValues(values) } catch { return false }
        let key = keys().first ?? SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try? Keychain.save(key.base64EncodedString(), account: keyAccount)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        do {
            try key.write(to: keyFile, options: options)
            let plain = try JSONEncoder().encode(tokens)
            guard let sealed = try AES.GCM.seal(plain, using: SymmetricKey(data: key)).combined else { return false }
            try sealed.write(to: vaultFile, options: options)
            return true
        } catch {
            return false
        }
    }
}
