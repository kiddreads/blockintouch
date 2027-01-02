// The player's own CurseForge API key, in the Keychain. Blockintouch ships none.

import Foundation

enum CurseForgeKey {
    private static let account = "curseforge-api-key"
    static let console = URL(string: "https://console.curseforge.com/")!

    static func read() -> String? {
        let key = try? Keychain.read(account: account)
        return key?.isEmpty == false ? key : nil
    }

    static func save(_ key: String) throws {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // a header value: printable ASCII only
        guard !clean.isEmpty, clean.count < 200, clean.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }) else {
            throw BlockintouchError.message("That doesn’t look like a CurseForge API key. Paste the whole key.")
        }
        do {
            try Keychain.save(clean, account: account)
        } catch {
            throw BlockintouchError.message("The Keychain couldn’t save your key.")
        }
    }

    static func delete() { Keychain.delete(account: account) }

    static func client() throws -> CurseForge {
        guard let key = read() else {
            throw BlockintouchError.message("CurseForge needs your own API key. Enter it under CurseForge on Mods & Packs.")
        }
        return CurseForge(key: key)
    }
}
