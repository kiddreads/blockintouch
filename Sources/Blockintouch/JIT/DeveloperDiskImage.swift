import Foundation

/// The Developer Disk Image the debug service comes from, downloaded once from the public
/// doronz88/DeveloperDiskImage repository (the source StikDebug and SideStore use) and kept in
/// Application Support (excluded from backup). iPadOS 26.4 and later install it as a cryptex.
enum DeveloperDiskImage {
    enum Kind: String {
        case personalized = "Xcode_iOS_DDI_Personalized"
        case cryptex = "Xcode_iOS_DDI_Cryptex"

        var files: [String] {
            let common = ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache"]
            return self == .cryptex ? common + ["Image.dmg.cryptex_info", "Image.dmg.root_hash"] : common
        }
    }

    /// This iPad's kind (the same device the image is mounted on).
    static var kind: Kind {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.majorVersion > 26 || (v.majorVersion == 26 && v.minorVersion >= 4) ? .cryptex : .personalized
    }

    static var root: URL { PairingStore.directory.appendingPathComponent("DDI", isDirectory: true) }
    static func directory(_ kind: Kind) -> URL { root.appendingPathComponent(kind.rawValue, isDirectory: true) }

    static func isCached(_ kind: Kind = kind) -> Bool {
        kind.files.allSatisfy { FileManager.default.fileExists(atPath: directory(kind).appendingPathComponent($0).path) }
    }

    /// Downloads what's missing and returns the folder.
    static func ensure(_ kind: Kind = kind, progress: @escaping @Sendable (Double, String) -> Void) async throws -> URL {
        let folder = directory(kind)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = root
        try? excluded.setResourceValues(values)
        for (index, name) in kind.files.enumerated() {
            let target = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: target.path) { continue }
            progress(Double(index) / Double(kind.files.count), "Developer disk image: " + name)
            let url = URL(string: "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/PersonalizedImages/\(kind.rawValue)/\(name)")!
            let (temporary, response) = try await URLSession.shared.download(from: url)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw BlockintouchError.message("The developer disk image didn't download (\(name)). Check your connection.")
            }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temporary, to: target)
        }
        progress(1, "Developer disk image ready")
        Log.info(.jit, "Developer disk image \(kind.rawValue) cached")
        return folder
    }

    static func clear() {
        try? FileManager.default.removeItem(at: root)
    }
}
