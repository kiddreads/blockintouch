import Foundation
import ZIPFoundation

/// Reads what Blockintouch needs from a Minecraft for iOS IPA without unpacking it.
enum IPAInspector {
    struct Info {
        var version: String
        var build: String
        var bundleID: String
        var isPreview: Bool
        var isEncrypted: Bool
    }

    private struct Enough: Error {}

    static func inspect(_ url: URL) throws -> Info {
        let archive = try Zip.open(url)
        let members = Zip.files(archive)
        let notAnApp = BlockintouchError.message("That isn't an iOS app (.ipa).")

        guard let plistMember = members.first(where: { member in
            let parts = member.path.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
        }), plistMember.entry.uncompressedSize < 4 << 20 else { throw notAnApp }

        var data = Data()
        _ = try archive.extract(plistMember.entry) { data.append($0) }
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              let version = plist["CFBundleShortVersionString"] as? String,
              let build = plist["CFBundleVersion"] as? String,
              let executable = plist["CFBundleExecutable"] as? String
        else { throw notAnApp }

        let names = [plist["CFBundleName"], plist["CFBundleDisplayName"]].compactMap { $0 as? String } + [bundleID]
        guard (names + [executable]).contains(where: { $0.lowercased().contains("minecraft") }) else {
            throw BlockintouchError.message("That IPA isn't Minecraft.")
        }
        let isPreview = names.contains { name in
            let lower = name.lowercased()
            return lower.contains("preview") || lower.contains("beta")
        }

        let appFolder = String(plistMember.path.dropLast("Info.plist".count))
        guard let program = members.first(where: { $0.path == appFolder + executable }) else { throw notAnApp }
        let encrypted = try MachO.isEncrypted { offset, length in
            try bytes(of: program.entry, in: archive, from: offset, count: length)
        }
        return Info(version: version, build: build, bundleID: bundleID, isPreview: isPreview, isEncrypted: encrypted)
    }

    /// Decompresses only as far as the wanted range ends.
    private static func bytes(of entry: Entry, in archive: Archive, from start: Int, count: Int) throws -> Data {
        var result = Data()
        var position = 0
        do {
            _ = try archive.extract(entry, skipCRC32: true) { chunk in
                let lower = max(start - position, 0)
                let upper = min(start + count - position, chunk.count)
                if lower < upper {
                    result.append(chunk.subdata(in: chunk.startIndex + lower ..< chunk.startIndex + upper))
                }
                position += chunk.count
                if position >= start + count { throw Enough() }
            }
        } catch is Enough {}
        return result
    }
}
