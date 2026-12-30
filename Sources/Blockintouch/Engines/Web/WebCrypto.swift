// What Java's online-mode login needs: the RSA hand-off, the AES/CFB8 stream, Mojang's odd server
// hash, and zlib for compressed packets. Foundation, Security and CommonCrypto only.

import CommonCrypto
import CryptoKit
import Foundation
import Security
import zlib

enum WebCrypto {
    struct Failure: Error { var what: String }

    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// SHA-1 of the parts, printed the way Java's `new BigInteger(digest).toString(16)` does.
    static func serverHash(_ parts: [Data]) -> String {
        var sha = Insecure.SHA1()
        for part in parts { sha.update(data: part) }
        var bytes = Array(sha.finalize())
        let negative = bytes[0] & 0x80 != 0
        if negative {
            bytes = bytes.map { ~$0 }
            for index in bytes.indices.reversed() {
                bytes[index] = bytes[index] &+ 1
                if bytes[index] != 0 { break }
            }
        }
        var hex = bytes.map { String(format: "%02x", $0) }.joined()
        while hex.hasPrefix("0") && hex.count > 1 { hex.removeFirst() }
        return negative ? "-" + hex : hex
    }

    /// The server sends its key as X.509 SubjectPublicKeyInfo; Security wants the RSA key inside it.
    static func rsaKey(fromSubjectPublicKeyInfo der: Data) throws -> SecKey {
        var bytes = ArraySlice(der)
        var info = try element(&bytes, tag: 0x30)
        _ = try element(&info, tag: 0x30) // the algorithm
        let bits = try element(&info, tag: 0x03)
        guard bits.first == 0 else { throw Failure(what: "public key") }
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let key = SecKeyCreateWithData(Data(bits.dropFirst()) as CFData, attributes as CFDictionary, nil) else {
            throw Failure(what: "public key")
        }
        return key
    }

    private static func element(_ bytes: inout ArraySlice<UInt8>, tag: UInt8) throws -> ArraySlice<UInt8> {
        let bad = Failure(what: "public key")
        guard bytes.popFirst() == tag, let first = bytes.popFirst() else { throw bad }
        var length = Int(first)
        if first & 0x80 != 0 {
            length = 0
            guard first & 0x7f <= 3 else { throw bad }
            for _ in 0..<(first & 0x7f) {
                guard let next = bytes.popFirst() else { throw bad }
                length = length << 8 | Int(next)
            }
        }
        guard length <= bytes.count else { throw bad }
        let content = bytes.prefix(length)
        bytes = bytes.dropFirst(length)
        return content
    }

    static func rsaEncrypt(_ data: Data, key: SecKey) throws -> Data {
        guard let out = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, data as CFData, nil) else {
            throw Failure(what: "encryption")
        }
        return out as Data
    }

    /// One direction of the connection's AES-128/CFB8 stream (the key doubles as the IV).
    final class Stream {
        private var cryptor: CCCryptorRef?

        init(secret: Data, decrypting: Bool) throws {
            let status = secret.withUnsafeBytes { key in
                CCCryptorCreateWithMode(CCOperation(decrypting ? kCCDecrypt : kCCEncrypt), CCMode(kCCModeCFB8),
                                        CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding), key.baseAddress,
                                        key.baseAddress, secret.count, nil, 0, 0, 0, &cryptor)
            }
            guard status == kCCSuccess else { throw Failure(what: "cipher") }
        }

        deinit { if let cryptor { CCCryptorRelease(cryptor) } }

        func apply(_ data: Data) -> Data {
            guard !data.isEmpty else { return data }
            var out = Data(count: data.count)
            var moved = 0
            let status = out.withUnsafeMutableBytes { output in
                data.withUnsafeBytes { input in
                    CCCryptorUpdate(cryptor, input.baseAddress, input.count, output.baseAddress, output.count, &moved)
                }
            }
            return status == kCCSuccess ? out.prefix(moved) : Data()
        }
    }

    static func deflate(_ data: Data) throws -> Data {
        var length = compressBound(uLong(data.count))
        var out = Data(count: Int(length))
        let status = out.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in
                compress2(output.bindMemory(to: Bytef.self).baseAddress, &length,
                          input.bindMemory(to: Bytef.self).baseAddress, uLong(input.count), Z_DEFAULT_COMPRESSION)
            }
        }
        guard status == Z_OK else { throw Failure(what: "compression") }
        return out.prefix(Int(length))
    }

    static func inflate(_ data: Data, size: Int) throws -> Data {
        var length = uLongf(size)
        var out = Data(count: size)
        let status = out.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in
                uncompress(output.bindMemory(to: Bytef.self).baseAddress, &length,
                           input.bindMemory(to: Bytef.self).baseAddress, uLong(input.count))
            }
        }
        guard status == Z_OK, Int(length) == size else { throw Failure(what: "compression") }
        return out
    }
}
