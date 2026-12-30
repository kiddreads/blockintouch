// The on-device self-test: the guest path CI checks on a Mac (tools/bedrock-guest-test), run on
// this iPad with its own entitlements, keychain and certificate. A tiny stand-in program built into
// the app (BTSelfTest/guest) is patched and signed exactly as Minecraft is, then loaded and run.

import Foundation
import Security
import UIKit
import os

struct SelfTestReport: Codable, Hashable, Sendable {
    enum Outcome: String, Codable, Sendable { case passed, failed, skipped, info }

    struct Step: Codable, Hashable, Sendable, Identifiable {
        var title: String
        var outcome: Outcome
        var detail: String
        var milliseconds: Double?
        var id: String { title }
    }

    var date = Date()
    var steps: [Step] = []
    var passed: Bool { !steps.contains { $0.outcome == .failed } }
}

enum BedrockSelfTest {
    /// Runs every check, off the main thread. Takes about a second (signing twice).
    static func run(certificateTeam: String?, installs: [(name: String, app: URL)] = []) async -> SelfTestReport {
        let identity = BedrockCertificate.storedIdentity().map(SendableIdentity.init)
        let schemes = Set(((Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]) ?? [])
            .flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }.map { $0.lowercased() })
        let maxFPS = await MainActor.run { UIScreen.main.maximumFramesPerSecond }
        return await Task.detached(priority: .userInitiated) {
            var report = SelfTestReport()
            func add(_ title: String, _ outcome: SelfTestReport.Outcome, _ detail: String, since start: Date? = nil) {
                report.steps.append(.init(title: title, outcome: outcome, detail: detail,
                                          milliseconds: start.map { Date().timeIntervalSince($0) * 1000 }))
            }

            // What iOS granted Blockintouch (Minecraft runs with exactly this)
            for (title, name) in [("Extra memory", "com.apple.developer.kernel.increased-memory-limit"),
                                  ("Extended addressing", "com.apple.developer.kernel.extended-virtual-addressing")] {
                add(title, BTGuestHasEntitlement(name) ? .passed : .failed, BTGuestHasEntitlement(name) ? "Granted"
                    : (name.hasSuffix("memory-limit") ? BedrockRuntime.extraMemoryMissing : "Not granted by the signer"))
            }
            add("Memory available", .info, ByteCountFormatter.string(fromByteCount: Int64(os_proc_available_memory()), countStyle: .memory))
            add("Screen", maxFPS >= 120 ? .passed : .info, "\(maxFPS) Hz")
            add("Game Mode", Bundle.main.object(forInfoDictionaryKey: "GCSupportsGameMode") as? Bool == true ? .passed : .failed,
                "GCSupportsGameMode in Blockintouch’s Info.plist")
            add("JIT", .info, BTGuestJITEnabled() ? "On (a debugger enabled it)" : "Off (Certificate mode needs none)")

            let team = BTGuestTeamIdentifier()
            add("Team", team == nil ? .failed : .passed, team ?? "Blockintouch’s team couldn’t be read")
            if let certificateTeam {
                add("Certificate team", certificateTeam == team ? .passed : .failed,
                    certificateTeam == team ? certificateTeam : "\(certificateTeam), but Blockintouch is signed by \(team ?? "?")")
            }

            // Xbox sign-in keychain groups
            for (title, slot) in [("Keychain: shared sign-in", 0), ("Keychain: per-version sign-in", 1)] {
                let group = BTGuestMinecraftKeychainGroup(slot)
                let ok = BTGuestKeychainGroupAvailable(group)
                add(title, ok ? .passed : .failed,
                    ok ? (group ?? "") : "\(group ?? "?") not granted: every version shares Blockintouch’s keychain")
            }

            // Each Minecraft set up here: still FairPlay-encrypted binaries die instantly when loaded.
            for install in installs {
                let info = NSDictionary(contentsOf: install.app.appendingPathComponent("Info.plist"))
                let program = install.app.appendingPathComponent(info?["CFBundleExecutable"] as? String ?? "minecraftpe")
                let binaries = [program] + BedrockRuntime.bundledBinaries(install.app)
                let encrypted = binaries.filter { BTGuestMachOEncrypted($0.path) }.map(\.lastPathComponent)
                add("Minecraft \(install.name): decrypted", encrypted.isEmpty ? .passed : .failed,
                    encrypted.isEmpty ? "\(binaries.count) binaries, none encrypted"
                        : "Still encrypted: " + encrypted.joined(separator: ", ") + ". Use a decrypted IPA.")
                let unsigned = BTGuestJITEnabled() ? [] : binaries.filter { !BTGuestSignatureValid($0.path) }.map(\.lastPathComponent)
                add("Minecraft \(install.name): signed", unsigned.isEmpty ? .passed : .failed,
                    unsigned.isEmpty ? "iOS accepts every binary" : "Not accepted: " + unsigned.joined(separator: ", "))
            }

            let missing = BedrockRuntime.minecraftSchemes.subtracting(schemes).sorted()
            add("Minecraft links", missing.isEmpty ? .passed : .failed,
                missing.isEmpty ? BedrockRuntime.minecraftSchemes.sorted().joined(separator: ", ") : "Not registered: " + missing.joined(separator: ", "))

            // The guest path itself
            guard let source = Bundle.main.url(forResource: "guest", withExtension: nil, subdirectory: "BTSelfTest") else {
                add("Stand-in program", .failed, "Not in this build of Blockintouch")
                return report
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bt-selftest-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let patched = folder.appendingPathComponent("guest")
                try FileManager.default.copyItem(at: source, to: patched)
                var start = Date()
                var mismatch: ObjCBool = false
                if let error = BTGuestPatchExecutable(patched.path, &mismatch) {
                    add("Patch into a library", .failed, error, since: start)
                    return report
                }
                add("Patch into a library", .passed, mismatch.boolValue ? "MH_DYLIB (iOS 27 segment bypass needed)" : "MH_EXECUTE → MH_DYLIB", since: start)

                guard let identity else {
                    add("Sign", .skipped, "No certificate yet: get it from SideStore in Bedrock Builds")
                    return report
                }
                var loadable: URL?
                for signer in [BedrockSigning.Signer.apple, .blockintouch] {
                    let copy = folder.appendingPathComponent("guest-\(signer.rawValue)")
                    try FileManager.default.copyItem(at: patched, to: copy)
                    start = Date()
                    do {
                        try BedrockSigning.signFile(copy, identity: identity.identity, identifier: "com.blockintouch.selftest", signer: signer)
                        add("Sign: \(signer.title) signer", .passed, "iOS accepts the signature", since: start)
                        if loadable == nil { loadable = copy }
                    } catch {
                        add("Sign: \(signer.title) signer", .failed, error.localizedDescription, since: start)
                    }
                }
                guard let loadable else {
                    add("Load and run", .skipped, "No signature was accepted")
                    return report
                }
                start = Date()
                var message: NSString?
                let code = BTGuestSelfTestRun(loadable.path, &message)
                add("Load and run", code == 42 ? .passed : .failed,
                    code == 42 ? "dlopen, initializer, main() with arguments" : (message as String?) ?? "main() returned \(code)", since: start)
            } catch {
                add("Stand-in program", .failed, error.localizedDescription)
            }
            return report
        }.value
    }
}
