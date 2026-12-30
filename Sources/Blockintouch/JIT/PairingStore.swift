import Foundation

/// The pairing file JIT uses: Application Support/Blockintouch/JIT/pairing.plist, owner-only,
/// excluded from backup, never logged. Either kind works:
/// - a RemotePairing file (StikDebug's on-device pairing on iPadOS 27, iloader): public_key,
///   private_key, identifier;
/// - a lockdown pairing file (SideStore's ALTPairingFile, .mobiledevicepairing): HostID, certificates.
enum PairingStore {
    enum Kind: String, Sendable {
        case remotePairing = "RemotePairing"
        case lockdown = "Lockdown"
    }

    static var directory: URL { AppPaths.support.appendingPathComponent("JIT", isDirectory: true) }
    static var file: URL { directory.appendingPathComponent("pairing.plist") }

    static var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    static func load() -> Data? { try? Data(contentsOf: file) }

    static var kind: Kind? { load().flatMap(kind(of:)) }

    /// Which kind of pairing file this is, or nil when it isn't one.
    static func kind(of data: Data) -> Kind? {
        guard let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        if dict["public_key"] is Data, dict["private_key"] is Data, dict["identifier"] is String { return .remotePairing }
        if dict["HostID"] != nil, dict["DeviceCertificate"] != nil, dict["HostPrivateKey"] != nil { return .lockdown }
        return nil
    }

    /// Checks and saves a pairing file. Returns its kind.
    @discardableResult
    static func save(_ data: Data) throws -> Kind {
        guard let kind = kind(of: data) else {
            throw BlockintouchError.message("That isn't a pairing file. Use a .mobiledevicepairing or .plist pairing file.")
        }
        var folder = AppPaths.ensure(directory)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        var saved = file
        try? saved.setResourceValues(values)
        Log.notice(.jit, "Saved a \(kind.rawValue) pairing file (\(data.count) bytes)")
        return kind
    }

    /// From the Files app (a security-scoped URL).
    @discardableResult
    static func importFile(_ url: URL) throws -> Kind {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try save(try Data(contentsOf: url))
    }

    /// blockintouch://pairingFile?data=<base64>, SideStore's answer to sidestore://pairing?urlName=blockintouch.
    static func importCallback(_ url: URL) throws -> Kind {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard var text = items.first(where: { $0.name.lowercased() == "data" })?.value, !text.isEmpty else {
            throw BlockintouchError.message("SideStore didn't send a pairing file. Check that SideStore has one.")
        }
        text = text.replacingOccurrences(of: " ", with: "+")
        guard let data = Data(base64Encoded: text) else {
            throw BlockintouchError.message("SideStore's pairing file couldn't be read.")
        }
        return try save(data)
    }

    /// The ALTPairingFile some installers put in the app's Info.plist.
    static var bundled: Data? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "ALTPairingFile") as? String,
              text.contains("HostID") else { return nil }
        return Data(text.utf8)
    }

    static func remove() {
        try? FileManager.default.removeItem(at: file)
        Log.notice(.jit, "Removed the pairing file")
    }
}
