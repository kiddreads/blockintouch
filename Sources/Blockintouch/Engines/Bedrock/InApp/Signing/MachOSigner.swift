//
// Blockintouch's own code signer: the fallback when Apple's private signing functions fail. Format
// per Apple's Code Signing (cs_blobs.h); written for Blockintouch (AGPL-3.0).
//
// Each Mach-O slice gets an embedded signature (SuperBlob): a SHA-1 CodeDirectory, a SHA-256
// alternate, an empty requirements set, entitlements (XML and DER) when given, and a CMS signature
// made with the certificate's RSA key (empty for ad-hoc). Bundles are sealed with
// _CodeSignature/CodeResources the way codesign seals iOS bundles. Only Foundation, Security and
// CryptoKit are used, so tools/bedrock-signer-test can check it on a Mac.
//

import CryptoKit
import Foundation
import Security

struct BTSignerError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Signs bundles and Mach-O files in place. A nil identity signs ad-hoc.
enum BTSwiftSigner {
    /// Signs everything inside the bundle (nested bundles and libraries first), seals its resources
    /// and then signs its main executable. `identifier`, when given, is used for every binary.
    /// `entitlements` go on the bundle's main executable only.
    static func signBundle(at app: URL, identity: SecIdentity?, identifier: String?,
                           entitlements: [String: Any]? = nil) throws {
        let credentials = try identity.map(Credentials.init)
        try BundleSigner.sign(app.resolvingSymlinksInPath(), credentials: credentials,
                              identifier: identifier, entitlements: entitlements)
    }

    /// Signs one Mach-O file (thin or universal). `identifier` defaults to the file name.
    static func signFile(at file: URL, identity: SecIdentity?, identifier: String?,
                         entitlements: [String: Any]? = nil) throws {
        let credentials = try identity.map(Credentials.init)
        let target = file.resolvingSymlinksInPath()
        try MachOFile.sign(target, SigningRequest(
            identifier: identifier ?? target.lastPathComponent, credentials: credentials,
            entitlements: entitlements, infoPlist: nil, resources: nil))
    }
}

// MARK: - Bundles

private enum BundleSigner {
    private static let nestedExtensions: Set<String> = ["framework", "appex", "xpc", "app"]

    private struct Entry {
        var path: String          // relative to the bundle
        var type: FileAttributeType
    }

    static func sign(_ bundle: URL, credentials: Credentials?, identifier: String?,
                     entitlements: [String: Any]?) throws {
        let manager = FileManager.default
        let infoURL = bundle.appendingPathComponent("Info.plist")
        let infoData = manager.fileExists(atPath: infoURL.path) ? try Data(contentsOf: infoURL) : nil
        let info = infoData.flatMap {
            (try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil)) as? [String: Any]
        }
        guard let executable = executableName(of: bundle, info: info) else {
            throw BTSignerError("\(bundle.lastPathComponent) has no program to sign (check CFBundleExecutable).")
        }

        // Nested code first, deepest first. A nested bundle seals its own contents.
        var nested: [String] = []
        var libraries: [String] = []
        for entry in try entries(of: bundle) {
            if nested.contains(where: { entry.path.hasPrefix($0 + "/") }) { continue }
            let url = bundle.appendingPathComponent(entry.path)
            if entry.type == .typeDirectory {
                if nestedExtensions.contains(url.pathExtension.lowercased()), isCodeBundle(url) {
                    nested.append(entry.path)
                }
            } else if entry.type == .typeRegular, entry.path != executable,
                      !entry.path.hasPrefix("_CodeSignature/"), MachOFile.isSignable(url) {
                libraries.append(entry.path)
            }
        }
        let code = (nested + libraries).sorted {
            let left = $0.split(separator: "/").count, right = $1.split(separator: "/").count
            return left == right ? $0 < $1 : left > right
        }
        let nestedSet = Set(nested)
        for path in code {
            let url = bundle.appendingPathComponent(path)
            if nestedSet.contains(path) {
                try sign(url, credentials: credentials, identifier: identifier, entitlements: nil)
            } else {
                try MachOFile.sign(url, SigningRequest(
                    identifier: identifier ?? url.lastPathComponent, credentials: credentials,
                    entitlements: nil, infoPlist: nil, resources: nil))
            }
        }

        // Seal the resources (after the nested code has its final bytes).
        let resources = try codeResources(of: bundle, executable: executable)
        let signatureFolder = bundle.appendingPathComponent("_CodeSignature", isDirectory: true)
        try manager.createDirectory(at: signatureFolder, withIntermediateDirectories: true)
        try resources.write(to: signatureFolder.appendingPathComponent("CodeResources"), options: .atomic)

        let name = identifier ?? (info?["CFBundleIdentifier"] as? String)
            ?? bundle.deletingPathExtension().lastPathComponent
        try MachOFile.sign(bundle.appendingPathComponent(executable), SigningRequest(
            identifier: name, credentials: credentials, entitlements: entitlements,
            infoPlist: infoData, resources: resources))
    }

    private static func executableName(of bundle: URL, info: [String: Any]?) -> String? {
        let name = (info?["CFBundleExecutable"] as? String) ?? bundle.deletingPathExtension().lastPathComponent
        guard !name.isEmpty, !name.contains("/"),
              FileManager.default.fileExists(atPath: bundle.appendingPathComponent(name).path)
        else { return nil }
        return name
    }

    private static func isCodeBundle(_ bundle: URL) -> Bool {
        let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any]
        guard let name = executableName(of: bundle, info: info) else { return false }
        return MachOFile.isSignable(bundle.appendingPathComponent(name))
    }

    /// Every file, folder and link in the bundle, hidden ones included; links aren't followed.
    private static func entries(of bundle: URL) throws -> [Entry] {
        guard let enumerator = FileManager.default.enumerator(atPath: bundle.path) else {
            throw BTSignerError("\(bundle.lastPathComponent) couldn't be read.")
        }
        var list: [Entry] = []
        while let path = enumerator.nextObject() as? String {
            guard let type = enumerator.fileAttributes?[.type] as? FileAttributeType else { continue }
            list.append(Entry(path: path, type: type))
        }
        return list.sorted { $0.path < $1.path }
    }

    /// _CodeSignature/CodeResources. Nested bundles and libraries are sealed by their contents, file
    /// by file, as codesign does for iOS-style (flat) bundles.
    private static func codeResources(of bundle: URL, executable: String) throws -> Data {
        var files: [String: Any] = [:]
        var files2: [String: Any] = [:]

        for entry in try entries(of: bundle) {
            let path = entry.path
            if path == executable || path == "_CodeSignature" || path.hasPrefix("_CodeSignature/")
                || path == "CodeResources" { continue }
            let parts = path.split(separator: "/")
            let name = parts.last.map(String.init) ?? path
            // The rules below, applied: lproj files are optional (Base.lproj isn't),
            // locversion.plist is left out.
            let localized = parts.dropLast().contains { $0.hasSuffix(".lproj") }
            if localized && name == "locversion.plist" { continue }
            let optional = localized && !path.hasPrefix("Base.lproj/")

            if entry.type == .typeSymbolicLink {
                let target = try FileManager.default.destinationOfSymbolicLink(
                    atPath: bundle.appendingPathComponent(path).path)
                files2[path] = ["symlink": target]
                continue
            }
            guard entry.type == .typeRegular else { continue }

            let (sha1, sha256) = try autoreleasepool { () throws -> (Data, Data) in
                let data = try Data(contentsOf: bundle.appendingPathComponent(path), options: .alwaysMapped)
                return (Data(Insecure.SHA1.hash(data: data)), Data(SHA256.hash(data: data)))
            }
            files[path] = optional ? ["hash": sha1, "optional": true] as [String: Any] : sha1
            // files2 leaves out Info.plist and PkgInfo (the program's signature covers
            // Info.plist) and .DS_Store files.
            if path == "Info.plist" || path == "PkgInfo" || name == ".DS_Store" { continue }
            var sealed: [String: Any] = ["hash": sha1, "hash2": sha256]
            if optional { sealed["optional"] = true }
            files2[path] = sealed
        }

        func rule(_ weight: Double, omit: Bool = false, optional: Bool = false) -> [String: Any] {
            var value: [String: Any] = ["weight": weight]
            if omit { value["omit"] = true }
            if optional { value["optional"] = true }
            return value
        }
        let rules: [String: Any] = [
            "^.*": true,
            "^.*\\.lproj/": rule(1000, optional: true),
            "^.*\\.lproj/locversion.plist$": rule(1100, omit: true),
            "^Base\\.lproj/": rule(1010),
            "^version.plist$": true,
        ]
        let rules2: [String: Any] = [
            ".*\\.dSYM($|/)": rule(11),
            "^(.*/)?\\.DS_Store$": rule(2000, omit: true),
            "^.*": true,
            "^.*\\.lproj/": rule(1000, optional: true),
            "^.*\\.lproj/locversion.plist$": rule(1100, omit: true),
            "^Base\\.lproj/": rule(1010),
            "^Info\\.plist$": rule(20, omit: true),
            "^PkgInfo$": rule(20, omit: true),
            "^embedded\\.provisionprofile$": rule(20),
            "^version\\.plist$": rule(20),
        ]
        return try PropertyListSerialization.data(
            fromPropertyList: ["files": files, "files2": files2, "rules": rules, "rules2": rules2],
            format: .xml, options: 0)
    }
}

// MARK: - Mach-O files

private struct SigningRequest {
    var identifier: String
    var credentials: Credentials?
    var entitlements: [String: Any]?
    var infoPlist: Data?
    var resources: Data?
}

private enum CPU {
    static let x86: UInt32 = 7
    static let x86_64: UInt32 = 0x0100_0007
    static let arm: UInt32 = 12
    static let arm64: UInt32 = 0x0100_000C
    static let arm64_32: UInt32 = 0x0200_000C
    static let all: Set<UInt32> = [x86, x86_64, arm, arm64, arm64_32]
}

/// A slice ready to write: patched header and load commands, the untouched middle, then the
/// signature.
private struct SignedSlice {
    var prefix: Data
    var body: Data       // original bytes after the prefix, up to the signature
    var padding: Int     // zeros between the end of the original bytes and the signature
    var signature: Data  // already padded to the reserved size
    var count: Int { prefix.count + body.count + padding + signature.count }
}

private enum MachOFile {
    private struct FatArch {
        var cpuType: UInt32
        var cpuSubtype: UInt32
        var offset: Int
        var size: Int
        var align: UInt32
    }

    /// Whether this is a program or library for a CPU (not an object file, a GPU archive or a
    /// Java class that shares the universal magic).
    static func isSignable(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return false }
        if let fat = try? fatArchs(data) {
            return fat.archs.contains { isSignableSlice(data, at: $0.offset, size: $0.size) }
        }
        return isSignableSlice(data, at: 0, size: data.count)
    }

    private static func isSignableSlice(_ data: Data, at offset: Int, size: Int) -> Bool {
        guard size >= 32 else { return false }
        let header = [UInt8](data[data.startIndex + offset ..< data.startIndex + offset + 32])
        let magic = header.le32(0)
        guard magic == 0xFEED_FACF || magic == 0xFEED_FACE, CPU.all.contains(header.le32(4)) else { return false }
        return [2, 6, 8].contains(header.le32(12)) // MH_EXECUTE, MH_DYLIB, MH_BUNDLE
    }

    /// nil when the file isn't universal.
    private static func fatArchs(_ data: Data) throws -> (wide: Bool, archs: [FatArch])? {
        guard data.count >= 8 else { return nil }
        let start = [UInt8](data.prefix(8))
        let magic = start.be32(0)
        guard magic == 0xCAFE_BABE || magic == 0xCAFE_BABF else { return nil }
        let wide = magic == 0xCAFE_BABF
        let count = Int(start.be32(4))
        let stride = wide ? 32 : 20
        guard (1...30).contains(count), data.count >= 8 + count * stride else { return nil }
        let table = [UInt8](data.prefix(8 + count * stride))
        var archs: [FatArch] = []
        for index in 0..<count {
            let at = 8 + index * stride
            let offset = wide ? table.be64(at + 8) : UInt64(table.be32(at + 8))
            let size = wide ? table.be64(at + 16) : UInt64(table.be32(at + 12))
            let align = table.be32(at + (wide ? 24 : 16))
            guard offset <= UInt64(data.count), size <= UInt64(data.count) - offset, align <= 20 else {
                throw BTSignerError("The universal binary's table is damaged.")
            }
            archs.append(FatArch(cpuType: table.be32(at), cpuSubtype: table.be32(at + 4),
                                 offset: Int(offset), size: Int(size), align: align))
        }
        return (wide, archs)
    }

    static func sign(_ url: URL, _ request: SigningRequest) throws {
        let name = url.lastPathComponent
        do {
            let data = try Data(contentsOf: url, options: .alwaysMapped)
            var chunks: [Data] = []
            var total = 0
            func append(_ chunk: Data) {
                chunks.append(chunk)
                total += chunk.count
            }
            func append(_ slice: SignedSlice) {
                append(slice.prefix)
                append(slice.body)
                if slice.padding > 0 { append(Data(count: slice.padding)) }
                append(slice.signature)
            }

            if let fat = try fatArchs(data) {
                let signed = try fat.archs.map { arch in
                    try signSlice(data[data.startIndex + arch.offset ..< data.startIndex + arch.offset + arch.size],
                                  request)
                }
                let stride = fat.wide ? 32 : 20
                var table: [UInt8] = []
                table.appendBE32(fat.wide ? 0xCAFE_BABF : 0xCAFE_BABE)
                table.appendBE32(UInt32(fat.archs.count))
                var end = 8 + fat.archs.count * stride
                var offsets: [Int] = []
                for (arch, slice) in zip(fat.archs, signed) {
                    let offset = roundUp(end, 1 << Int(arch.align))
                    offsets.append(offset)
                    end = offset + slice.count
                    table.appendBE32(arch.cpuType)
                    table.appendBE32(arch.cpuSubtype)
                    if fat.wide {
                        table.appendBE64(UInt64(offset))
                        table.appendBE64(UInt64(slice.count))
                        table.appendBE32(arch.align)
                        table.appendBE32(0)
                    } else {
                        guard end <= Int(UInt32.max) else { throw BTSignerError("The universal binary is too large.") }
                        table.appendBE32(UInt32(offset))
                        table.appendBE32(UInt32(slice.count))
                        table.appendBE32(arch.align)
                    }
                }
                append(Data(table))
                for (offset, slice) in zip(offsets, signed) {
                    if offset > total { append(Data(count: offset - total)) }
                    append(slice)
                }
            } else {
                append(try signSlice(data, request))
            }
            try replace(url, with: chunks)
        } catch let error as BTSignerError {
            throw BTSignerError("\(name): \(error.message)")
        } catch {
            throw BTSignerError("\(name): \(error.localizedDescription)")
        }
    }

    /// Writes a new file and renames it over the old one: a new inode, so the kernel forgets any
    /// signature it cached for the old bytes.
    private static func replace(_ url: URL, with chunks: [Data]) throws {
        let manager = FileManager.default
        let permissions = (try manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0o755
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".btsign-" + UUID().uuidString)
        guard manager.createFile(atPath: temporary.path, contents: nil) else {
            throw BTSignerError("Couldn't write the signed file.")
        }
        defer { try? manager.removeItem(at: temporary) } // gone already after the rename
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            for chunk in chunks where !chunk.isEmpty { try handle.write(contentsOf: chunk) }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
        guard rename(temporary.path, url.path) == 0 else {
            throw BTSignerError("Couldn't replace the file (error \(errno)).")
        }
    }

    // MARK: One slice

    private struct Layout {
        var is64 = true
        var headerSize = 32
        var cpuType: UInt32 = 0
        var fileType: UInt32 = 0
        var commandCount: UInt32 = 0
        var commandBytes = 0
        var signatureCommand: Int?
        var signatureOffset = 0
        var linkeditCommand: Int?
        var linkeditOffset = 0
        var linkeditSize = 0
        var textOffset: UInt64 = 0
        var textSize: UInt64 = 0
        var firstContent = Int.max   // where section data starts: the load commands must end before
        var stringsEnd = 0
        var infoSection: Range<Int>?
    }

    private static func layout(of slice: Data) throws -> Layout {
        let damaged = BTSignerError("Not a Mach-O file, or its load commands are damaged.")
        guard slice.count >= 32 else { throw damaged }
        let header = [UInt8](slice.prefix(32))
        var layout = Layout()
        switch header.le32(0) {
        case 0xFEED_FACF: break
        case 0xFEED_FACE: layout.is64 = false; layout.headerSize = 28
        default: throw damaged
        }
        layout.cpuType = header.le32(4)
        layout.fileType = header.le32(12)
        layout.commandCount = header.le32(16)
        layout.commandBytes = Int(header.le32(20))
        guard layout.commandBytes <= slice.count - layout.headerSize, layout.commandBytes <= 16 << 20 else { throw damaged }
        let bytes = [UInt8](slice.prefix(layout.headerSize + layout.commandBytes))

        var at = layout.headerSize
        for _ in 0..<layout.commandCount {
            guard at + 8 <= bytes.count else { throw damaged }
            let command = bytes.le32(at)
            let size = Int(bytes.le32(at + 4))
            guard size >= 8, size <= bytes.count - at else { throw damaged }
            switch command {
            case 0x19, 0x1: // LC_SEGMENT_64, LC_SEGMENT
                let wide = command == 0x19
                let fixed = wide ? 72 : 56, sectionSize = wide ? 80 : 68
                guard size >= fixed else { throw damaged }
                let segment = bytes.name(at + 8)
                let fileOffset = wide ? bytes.le64(at + 40) : UInt64(bytes.le32(at + 32))
                let fileSize = wide ? bytes.le64(at + 48) : UInt64(bytes.le32(at + 36))
                guard fileOffset <= UInt64(slice.count), fileSize <= UInt64(slice.count) - fileOffset else {
                    throw BTSignerError("A segment reaches past the end of the file.")
                }
                if segment == "__TEXT" {
                    layout.textOffset = fileOffset
                    layout.textSize = fileSize
                }
                if segment == "__LINKEDIT" {
                    layout.linkeditCommand = at
                    layout.linkeditOffset = Int(fileOffset)
                    layout.linkeditSize = Int(fileSize)
                }
                if fileOffset > 0 && fileSize > 0 { layout.firstContent = min(layout.firstContent, Int(fileOffset)) }
                let sections = Int(bytes.le32(at + (wide ? 64 : 48)))
                guard sections <= (size - fixed) / sectionSize else { throw damaged }
                for index in 0..<sections {
                    let section = at + fixed + index * sectionSize
                    let length = wide ? bytes.le64(section + 40) : UInt64(bytes.le32(section + 36))
                    let offset = Int(bytes.le32(section + (wide ? 48 : 40)))
                    guard offset > 0, length > 0 else { continue }
                    layout.firstContent = min(layout.firstContent, offset)
                    if segment == "__TEXT", bytes.name(section) == "__info_plist",
                       offset <= slice.count, length <= UInt64(slice.count - offset) {
                        layout.infoSection = offset ..< offset + Int(length)
                    }
                }
            case 0x1D: // LC_CODE_SIGNATURE
                guard size >= 16 else { throw damaged }
                layout.signatureCommand = at
                layout.signatureOffset = Int(bytes.le32(at + 8))
            case 0x2: // LC_SYMTAB
                guard size >= 24 else { throw damaged }
                layout.stringsEnd = Int(bytes.le32(at + 16)) + Int(bytes.le32(at + 20))
            default:
                break
            }
            at += size
        }
        return layout
    }

    private static func signSlice(_ slice: Data, _ request: SigningRequest) throws -> SignedSlice {
        var layout = try layout(of: slice)
        guard let linkedit = layout.linkeditCommand else {
            throw BTSignerError("No __LINKEDIT segment to hold a signature.")
        }

        // Where the signature goes: over the old one, or right after __LINKEDIT.
        let codeEnd: Int
        if layout.signatureCommand != nil {
            codeEnd = layout.signatureOffset
            guard codeEnd >= layout.linkeditOffset, codeEnd <= slice.count, codeEnd >= layout.stringsEnd else {
                throw BTSignerError("The old signature isn't at the end of the file.")
            }
        } else {
            codeEnd = layout.linkeditOffset + layout.linkeditSize
            guard codeEnd >= layout.stringsEnd else { throw BTSignerError("The file is damaged (__LINKEDIT).") }
        }
        let codeLimit = roundUp(codeEnd, 16)
        guard codeLimit <= Int(UInt32.max) else { throw BTSignerError("The file is too large to sign.") }

        let insert = layout.signatureCommand == nil
        let commandsEnd = layout.headerSize + layout.commandBytes
        if insert, commandsEnd + 16 > min(layout.firstContent, codeEnd) {
            throw BTSignerError("No room for a code signature load command (the header is full).")
        }

        let plan = try SignaturePlan(request: request, layout: (layout.textOffset, layout.textSize, layout.fileType),
                                     codeLimit: codeLimit,
                                     embeddedInfo: layout.infoSection.map {
                                         Data(slice[slice.startIndex + $0.lowerBound ..< slice.startIndex + $0.upperBound])
                                     })
        let reserved = plan.reservedSize

        // Patch the header and load commands (they're part of what gets hashed).
        let prefixCount = commandsEnd + (insert ? 16 : 0)
        var prefix = [UInt8](slice.prefix(prefixCount))
        if insert {
            layout.signatureCommand = commandsEnd
            prefix.putLE32(0x1D, commandsEnd)
            prefix.putLE32(16, commandsEnd + 4)
            prefix.putLE32(layout.commandCount + 1, 16)
            prefix.putLE32(UInt32(layout.commandBytes + 16), 20)
        }
        let command = layout.signatureCommand!
        prefix.putLE32(UInt32(codeLimit), command + 8)
        prefix.putLE32(UInt32(reserved), command + 12)
        let linkeditSize = codeLimit + reserved - layout.linkeditOffset
        let segmentAlignment = (layout.cpuType == CPU.x86 || layout.cpuType == CPU.x86_64) ? 0x1000 : 0x4000
        let virtualSize = roundUp(linkeditSize, segmentAlignment)
        if layout.is64 {
            prefix.putLE64(UInt64(virtualSize), linkedit + 32)
            prefix.putLE64(UInt64(linkeditSize), linkedit + 48)
        } else {
            prefix.putLE32(UInt32(virtualSize), linkedit + 28)
            prefix.putLE32(UInt32(linkeditSize), linkedit + 36)
        }

        let patched = Data(prefix)
        let bodyEnd = max(prefixCount, min(codeLimit, slice.count))
        let body = slice[slice.startIndex + prefixCount ..< slice.startIndex + bodyEnd]
        let padding = codeLimit - bodyEnd
        var signature = try plan.build(prefix: patched, body: body, padding: padding)
        guard signature.count <= reserved else { throw BTSignerError("The signature outgrew its space.") }
        signature.append(Data(count: reserved - signature.count))
        return SignedSlice(prefix: patched, body: body, padding: padding, signature: signature)
    }
}

// MARK: - The signature

/// The memory the page hashing works on; each page writes only its own two digests.
private struct PageBuffers: @unchecked Sendable {
    let parts: [UnsafeRawBufferPointer]   // the patched prefix, then the original bytes after it
    let zeros: UnsafeRawBufferPointer     // for the padding before the signature
    let sha1: UnsafeMutableRawBufferPointer
    let sha256: UnsafeMutableRawBufferPointer

    func hash(_ page: Int, _ range: Range<Int>) {
        var one = Insecure.SHA1()
        var two = SHA256()
        var base = 0
        for part in parts {
            let low = max(range.lowerBound, base), high = min(range.upperBound, base + part.count)
            if low < high {
                let piece = UnsafeRawBufferPointer(rebasing: part[low - base ..< high - base])
                one.update(bufferPointer: piece)
                two.update(bufferPointer: piece)
            }
            base += part.count
        }
        if range.upperBound > base {
            let piece = UnsafeRawBufferPointer(rebasing: zeros[0 ..< range.upperBound - max(range.lowerBound, base)])
            one.update(bufferPointer: piece)
            two.update(bufferPointer: piece)
        }
        one.finalize().withUnsafeBytes {
            UnsafeMutableRawBufferPointer(rebasing: sha1[page * 20 ..< (page + 1) * 20]).copyMemory(from: $0)
        }
        two.finalize().withUnsafeBytes {
            UnsafeMutableRawBufferPointer(rebasing: sha256[page * 32 ..< (page + 1) * 32]).copyMemory(from: $0)
        }
    }
}

private struct SignaturePlan {
    private static let pageSize = 4096

    private let request: SigningRequest
    private let textOffset: UInt64
    private let textSize: UInt64
    private let executableSegmentFlags: UInt64
    private let codeLimit: Int
    private let infoHash: Data?
    private var requirements: Data
    private var entitlementsXML: Data?
    private var entitlementsDER: Data?

    init(request: SigningRequest, layout: (textOffset: UInt64, textSize: UInt64, fileType: UInt32),
         codeLimit: Int, embeddedInfo: Data?) throws {
        self.request = request
        self.codeLimit = codeLimit
        textOffset = layout.textOffset
        textSize = layout.textSize
        infoHash = request.infoPlist ?? embeddedInfo

        // An empty requirement set.
        requirements = blob(0xFADE_0C01, Data([0, 0, 0, 0]))

        var flags: UInt64 = layout.fileType == 2 ? 0x1 : 0 // CS_EXECSEG_MAIN_BINARY
        if let entitlements = request.entitlements, !entitlements.isEmpty {
            let xml = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
            entitlementsXML = blob(0xFADE_7171, xml)
            entitlementsDER = blob(0xFADE_7172, try DER.entitlements(entitlements))
            if layout.fileType == 2, (entitlements["get-task-allow"] as? Bool) == true {
                flags |= 0x10 // CS_EXECSEG_ALLOW_UNSIGNED
            }
        }
        executableSegmentFlags = flags
    }

    private var teamID: String? { request.credentials?.team }
    private var codeSlots: Int { (codeLimit + Self.pageSize - 1) / Self.pageSize }
    private var specialSlots: Int {
        if entitlementsDER != nil { return 7 }
        return request.resources != nil ? 3 : 2
    }

    /// Room to leave in the file: the exact size of everything but the CMS, which gets a margin.
    var reservedSize: Int {
        let names = request.identifier.utf8.count + (teamID?.utf8.count ?? 0) + 2
        var size = 12 + 6 * 8
        for hashSize in [20, 32] { size += 88 + names + (specialSlots + codeSlots) * hashSize }
        size += requirements.count + (entitlementsXML?.count ?? 0) + (entitlementsDER?.count ?? 0) + 8
        if let credentials = request.credentials {
            size += credentials.certificates.reduce(0) { $0 + $1.count } + 2 * credentials.issuer.count + 4096
        }
        return roundUp(size + 512, 16)
    }

    func build(prefix: Data, body: Data, padding: Int) throws -> Data {
        let (sha1Pages, sha256Pages) = hashPages(prefix: prefix, body: body, padding: padding)
        let sha1Directory = codeDirectory(.sha1, pages: sha1Pages)
        let sha256Directory = codeDirectory(.sha256, pages: sha256Pages)

        var blobs: [(slot: UInt32, data: Data)] = [(0, sha1Directory), (2, requirements)]
        if let entitlementsXML { blobs.append((5, entitlementsXML)) }
        if let entitlementsDER { blobs.append((7, entitlementsDER)) }
        blobs.append((0x1000, sha256Directory))
        let cms = try request.credentials.map {
            try CMS.sign(sha1Directory: sha1Directory, sha256Directory: sha256Directory, with: $0)
        } ?? Data()
        blobs.append((0x10000, blob(0xFADE_0B01, cms)))

        var offset = 12 + blobs.count * 8
        var header: [UInt8] = []
        header.appendBE32(0xFADE_0CC0)
        header.appendBE32(UInt32(offset + blobs.reduce(0) { $0 + $1.data.count }))
        header.appendBE32(UInt32(blobs.count))
        for entry in blobs {
            header.appendBE32(entry.slot)
            header.appendBE32(UInt32(offset))
            offset += entry.data.count
        }
        var superBlob = Data(header)
        for entry in blobs { superBlob.append(entry.data) }
        return superBlob
    }

    /// SHA-1 and SHA-256 of every 4 KiB page up to the signature, spread over the cores.
    private func hashPages(prefix: Data, body: Data, padding: Int) -> ([UInt8], [UInt8]) {
        let count = codeSlots
        let limit = codeLimit
        var sha1 = [UInt8](repeating: 0, count: count * 20)
        var sha256 = [UInt8](repeating: 0, count: count * 32)
        let zeros = [UInt8](repeating: 0, count: Self.pageSize)

        prefix.withUnsafeBytes { first in
            body.withUnsafeBytes { second in
                zeros.withUnsafeBytes { third in
                    sha1.withUnsafeMutableBytes { out1 in
                        sha256.withUnsafeMutableBytes { out256 in
                            let pages = PageBuffers(parts: [first, second], zeros: third, sha1: out1, sha256: out256)
                            let perTask = 256
                            DispatchQueue.concurrentPerform(iterations: (count + perTask - 1) / perTask) { task in
                                for page in task * perTask ..< min(count, (task + 1) * perTask) {
                                    let start = page * Self.pageSize
                                    pages.hash(page, start ..< min(start + Self.pageSize, limit))
                                }
                            }
                        }
                    }
                }
            }
        }
        return (sha1, sha256)
    }

    private enum HashKind {
        case sha1, sha256
        var type: UInt8 { self == .sha1 ? 1 : 2 }
        var size: Int { self == .sha1 ? 20 : 32 }
        func hash(_ data: Data) -> Data {
            self == .sha1 ? Data(Insecure.SHA1.hash(data: data)) : Data(SHA256.hash(data: data))
        }
    }

    /// Version 0x20400 (with the executable segment fields).
    private func codeDirectory(_ kind: HashKind, pages: [UInt8]) -> Data {
        let headerSize = 88
        let identifier: [UInt8] = Array(request.identifier.utf8) + [0]
        var team: [UInt8] = []
        if let teamID { team = Array(teamID.utf8) + [0] }
        let special = specialSlots
        let hashOffset = headerSize + identifier.count + team.count + special * kind.size
        let length = hashOffset + pages.count

        var out: [UInt8] = []
        out.reserveCapacity(length)
        out.appendBE32(0xFADE_0C02)
        out.appendBE32(UInt32(length))
        out.appendBE32(0x20400)
        out.appendBE32(request.credentials == nil ? 0x2 : 0) // CS_ADHOC
        out.appendBE32(UInt32(hashOffset))
        out.appendBE32(UInt32(headerSize))
        out.appendBE32(UInt32(special))
        out.appendBE32(UInt32(codeSlots))
        out.appendBE32(UInt32(codeLimit))
        out.append(contentsOf: [UInt8(kind.size), kind.type, 0, 12]) // platform 0, 4 KiB pages
        out.appendBE32(0) // spare2
        out.appendBE32(0) // scatterOffset
        out.appendBE32(team.isEmpty ? 0 : UInt32(headerSize + identifier.count))
        out.appendBE32(0) // spare3
        out.appendBE64(0) // codeLimit64
        out.appendBE64(textOffset)
        out.appendBE64(textSize)
        out.appendBE64(executableSegmentFlags)
        out.append(contentsOf: identifier)
        out.append(contentsOf: team)

        // Special slots are stored before the code hashes, highest number first.
        let contents: [Int: Data?] = [1: infoHash, 2: requirements, 3: request.resources,
                                      5: entitlementsXML, 7: entitlementsDER]
        for slot in stride(from: special, through: 1, by: -1) {
            if let data = contents[slot] ?? nil {
                out.append(contentsOf: kind.hash(data))
            } else {
                out.append(contentsOf: [UInt8](repeating: 0, count: kind.size))
            }
        }
        out.append(contentsOf: pages)
        return Data(out)
    }
}

private func blob(_ magic: UInt32, _ payload: Data) -> Data {
    var header: [UInt8] = []
    header.appendBE32(magic)
    header.appendBE32(UInt32(payload.count + 8))
    return Data(header) + payload
}

private func roundUp(_ value: Int, _ alignment: Int) -> Int {
    (value + alignment - 1) / alignment * alignment
}

// MARK: - Certificate and CMS

private struct Credentials {
    let key: SecKey
    let certificates: [Data]   // the signer first, then Apple's intermediate and root
    let issuer: Data           // DER Name, as in the certificate
    let serial: Data           // DER INTEGER, as in the certificate
    let team: String?

    init(_ identity: SecIdentity) throws {
        var certificate: SecCertificate?
        var key: SecKey?
        var status = SecIdentityCopyCertificate(identity, &certificate)
        guard status == errSecSuccess, let certificate else {
            throw BTSignerError("The certificate couldn't be read (error \(status)).")
        }
        status = SecIdentityCopyPrivateKey(identity, &key)
        guard status == errSecSuccess, let key else {
            throw BTSignerError("The certificate's private key couldn't be read (error \(status)).")
        }
        guard SecKeyIsAlgorithmSupported(key, .sign, .rsaSignatureMessagePKCS1v15SHA256) else {
            throw BTSignerError("Only RSA signing certificates are supported.")
        }
        self.key = key

        let der = SecCertificateCopyData(certificate) as Data
        let damaged = BTSignerError("The certificate couldn't be parsed.")
        guard let outer = DER.read([UInt8](der)).first, let body = DER.read(outer.content).first else { throw damaged }
        var fields = DER.read(body.content)
        if fields.first?.tag == 0xA0 { fields.removeFirst() } // version
        // serial, signature algorithm, issuer, validity, subject
        guard fields.count >= 5 else { throw damaged }
        serial = Data(fields[0].raw)
        issuer = Data(fields[2].raw)

        var team: String?
        for set in DER.read(fields[4].content) {
            for attribute in DER.read(set.content) {
                let pair = DER.read(attribute.content)
                if pair.count == 2, pair[0].raw == [UInt8](DER.oid("2.5.4.11")) { // organizationalUnitName
                    team = String(bytes: pair[1].content, encoding: .utf8)
                }
            }
        }
        self.team = team
        certificates = [der] + [AppleCertificates.wwdrG3, AppleCertificates.root].compactMap {
            Data(base64Encoded: $0, options: .ignoreUnknownCharacters)
        }
    }
}

/// A detached PKCS#7 SignedData over the SHA-1 CodeDirectory, with Apple's CDHash attributes.
private enum CMS {
    static func sign(sha1Directory: Data, sha256Directory: Data, with credentials: Credentials) throws -> Data {
        let data = DER.oid("1.2.840.113549.1.7.1")
        let sha256 = DER.sequence(DER.oid("2.16.840.1.101.3.4.2.1"), DER.null)
        let sha1Hash = Data(Insecure.SHA1.hash(data: sha1Directory))
        let sha256Hash = Data(SHA256.hash(data: sha256Directory))

        let hashList = try PropertyListSerialization.data(
            fromPropertyList: ["cdhashes": [sha1Hash, Data(sha256Hash.prefix(20))]], format: .xml, options: 0)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyMMddHHmmss'Z'"

        func attribute(_ type: String, _ values: [Data]) -> Data {
            DER.sequence(DER.oid(type), DER.set(values))
        }
        let attributes = DER.sorted([
            attribute("1.2.840.113549.1.9.3", [data]), // contentType
            attribute("1.2.840.113549.1.9.5", [DER.tlv(0x17, Data(formatter.string(from: Date()).utf8))]),
            attribute("1.2.840.113549.1.9.4", [DER.octets(Data(SHA256.hash(data: sha1Directory)))]),
            attribute("1.2.840.113635.100.9.1", [DER.octets(hashList)]),
            attribute("1.2.840.113635.100.9.2", [
                DER.sequence(DER.oid("1.3.14.3.2.26"), DER.octets(sha1Hash)),
                DER.sequence(DER.oid("2.16.840.1.101.3.4.2.1"), DER.octets(sha256Hash)),
            ]),
        ])

        // The attributes are signed as a SET, and stored with the context tag [0].
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            credentials.key, .rsaSignatureMessagePKCS1v15SHA256, DER.tlv(0x31, attributes) as CFData, &error
        ) as Data? else {
            let reason = error?.takeRetainedValue().localizedDescription ?? "unknown error"
            throw BTSignerError("The certificate's key couldn't sign: \(reason)")
        }

        let signerInfo = DER.sequence(
            DER.integer(1),
            DER.sequence(credentials.issuer, credentials.serial),
            sha256,
            DER.tlv(0xA0, attributes),
            DER.sequence(DER.oid("1.2.840.113549.1.1.1"), DER.null), // rsaEncryption
            DER.octets(signature))
        let signedData = DER.sequence(
            DER.integer(1),
            DER.set([sha256]),
            DER.sequence(data), // detached: no content
            DER.tlv(0xA0, credentials.certificates.reduce(into: Data()) { $0.append($1) }),
            DER.set([signerInfo]))
        return DER.sequence(DER.oid("1.2.840.113549.1.7.2"), DER.tlv(0xA0, signedData))
    }
}

// MARK: - DER

private enum DER {
    struct Node {
        var tag: UInt8
        var raw: [UInt8]      // tag, length and content
        var content: [UInt8]
    }

    /// The elements one after another in `bytes`; stops at the first malformed one.
    static func read(_ bytes: [UInt8]) -> [Node] {
        var nodes: [Node] = []
        var at = 0
        while at + 2 <= bytes.count {
            var length = Int(bytes[at + 1])
            var start = at + 2
            if length & 0x80 != 0 {
                let extra = length & 0x7F
                guard (1...4).contains(extra), start + extra <= bytes.count else { break }
                length = bytes[start ..< start + extra].reduce(0) { $0 << 8 | Int($1) }
                start += extra
            }
            guard length <= bytes.count - start else { break }
            nodes.append(Node(tag: bytes[at], raw: Array(bytes[at ..< start + length]),
                              content: Array(bytes[start ..< start + length])))
            at = start + length
        }
        return nodes
    }

    static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        var out = Data([tag])
        if content.count < 128 {
            out.append(UInt8(content.count))
        } else {
            var length: [UInt8] = []
            var rest = content.count
            while rest > 0 {
                length.insert(UInt8(rest & 0xFF), at: 0)
                rest >>= 8
            }
            out.append(0x80 | UInt8(length.count))
            out.append(contentsOf: length)
        }
        out.append(content)
        return out
    }

    static let null = Data([0x05, 0x00])

    static func sequence(_ parts: Data...) -> Data {
        tlv(0x30, parts.reduce(into: Data()) { $0.append($1) })
    }

    /// DER's order for the members of a SET OF, joined.
    static func sorted(_ parts: [Data]) -> Data {
        parts.sorted { $0.lexicographicallyPrecedes($1) }.reduce(into: Data()) { $0.append($1) }
    }

    static func set(_ parts: [Data]) -> Data { tlv(0x31, sorted(parts)) }
    static func octets(_ data: Data) -> Data { tlv(0x04, data) }
    static func utf8(_ string: String) -> Data { tlv(0x0C, Data(string.utf8)) }

    static func integer(_ value: Int64) -> Data {
        var bytes = withUnsafeBytes(of: value.bigEndian) { Array($0) }
        while bytes.count > 1,
              (bytes[0] == 0 && bytes[1] & 0x80 == 0) || (bytes[0] == 0xFF && bytes[1] & 0x80 != 0) {
            bytes.removeFirst()
        }
        return tlv(0x02, Data(bytes))
    }

    static func oid(_ dotted: String) -> Data {
        let parts = dotted.split(separator: ".").compactMap { UInt64($0) }
        var out = [UInt8(parts[0] * 40 + parts[1])]
        for part in parts.dropFirst(2) {
            var group = [UInt8(part & 0x7F)]
            var rest = part >> 7
            while rest > 0 {
                group.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
                rest >>= 7
            }
            out.append(contentsOf: group)
        }
        return tlv(0x06, Data(out))
    }

    /// Entitlements as iOS 15 and later read them: [APPLICATION 16] { 1, dictionary }, where a
    /// dictionary is [16] of (key, value) sequences sorted by key.
    static func entitlements(_ dictionary: [String: Any]) throws -> Data {
        tlv(0x70, integer(1) + (try value(dictionary)))
    }

    private static func value(_ value: Any) throws -> Data {
        let object = value as AnyObject
        if CFGetTypeID(object) == CFBooleanGetTypeID() {
            return tlv(0x01, Data([(object as? Bool) == true ? 0xFF : 0x00]))
        }
        if let number = object as? NSNumber, !CFNumberIsFloatType(number) {
            return integer(number.int64Value)
        }
        if let string = value as? String { return utf8(string) }
        if let array = value as? [Any] {
            return tlv(0x30, try array.reduce(into: Data()) { $0.append(try self.value($1)) })
        }
        if let dictionary = value as? [String: Any] {
            let keys = dictionary.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            return tlv(0xB0, try keys.reduce(into: Data()) {
                $0.append(sequence(utf8($1), try self.value(dictionary[$1]!)))
            })
        }
        throw BTSignerError("An entitlement has a type that can't be signed (only text, numbers, yes/no, lists and dictionaries).")
    }
}

// MARK: - Bytes

private extension [UInt8] {
    func le32(_ at: Int) -> UInt32 {
        UInt32(self[at]) | UInt32(self[at + 1]) << 8 | UInt32(self[at + 2]) << 16 | UInt32(self[at + 3]) << 24
    }
    func le64(_ at: Int) -> UInt64 { UInt64(le32(at)) | UInt64(le32(at + 4)) << 32 }
    func be32(_ at: Int) -> UInt32 { le32(at).byteSwapped }
    func be64(_ at: Int) -> UInt64 { UInt64(be32(at)) << 32 | UInt64(be32(at + 4)) }
    /// A 16-byte segment or section name.
    func name(_ at: Int) -> String {
        String(decoding: self[at ..< at + 16].prefix { $0 != 0 }, as: UTF8.self)
    }
    mutating func putLE32(_ value: UInt32, _ at: Int) {
        for index in 0..<4 { self[at + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
    }
    mutating func putLE64(_ value: UInt64, _ at: Int) {
        putLE32(UInt32(truncatingIfNeeded: value), at)
        putLE32(UInt32(truncatingIfNeeded: value >> 32), at + 4)
    }
    mutating func appendBE32(_ value: UInt32) {
        for shift in [24, 16, 8, 0] { append(UInt8(truncatingIfNeeded: value >> shift)) }
    }
    mutating func appendBE64(_ value: UInt64) {
        appendBE32(UInt32(truncatingIfNeeded: value >> 32))
        appendBE32(UInt32(truncatingIfNeeded: value))
    }
}

// MARK: - Apple's certificates

/// Public certificates, so a signature carries its chain: Apple Worldwide Developer Relations G3
/// (which issues development certificates) and the Apple Root CA.
private enum AppleCertificates {
    static let wwdrG3 = """
    MIIEUTCCAzmgAwIBAgIQfK9pCiW3Of57m0R6wXjF7jANBgkqhkiG9w0BAQsFADBiMQswCQYDVQQGEwJVUzETMBEGA1UEChMKQXBw
    bGUgSW5jLjEmMCQGA1UECxMdQXBwbGUgQ2VydGlmaWNhdGlvbiBBdXRob3JpdHkxFjAUBgNVBAMTDUFwcGxlIFJvb3QgQ0EwHhcN
    MjAwMjE5MTgxMzQ3WhcNMzAwMjIwMDAwMDAwWjB1MUQwQgYDVQQDDDtBcHBsZSBXb3JsZHdpZGUgRGV2ZWxvcGVyIFJlbGF0aW9u
    cyBDZXJ0aWZpY2F0aW9uIEF1dGhvcml0eTELMAkGA1UECwwCRzMxEzARBgNVBAoMCkFwcGxlIEluYy4xCzAJBgNVBAYTAlVTMIIB
    IjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA2PWJ/KhZC4fHTJEuLVaQ03gdpDDppUjvC0O/LYT7JF1FG+XrWTYSXFRknmxi
    LbTGl8rMPPbWBpH85QKmHGq0edVny6zpPwcR4YS8Rx1mjjmi6LRJ7TrS4RBgeo6TjMrA2gzAg9Dj+ZHWp4zIwXPirkbRYp2SqJBg
    N31ols2N4Pyb+ni743uvLRfdW/6AWSN1F7gSwe0b5TTO/iK1nkmw5VW/j4SiPKi6xYaVFuQAyZ8D0MyzOhZ71gVcnetHrg21LYwO
    aU1A0EtMOwSejSGxrC5DVDDOwYqGlJhL32oNP/77HK6XF8J4CjDgXx9UO0m3JQAaN4LSVpelUkl8YDib7wIDAQABo4HvMIHsMBIG
    A1UdEwEB/wQIMAYBAf8CAQAwHwYDVR0jBBgwFoAUK9BpR5R2Cf70a40uQKb3R01/CF4wRAYIKwYBBQUHAQEEODA2MDQGCCsGAQUF
    BzABhihodHRwOi8vb2NzcC5hcHBsZS5jb20vb2NzcDAzLWFwcGxlcm9vdGNhMC4GA1UdHwQnMCUwI6AhoB+GHWh0dHA6Ly9jcmwu
    YXBwbGUuY29tL3Jvb3QuY3JsMB0GA1UdDgQWBBQJ/sAVkPmvZAqSErkmKGMMl+ynsjAOBgNVHQ8BAf8EBAMCAQYwEAYKKoZIhvdj
    ZAYCAQQCBQAwDQYJKoZIhvcNAQELBQADggEBAK1lE+j24IF3RAJHQr5fpTkg6mKp/cWQyXMT1Z6b0KoPjY3L7QHPbChAW8dVJEH4
    /M/BtSPp3Ozxb8qAHXfCxGFJJWevD8o5Ja3T43rMMygNDi6hV0Bz+uZcrgZRKe3jhQxPYdwyFot30ETKXXIDMUacrptAGvr04NM+
    +i+MZp+XxFRZ79JI9AeZSWBZGcfdlNHAwWx/eCHvDOs7bJmCS1JgOLU5gm3sUjFTvg+RTElJdI+mUcuER04ddSduvfnSXPN/wmwL
    CTbiZOTCNwMUGdXqapSqqdv+9poIZ4vvK7iqF0mDr8/LvOnP6pVxsLRFoszlh6oKw0E6eVzaUDSdlTs=
    """

    static let root = """
    MIIEuzCCA6OgAwIBAgIBAjANBgkqhkiG9w0BAQUFADBiMQswCQYDVQQGEwJVUzETMBEGA1UEChMKQXBwbGUgSW5jLjEmMCQGA1UE
    CxMdQXBwbGUgQ2VydGlmaWNhdGlvbiBBdXRob3JpdHkxFjAUBgNVBAMTDUFwcGxlIFJvb3QgQ0EwHhcNMDYwNDI1MjE0MDM2WhcN
    MzUwMjA5MjE0MDM2WjBiMQswCQYDVQQGEwJVUzETMBEGA1UEChMKQXBwbGUgSW5jLjEmMCQGA1UECxMdQXBwbGUgQ2VydGlmaWNh
    dGlvbiBBdXRob3JpdHkxFjAUBgNVBAMTDUFwcGxlIFJvb3QgQ0EwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQDkkakJ
    H5HbHkdQ6wXtXnmELes2oldMVeyLGYne+Uts9QerIjAC6Bg++FAJ039BqJj50cpmnCRrEdCju+QbKsMflZ56DKRHi1vUFjczy8QP
    Tc4UadHJGXL1XQ7Vf1+b8iUDulWPTV0N8WQ1IxVLFVkds5T39pyez1C6wVhQZ48ItCD3y6wsIG9wtj8BMIy3Q88PnT3zK0koGsj+
    zrW5DtleHNbLPbU6rfQPDgCSC7EhFi501TwN22IWq6NxkkdTVcGvL0Gz+PvjcM3mo0xFfh9Ma1CWQYnEdGILEINBhzOKgbEwWOxa
    BDKMaLOPHd5lc/9nXmW8Sdh2nzMUZaF3lMktAgMBAAGjggF6MIIBdjAOBgNVHQ8BAf8EBAMCAQYwDwYDVR0TAQH/BAUwAwEB/zAd
    BgNVHQ4EFgQUK9BpR5R2Cf70a40uQKb3R01/CF4wHwYDVR0jBBgwFoAUK9BpR5R2Cf70a40uQKb3R01/CF4wggERBgNVHSAEggEI
    MIIBBDCCAQAGCSqGSIb3Y2QFATCB8jAqBggrBgEFBQcCARYeaHR0cHM6Ly93d3cuYXBwbGUuY29tL2FwcGxlY2EvMIHDBggrBgEF
    BQcCAjCBthqBs1JlbGlhbmNlIG9uIHRoaXMgY2VydGlmaWNhdGUgYnkgYW55IHBhcnR5IGFzc3VtZXMgYWNjZXB0YW5jZSBvZiB0
    aGUgdGhlbiBhcHBsaWNhYmxlIHN0YW5kYXJkIHRlcm1zIGFuZCBjb25kaXRpb25zIG9mIHVzZSwgY2VydGlmaWNhdGUgcG9saWN5
    IGFuZCBjZXJ0aWZpY2F0aW9uIHByYWN0aWNlIHN0YXRlbWVudHMuMA0GCSqGSIb3DQEBBQUAA4IBAQBcNplMLXi37Yyb3PN3m/J2
    0ncwT8EfhYOFG5k9RzfyqZtAjizUsZAS2L70c5vu0mQPy3lPNNiiPvl4/2vIB+x9OYOLUyDTOMSxv5pPCmv/K/xZpwUJfBdAVhEe
    dNO3iyM7R6PVbyTi69G3cN8PReEnyvFteO3ntRcXqNx+IjXKJdXZD9Zr1KIkIxH3oayPc4FgxhtbCS+SsvhESPBgOJ4V9T0mZyCK
    M2r3DYLP3uujL/lTaltkwGMzd/c6ByxW69oPIQ7aunMZT7XZNn/Bh1XZp5m5MkL72NVxnn6hUrcbvZNCJBIqxw8dtk2cXmPIS4AX
    UKqK1drk/NAJBzewdXUh
    """
}
