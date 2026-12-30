// The on-device self-test: what Minecraft needs from this copy of Blockintouch (entitlements,
// keychain groups, team), each set-up version's binaries, and LiveContainer's JIT-less diagnose
// (TestJITLess.dylib signed with your certificate and checked by iOS).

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
                    ok ? (group ?? "") : "\(group ?? "?") not granted: the game uses Blockintouch’s own keychain group")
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

            // LiveContainer's JIT-less diagnose: sign TestJITLess.dylib with the certificate, ask iOS.
            guard BedrockCertificate.stored() != nil else {
                add("JIT-less signing", .skipped, "No certificate yet: get it from SideStore in Bedrock Builds")
                return report
            }
            let start = Date()
            let result: (Bool, String?) = await withCheckedContinuation { continuation in
                BTValidateJITLess { success, error in continuation.resume(returning: (success, error)) }
            }
            add("JIT-less signing", result.0 ? .passed : .failed,
                result.0 ? "iOS accepts code signed with your certificate"
                         : (result.1 == "lc.signer.latestCertificateInvalidErr"
                            ? "iOS refuses code signed with this certificate: get it from SideStore again" : result.1 ?? "Failed"),
                since: start)
            return report
        }.value
    }
}
