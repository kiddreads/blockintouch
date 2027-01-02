// The imported touch packs (Application Support/Blockintouch/TouchPacks): import, rename, remove.
// Reading and drawing them is TouchPack.swift's business.

import Foundation
import ZIPFoundation

@MainActor
final class TouchPackStore: ObservableObject {
    static let shared = TouchPackStore()
    nonisolated static var root: URL { AppPaths.support.appendingPathComponent("TouchPacks", isDirectory: true) }

    @Published private(set) var packs: [TouchPack]
    @Published private(set) var importing = false
    /// What the last import, rename or removal had to say.
    @Published var message: String?

    private init() {
        packs = TouchPackLibrary.installed(in: Self.root)
    }

    /// The pack and style `choice` names, when both are still there.
    func style(_ choice: TouchPackChoice?) -> (pack: TouchPack, style: TouchPackStyle)? {
        guard let choice, let pack = packs.first(where: { $0.id == choice.pack }),
              let style = pack.styles.first(where: { $0.folder == choice.style }) else { return nil }
        return (pack, style)
    }

    func importPack(from url: URL) {
        guard !importing else { return }
        importing = true
        message = nil
        let root = Self.root
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Self.install(url, into: root) }
            }.value
            importing = false
            packs = TouchPackLibrary.installed(in: root)
            switch result {
            case .success(let added):
                let styles = added.reduce(0) { $0 + $1.styles.count }
                // Chosen right away, unless the player already plays with a style that is still there.
                if style(TouchStore.shared.settings.packStyle) == nil, let pack = added.first, let first = pack.styles.first {
                    TouchStore.shared.settings.packStyle = TouchPackChoice(pack: pack.id, style: first.folder)
                }
                let using = style(TouchStore.shared.settings.packStyle).map { " Using \($0.pack.title($0.style))." } ?? ""
                message = "Imported \(styles) control \(styles == 1 ? "style" : "styles") from \(added.map(\.name).joined(separator: ", ")).\(using) Pick any of them above, then press Play."
                Log.info(.touch, "Touch pack imported: \(added.map(\.name).joined(separator: ", "))")
            case .failure(let error):
                message = error.localizedDescription
                Log.info(.touch, "Touch pack not imported: \(error.localizedDescription)")
            }
        }
    }

    /// Unzips into a temporary folder, packs inside an .mcaddon too, then installs what is there.
    private nonisolated static func install(_ url: URL, into root: URL) throws -> [TouchPack] {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("touchpack-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        var allowance: Int64 = 200 << 20
        try Files.reading(url) { source in
            try unzip(source, to: work, allowance: &allowance)
        }
        var inner: [URL] = []
        let walker = FileManager.default.enumerator(at: work, includingPropertiesForKeys: nil)
        while let file = walker?.nextObject() as? URL {
            if ["mcpack", "zip"].contains(file.pathExtension.lowercased()) && !Files.isDirectory(file) { inner.append(file) }
        }
        for (number, file) in inner.prefix(16).enumerated() {
            try unzip(file, to: work.appendingPathComponent("inner-\(number)", isDirectory: true), allowance: &allowance)
        }
        return try TouchPackLibrary.install(unpacked: work, into: root)
    }

    private nonisolated static func unzip(_ file: URL, to folder: URL, allowance: inout Int64) throws {
        let archive = try Zip.open(file)
        let members = Zip.files(archive)
        allowance -= members.reduce(Int64(0)) { $0 + Int64(clamping: $1.entry.uncompressedSize) }
        guard allowance >= 0, members.count < 10_000 else {
            throw BlockintouchError.message("That pack is too large for a touch controls pack.")
        }
        try Zip.extract(members, under: "", from: archive, to: folder) { _ in }
    }

    func rename(_ pack: TouchPack, to name: String) {
        do {
            try TouchPackLibrary.rename(pack.id, to: name, in: Self.root)
        } catch {
            message = "Couldn't rename the pack: \(error.localizedDescription)"
        }
        packs = TouchPackLibrary.installed(in: Self.root)
    }

    func remove(_ pack: TouchPack) {
        do {
            try TouchPackLibrary.remove(pack.id, from: Self.root)
            message = "Removed \(pack.name)."
        } catch {
            message = "Couldn't remove the pack: \(error.localizedDescription)"
        }
        packs = TouchPackLibrary.installed(in: Self.root)
        if TouchStore.shared.settings.packStyle?.pack == pack.id { TouchStore.shared.settings.packStyle = nil }
    }
}
