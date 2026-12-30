// Every tweak is signed for this iPad before Minecraft loads it, with LiveContainer's
// signFilesWithZSign: iOS refuses one that carries only the build machine's ad-hoc signature
// ("code signature invalid"). A file is signed once; its hash and the certificate are remembered,
// so it's only done again when the file or the certificate changes.

import CryptoKit
import Foundation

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
    static func prepare(_ tweak: BedrockRuntime.Tweak, at url: URL, certificateKey: String?) async -> Outcome {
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
        guard certificateKey != nil else {
            return BTGuestSignatureValid(program.path) ? ready("signature accepted")
                : skipped("it needs signing and no certificate is imported")
        }
        let error: String? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                BTSignFiles([program.path]) { success, error in
                    continuation.resume(returning: success ? nil : (error ?? "signing failed"))
                }
            }
        }
        if let error { return skipped("signing failed: \(error)") }
        return BTGuestSignatureValid(program.path) ? ready("signed with your certificate")
            : skipped("iOS doesn't accept its signature")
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
