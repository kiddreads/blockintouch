// Drives BTSwiftSigner for run.sh, and reads signatures back with its own parser (not the signer's).
//
//   harness sign-file|sign-bundle [--p12 file] [--identifier id] [--entitlements plist] <path>
//   harness dlopen <library> <symbol>      calls int symbol(void) and exits with its result
//   harness dump <mach-o> <folder>         writes the signature's blobs of each slice

import Foundation
import Security

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// The test certificate, kept in memory only so nothing is added to a keychain.
func identity(p12: String) -> SecIdentity {
    guard let data = FileManager.default.contents(atPath: p12) else { fail("can't read \(p12)") }
    guard #available(macOS 15.0, *) else { fail("identity tests need macOS 15 or later") }
    let options: [String: Any] = [kSecImportExportPassphrase as String: "test",
                                  kSecImportToMemoryOnly as String: true]
    var items: CFArray?
    let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
    guard status == errSecSuccess, let list = items as? [[String: Any]],
          let value = list.first?[kSecImportItemIdentity as String]
    else { fail("SecPKCS12Import failed (\(status))") }
    return value as! SecIdentity
}

func sign(bundle: Bool, _ arguments: [String]) {
    var rest = arguments
    var signer: SecIdentity?
    var identifier: String?
    var entitlements: [String: Any]?
    while rest.count > 2 {
        let option = rest.removeFirst(), value = rest.removeFirst()
        switch option {
        case "--p12": signer = identity(p12: value)
        case "--identifier": identifier = value
        case "--entitlements":
            entitlements = NSDictionary(contentsOfFile: value) as? [String: Any]
            if entitlements == nil { fail("can't read \(value)") }
        default: fail("unknown option \(option)")
        }
    }
    guard rest.count == 1 else { fail("one path expected") }
    let url = URL(fileURLWithPath: rest[0])
    let start = Date()
    do {
        if bundle {
            try BTSwiftSigner.signBundle(at: url, identity: signer, identifier: identifier, entitlements: entitlements)
        } else {
            try BTSwiftSigner.signFile(at: url, identity: signer, identifier: identifier, entitlements: entitlements)
        }
    } catch {
        fail("signing failed: \(error.localizedDescription)")
    }
    print(String(format: "signed in %.3f s", Date().timeIntervalSince(start)))
}

func dump(_ path: String, into folder: String) {
    guard let file = FileManager.default.contents(atPath: path) else { fail("can't read \(path)") }
    let bytes = [UInt8](file)
    func be(_ at: Int) -> Int { bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
    func le(_ at: Int) -> Int { be(at).byteSwapped32 }

    var slices = [0]
    if be(0) == 0xCAFE_BABE { slices = (0..<be(4)).map { be(8 + $0 * 20 + 8) } }
    for (index, base) in slices.enumerated() {
        var at = base + 32
        var signature: Int?
        for _ in 0..<le(base + 16) {
            if le(at) == 0x1D { signature = base + le(at + 8) }
            at += le(at + 4)
        }
        guard let start = signature, be(start) == 0xFADE_0CC0 else { fail("slice \(index): no signature") }
        for entry in 0..<be(start + 8) {
            let slot = be(start + 12 + entry * 8), offset = start + be(start + 16 + entry * 8)
            var blob = Data(bytes[offset..<offset + be(offset + 4)])
            if slot == 0x10000 { blob = blob.dropFirst(8) } // the CMS without its wrapper
            let name = "\(folder)/\(index)-slot\(String(slot, radix: 16))"
            guard FileManager.default.createFile(atPath: name, contents: blob) else { fail("can't write \(name)") }
        }
    }
}

extension Int {
    var byteSwapped32: Int { Int(UInt32(truncatingIfNeeded: self).byteSwapped) }
}

var arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.isEmpty ? "" : arguments.removeFirst()
switch command {
case "sign-file": sign(bundle: false, arguments)
case "sign-bundle": sign(bundle: true, arguments)
case "dlopen":
    guard arguments.count == 2 else { fail("usage: dlopen <library> <symbol>") }
    guard let handle = dlopen(arguments[0], RTLD_NOW) else { fail("dlopen: \(String(cString: dlerror()))") }
    guard let symbol = dlsym(handle, arguments[1]) else { fail("no symbol \(arguments[1])") }
    exit(unsafeBitCast(symbol, to: (@convention(c) () -> Int32).self)())
case "dump":
    guard arguments.count == 2 else { fail("usage: dump <mach-o> <folder>") }
    dump(arguments[0], into: arguments[1])
default:
    fail("usage: harness sign-file|sign-bundle|dlopen|dump ...")
}
