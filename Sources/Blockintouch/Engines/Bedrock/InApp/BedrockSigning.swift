// Signing Minecraft for this iPad: Apple's own signing code first (LiveContainer's CodeSigner,
// private Security functions), and Blockintouch's own signer (Signing/MachOSigner.swift) when that
// fails or iOS doesn't accept what it made. Every result is checked with the kernel before use.

import Foundation
import Security

enum BedrockSigning {
    enum Signer: String, CaseIterable, Sendable {
        case automatic, apple, blockintouch

        var title: String {
            switch self {
            case .automatic: "Automatic"
            case .apple: "Apple’s"
            case .blockintouch: "Blockintouch’s"
            }
        }
    }

    static let preferenceKey = "bedrock.signer"

    /// The signer chosen in Advanced (automatic: Apple's, then Blockintouch's).
    static var preferred: Signer {
        get { UserDefaults.standard.string(forKey: preferenceKey).flatMap(Signer.init(rawValue:)) ?? .automatic }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: preferenceKey) }
    }

    /// Signs an app bundle; `program` is the file the kernel must accept. Returns the signer used.
    @discardableResult
    static func signBundle(_ app: URL, program: URL, identity: SecIdentity, identifier: String,
                           signer: Signer = preferred) throws -> Signer {
        try sign(check: program, signer: signer,
                 apple: { try BTCodeSigner.signBundle(at: app, identity: identity, identifier: identifier) },
                 own: { try BTSwiftSigner.signBundle(at: app, identity: identity, identifier: identifier) })
    }

    /// Signs one library (a tweak .dylib). Returns the signer used.
    @discardableResult
    static func signFile(_ file: URL, identity: SecIdentity, identifier: String, signer: Signer = preferred) throws -> Signer {
        try sign(check: file, signer: signer,
                 apple: { try BTCodeSigner.signFile(at: file, identity: identity, identifier: identifier) },
                 own: { try BTSwiftSigner.signFile(at: file, identity: identity, identifier: identifier) })
    }

    private static func sign(check: URL, signer: Signer, apple: () throws -> Void, own: () throws -> Void) throws -> Signer {
        var problems: [String] = []
        if signer != .blockintouch {
            do {
                try apple()
                if BTGuestSignatureValid(check.path) { return .apple }
                problems.append("Apple’s signer: iOS didn’t accept the signature")
            } catch {
                problems.append("Apple’s signer: " + error.localizedDescription)
            }
            if signer == .apple { throw failure(problems) }
            Log.info(.engines, "Signing again with Blockintouch's signer (\(problems.joined(separator: "; ")))")
        }
        do {
            try own()
            if BTGuestSignatureValid(check.path) { return .blockintouch }
            problems.append("Blockintouch’s signer: iOS didn’t accept the signature")
        } catch {
            problems.append("Blockintouch’s signer: " + error.localizedDescription)
        }
        throw failure(problems)
    }

    private static func failure(_ problems: [String]) -> Error {
        BlockintouchError.message("iOS didn't accept the signature. Import the certificate again from the store that installed Blockintouch. ("
                                  + problems.joined(separator: "; ") + ")")
    }
}
