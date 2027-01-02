// Java Edition's NBT (level.dat, servers.dat): read and write without losing anything. Tags keep
// their order, strings keep their bytes and unknown tags come out as they went in.

import Foundation
import zlib

/// A tag's name or a string value, in Java's "modified UTF-8". The bytes are kept as read.
struct NBTString: Hashable, Sendable {
    var bytes: [UInt8]

    init(bytes: [UInt8]) { self.bytes = bytes }

    init(_ text: String) {
        var out: [UInt8] = []
        out.reserveCapacity(text.utf16.count)
        // Java writes UTF-16 units one by one, and NUL as two bytes
        for unit in text.utf16 {
            let u = Int(unit)
            if u >= 1 && u <= 0x7F {
                out.append(UInt8(u))
            } else if u <= 0x7FF {
                out.append(UInt8(0xC0 | (u >> 6)))
                out.append(UInt8(0x80 | (u & 0x3F)))
            } else {
                out.append(UInt8(0xE0 | (u >> 12)))
                out.append(UInt8(0x80 | ((u >> 6) & 0x3F)))
                out.append(UInt8(0x80 | (u & 0x3F)))
            }
        }
        bytes = out
    }

    var value: String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let a = Int(bytes[i])
            if a < 0x80 {
                units.append(UInt16(a)); i += 1
            } else if a & 0xE0 == 0xC0 && i + 1 < bytes.count {
                units.append(UInt16(((a & 0x1F) << 6) | (Int(bytes[i + 1]) & 0x3F))); i += 2
            } else if a & 0xF0 == 0xE0 && i + 2 < bytes.count {
                units.append(UInt16(truncatingIfNeeded: ((a & 0x0F) << 12) | ((Int(bytes[i + 1]) & 0x3F) << 6)
                                    | (Int(bytes[i + 2]) & 0x3F))); i += 3
            } else {
                units.append(0xFFFD); i += 1
            }
        }
        return String(decoding: units, as: UTF16.self)
    }
}

indirect enum NBTTag: Equatable, Sendable {
    case byte(Int8), short(Int16), int(Int32), long(Int64), float(Float), double(Double)
    case byteArray(Data)
    case string(NBTString)
    case list(NBTList)
    case compound(NBTCompound)
    case intArray([Int32])
    case longArray([Int64])

    var typeID: UInt8 {
        switch self {
        case .byte: 1
        case .short: 2
        case .int: 3
        case .long: 4
        case .float: 5
        case .double: 6
        case .byteArray: 7
        case .string: 8
        case .list: 9
        case .compound: 10
        case .intArray: 11
        case .longArray: 12
        }
    }

    var text: String? { if case .string(let s) = self { s.value } else { nil } }
    var compound: NBTCompound? { if case .compound(let c) = self { c } else { nil } }
    var list: NBTList? { if case .list(let l) = self { l } else { nil } }
    /// Any whole number.
    var number: Int64? {
        switch self {
        case .byte(let v): Int64(v)
        case .short(let v): Int64(v)
        case .int(let v): Int64(v)
        case .long(let v): v
        default: nil
        }
    }
}

struct NBTList: Equatable, Sendable {
    /// The element type; an empty list is usually 0.
    var type: UInt8
    var items: [NBTTag]
}

struct NBTCompound: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var name: NBTString
        var tag: NBTTag
    }

    var entries: [Entry] = []

    /// Setting nil removes the tag; setting an existing one keeps its place.
    subscript(name: String) -> NBTTag? {
        get {
            let key = NBTString(name)
            return entries.first { $0.name == key }?.tag
        }
        set {
            let key = NBTString(name)
            if let index = entries.firstIndex(where: { $0.name == key }) {
                if let newValue { entries[index].tag = newValue } else { entries.remove(at: index) }
            } else if let newValue {
                entries.append(Entry(name: key, tag: newValue))
            }
        }
    }
}

/// A whole file: the root compound and its (usually empty) name.
struct NBTDocument: Equatable, Sendable {
    var name = NBTString(bytes: [])
    var root = NBTCompound()
}

enum NBT {
    struct Damaged: LocalizedError {
        var errorDescription: String? { "That file is damaged or isn’t Minecraft data." }
    }

    /// Far more than any level.dat or servers.dat holds.
    static let limit = 64 << 20

    // MARK: Read

    /// Reads plain or gzipped data.
    static func read(_ data: Data) throws -> NBTDocument {
        var reader = Reader(bytes: [UInt8](isGzip(data) ? try gunzip(data) : data))
        guard try reader.byte() == 10 else { throw Damaged() }
        let name = try reader.string()
        let root = try reader.compound(depth: 0)
        return NBTDocument(name: name, root: root)
    }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0
        /// Every tag counts, so a crafted file can't make millions of empty ones from nothing.
        var budget = 4_000_000

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, count <= bytes.count - at else { throw Damaged() }
            defer { at += count }
            return bytes[at..<(at + count)]
        }

        mutating func byte() throws -> UInt8 { try take(1).first! }

        mutating func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            var value: UInt64 = 0
            for b in try take(T.bitWidth / 8) { value = value << 8 | UInt64(b) }
            return T(truncatingIfNeeded: value)
        }

        mutating func string() throws -> NBTString {
            let length = Int(try integer(UInt16.self))
            return NBTString(bytes: Array(try take(length)))
        }

        mutating func count(bytesEach: Int) throws -> Int {
            let count = Int(try integer(Int32.self))
            if count <= 0 { return 0 }
            guard count <= (bytes.count - at) / bytesEach else { throw Damaged() }
            return count
        }

        mutating func compound(depth: Int) throws -> NBTCompound {
            guard depth < 512 else { throw Damaged() }
            var result = NBTCompound()
            while true {
                let type = try byte()
                if type == 0 { return result }
                let name = try string()
                result.entries.append(.init(name: name, tag: try tag(type, depth: depth + 1)))
            }
        }

        mutating func tag(_ type: UInt8, depth: Int) throws -> NBTTag {
            budget -= 1
            guard budget >= 0, depth < 512 else { throw Damaged() }
            switch type {
            case 1: return .byte(try integer(Int8.self))
            case 2: return .short(try integer(Int16.self))
            case 3: return .int(try integer(Int32.self))
            case 4: return .long(try integer(Int64.self))
            case 5: return .float(Float(bitPattern: try integer(UInt32.self)))
            case 6: return .double(Double(bitPattern: try integer(UInt64.self)))
            case 7: return .byteArray(Data(try take(try count(bytesEach: 1))))
            case 8: return .string(try string())
            case 9:
                let element = try byte()
                let length = Int(try integer(Int32.self))
                if length <= 0 { return .list(NBTList(type: element, items: [])) }
                guard element != 0, length <= bytes.count - at else { throw Damaged() }
                var items: [NBTTag] = []
                items.reserveCapacity(min(length, 4096))
                for _ in 0..<length { items.append(try tag(element, depth: depth + 1)) }
                return .list(NBTList(type: element, items: items))
            case 10: return .compound(try compound(depth: depth + 1))
            case 11:
                let n = try count(bytesEach: 4)
                var items = [Int32]()
                items.reserveCapacity(n)
                for _ in 0..<n { items.append(try integer(Int32.self)) }
                return .intArray(items)
            case 12:
                let n = try count(bytesEach: 8)
                var items = [Int64]()
                items.reserveCapacity(n)
                for _ in 0..<n { items.append(try integer(Int64.self)) }
                return .longArray(items)
            default: throw Damaged()
            }
        }
    }

    // MARK: Write

    static func write(_ document: NBTDocument) -> Data {
        var out = Data()
        out.append(10)
        append(document.name, to: &out)
        append(document.root, to: &out)
        return out
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to out: inout Data) {
        withUnsafeBytes(of: value.bigEndian) { out.append(contentsOf: $0) }
    }

    private static func append(_ string: NBTString, to out: inout Data) {
        let bytes = string.bytes.prefix(Int(UInt16.max))
        append(UInt16(bytes.count), to: &out)
        out.append(contentsOf: bytes)
    }

    private static func append(_ compound: NBTCompound, to out: inout Data) {
        for entry in compound.entries {
            out.append(entry.tag.typeID)
            append(entry.name, to: &out)
            append(entry.tag, to: &out)
        }
        out.append(0)
    }

    private static func append(_ tag: NBTTag, to out: inout Data) {
        switch tag {
        case .byte(let v): append(v, to: &out)
        case .short(let v): append(v, to: &out)
        case .int(let v): append(v, to: &out)
        case .long(let v): append(v, to: &out)
        case .float(let v): append(v.bitPattern, to: &out)
        case .double(let v): append(v.bitPattern, to: &out)
        case .byteArray(let v):
            append(Int32(v.count), to: &out)
            out.append(v)
        case .string(let v): append(v, to: &out)
        case .list(let list):
            out.append(list.type)
            append(Int32(list.items.count), to: &out)
            for item in list.items { append(item, to: &out) }
        case .compound(let v): append(v, to: &out)
        case .intArray(let v):
            append(Int32(v.count), to: &out)
            for item in v { append(item, to: &out) }
        case .longArray(let v):
            append(Int32(v.count), to: &out)
            for item in v { append(item, to: &out) }
        }
    }

    // MARK: Gzip

    static func isGzip(_ data: Data) -> Bool { data.prefix(2).elementsEqual([0x1F, 0x8B]) }

    static func gunzip(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Damaged() }
        defer { inflateEnd(&stream) }
        return try pump(data, &stream) { inflate($0, Z_NO_FLUSH) }
    }

    static func gzip(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Damaged() }
        defer { deflateEnd(&stream) }
        return try pump(data, &stream) { deflate($0, Z_FINISH) }
    }

    private static func pump(_ data: Data, _ stream: inout z_stream,
                             step: (UnsafeMutablePointer<z_stream>) -> Int32) throws -> Data {
        var input = [UInt8](data)
        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 64 << 10)
        try input.withUnsafeMutableBufferPointer { source in
            stream.next_in = source.baseAddress
            stream.avail_in = uInt(source.count)
            while true {
                let (status, produced) = chunk.withUnsafeMutableBufferPointer { target -> (Int32, Int) in
                    stream.next_out = target.baseAddress
                    stream.avail_out = uInt(target.count)
                    let status = step(&stream)
                    return (status, target.count - Int(stream.avail_out))
                }
                output.append(contentsOf: chunk[0..<produced])
                guard output.count <= limit else { throw Damaged() }
                if status == Z_STREAM_END { return }
                // no progress with input used up: the data ends too early
                guard status == Z_OK, produced > 0 || stream.avail_in > 0 else { throw Damaged() }
            }
        }
        return output
    }
}
