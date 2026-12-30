// Every tweak is signed for this iPad before Minecraft loads it: iOS refuses one that carries only the
// build machine's ad-hoc signature ("code signature invalid"). A file is signed once; its hash and the
// certificate are remembered, so it's only done again when the file or the certificate changes.

import CryptoKit
import Foundation
import Security

enum TweakSigning {
    struct Outcome: Sendable {
        var id: UUID
        /// The signed program's hash, to be remembered; nil when the tweak has to be skipped.
        var hash: String?
        var problem: String?
    }

    private static let problemsKey = "bedrock.skippedTweaks"

    static func hash(of program: URL) -> String? {
        guard let data = try? Data(contentsOf: program, options: .mappedIfSafe) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Makes one tweak loadable and writes a line about it to the log.
    static func prepare(_ tweak: BedrockRuntime.Tweak, at url: URL, identity: SecIdentity?, hostID: String,
                        certificateKey: String?) -> Outcome {
        let isFramework = url.pathExtension.lowercased() == "framework"
        let program = isFramework ? BedrockRuntime.frameworkProgram(url) : url

        func ready(_ how: String) -> Outcome {
            Log.info(.engines, "Tweak \(tweak.name): \(how)")
            return Outcome(id: tweak.id, hash: hash(of: program))
        }
        func skipped(_ why: String) -> Outcome {
            Log.error(.engines, "Tweak \(tweak.name): skipped, \(why)")
            return Outcome(id: tweak.id, problem: why)
        }

        guard FileManager.default.fileExists(atPath: program.path) else { return skipped("its file is missing") }
        if tweak.signedHash != nil, tweak.signedKey == certificateKey, tweak.signedHash == hash(of: program),
           BTGuestSignatureValid(program.path) {
            return ready("already signed for this certificate")
        }
        guard let identity else {
            return BTGuestSignatureValid(program.path) ? ready("signature accepted")
                : skipped("it needs signing and no certificate is imported")
        }
        do {
            let signer = isFramework
                ? try BedrockSigning.signBundle(url, program: program, identity: identity, identifier: hostID)
                : try signCopy(of: url, identity: identity, hostID: hostID)
            return ready("signed with \(signer.title) signer")
        } catch {
            return skipped("signing failed: \(error.localizedDescription)")
        }
    }

    /// Signs a copy and puts it in the dylib's place: the kernel remembers the signature it saw on a
    /// file, so one rewritten in place can stay refused.
    private static func signCopy(of dylib: URL, identity: SecIdentity, hostID: String) throws -> BedrockSigning.Signer {
        let manager = FileManager.default
        let work = dylib.deletingLastPathComponent().appendingPathComponent(".signing", isDirectory: true)
        try? manager.removeItem(at: work)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: work) }
        let copy = work.appendingPathComponent(dylib.lastPathComponent)
        try manager.copyItem(at: dylib, to: copy)
        let signer = try BedrockSigning.signFile(copy, identity: identity, identifier: hostID)
        _ = try manager.replaceItemAt(dylib, withItemAt: copy)
        return signer
    }

    // MARK: Telling the player

    /// Kept until the launcher next shows it: Play restarts the app right after this.
    static func remember(problems: [String]) {
        guard !problems.isEmpty else { return UserDefaults.standard.removeObject(forKey: problemsKey) }
        UserDefaults.standard.set(problems.joined(separator: "\n"), forKey: problemsKey)
    }

    static func peekProblems() -> String? { UserDefaults.standard.string(forKey: problemsKey) }

    static func takeProblems() -> String? {
        let text = peekProblems()
        UserDefaults.standard.removeObject(forKey: problemsKey)
        return text
    }
}
