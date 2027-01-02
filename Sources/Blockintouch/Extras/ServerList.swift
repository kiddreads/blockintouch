// servers.dat, the game's own server list (uncompressed NBT): the same one Minecraft, Geode and
// Horizon read. Everything we don't change, icons included, is written back as it was.

import Foundation

struct SavedServer: Identifiable, Hashable, Sendable {
    /// Its place among all entries in the file.
    var id: Int
    var name: String
    var address: String
    /// The icon the game saved, as PNG data.
    var icon: Data?
}

struct ServerList: Sendable {
    private var document: NBTDocument
    private var entries: [NBTCompound]

    static func file(_ instance: URL) -> URL { instance.appendingPathComponent("servers.dat") }

    /// An empty list when there is no file. Throws when there is one that can't be read, so it is
    /// never written over.
    init(instance: URL) throws {
        let file = Self.file(instance)
        guard FileManager.default.fileExists(atPath: file.path) else {
            document = NBTDocument()
            entries = []
            return
        }
        document = try NBT.read(Data(contentsOf: file))
        entries = try Self.entries(document)
    }

    private static func entries(_ document: NBTDocument) throws -> [NBTCompound] {
        guard let tag = document.root["servers"] else { return [] }
        guard let list = tag.list else { throw NBT.Damaged() }
        return try list.items.map { item in
            guard let compound = item.compound else { throw NBT.Damaged() }
            return compound
        }
    }

    /// Without the hidden ones, which are the game's record of direct connections.
    var servers: [SavedServer] {
        entries.enumerated().compactMap { index, entry in
            guard entry["hidden"]?.number != 1, let address = entry["ip"]?.text else { return nil }
            return SavedServer(id: index, name: entry["name"]?.text ?? address, address: address,
                               icon: entry["icon"]?.text.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) })
        }
    }

    mutating func add(name: String, address: String) {
        var entry = NBTCompound()
        entry["ip"] = .string(NBTString(address))
        entry["name"] = .string(NBTString(name.isEmpty ? address : name))
        entries.append(entry)
    }

    mutating func update(_ id: Int, name: String, address: String) {
        guard entries.indices.contains(id) else { return }
        // another address has another picture
        if entries[id]["ip"]?.text != address { entries[id]["icon"] = nil }
        entries[id]["ip"] = .string(NBTString(address))
        entries[id]["name"] = .string(NBTString(name.isEmpty ? address : name))
    }

    mutating func remove(_ id: Int) {
        guard entries.indices.contains(id) else { return }
        entries.remove(at: id)
    }

    /// Swaps a server with the shown one above it.
    mutating func moveUp(_ id: Int) {
        let shown = servers.map(\.id)
        guard let place = shown.firstIndex(of: id), place > 0 else { return }
        entries.swapAt(id, shown[place - 1])
    }

    var data: Data {
        var document = document
        document.root["servers"] = .list(NBTList(type: 10, items: entries.map { .compound($0) }))
        return NBT.write(document)
    }

    /// Writes the list, keeping the previous file as servers.dat_old like the game does.
    func save(instance: URL) throws {
        try FileManager.default.createDirectory(at: instance, withIntermediateDirectories: true)
        try SafeFile.replace(Self.file(instance), with: data,
                             keeping: instance.appendingPathComponent("servers.dat_old"))
    }
}

/// "play.example.org", "play.example.org:25566" or "[::1]:25565".
struct ServerAddress: Equatable, Sendable {
    var host: String
    /// Nil when the address names none: the domain's SRV record, else 25565.
    var port: UInt16?

    /// What a player typed or pasted, without a link's scheme and path. Nil when it can't be one.
    static func clean(_ typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = text.range(of: #"^[A-Za-z]+://"#, options: .regularExpression) { text.removeSubrange(scheme) }
        text = String(text.prefix { $0 != "/" })
        guard !text.isEmpty, text.utf8.count <= 255, !text.contains(where: \.isWhitespace),
              ServerAddress(text) != nil else { return nil }
        return text
    }

    init?(_ address: String) {
        var rest = Substring(address)
        if rest.hasPrefix("[") {
            guard let end = rest.firstIndex(of: "]") else { return nil }
            host = String(rest[rest.index(after: rest.startIndex)..<end])
            rest = rest[rest.index(after: end)...]
            guard rest.isEmpty || rest.hasPrefix(":") else { return nil }
            rest = rest.dropFirst()
        } else if rest.filter({ $0 == ":" }).count == 1, let colon = rest.firstIndex(of: ":") {
            host = String(rest[..<colon])
            rest = rest[rest.index(after: colon)...]
        } else {
            host = address // a bare IPv6 address, or no port
            rest = ""
        }
        guard !host.isEmpty, !host.hasPrefix("-") else { return nil }
        if !rest.isEmpty {
            guard let number = UInt16(rest), number > 0 else { return nil }
            port = number
        }
    }
}
