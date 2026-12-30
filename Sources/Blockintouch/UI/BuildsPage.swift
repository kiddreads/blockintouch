// Bedrock Builds: your own Minecraft for iOS IPAs, run inside Blockintouch (or, as a hidden
// fallback, handed to LiveContainer).

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import os

struct BuildsPage: View {
    @EnvironmentObject private var model: LauncherModel
    @ObservedObject private var runtime = BedrockRuntime.shared
    @Environment(\.look) private var look
    @State private var signerChoice = BedrockSigning.preferred

    var body: some View {
        let builds = model.bedrock.builds.sorted { $0.imported > $1.imported }
        LauncherPageShell(title: "Bedrock Builds",
                          subtitle: "\(builds.count) imported · your own Minecraft for iOS, "
                              + (runtime.runsInApp ? "played right here" : "played through LiveContainer"),
                          artwork: LauncherArt.iosKeyArt) {
            Button { model.requestImport(.ipa) } label: { Label("IMPORT IPA", systemImage: "square.and.arrow.down.fill") }
                .buttonStyle(.chunky(.primary, height: 64))
                .disabled(model.working != nil)
        } content: {
            LauncherColumns {
                DroppedFiles(title: "IPA files in your Import folder", extensions: ["ipa"]) { model.runImport(.ipa, from: $0) }
                if builds.isEmpty {
                    LauncherPanel(title: "YOUR LIBRARY") {
                        LauncherEmpty(title: "Your library starts here",
                                      message: "Import a decrypted Minecraft for iOS IPA that you own.",
                                      art: LauncherArt.bedrockBlock)
                    }
                } else {
                    ForEach(builds) { build in
                        if runtime.runsInApp { MinecraftBuildCard(build: build) } else { LiveContainerBuildCard(build: build) }
                    }
                }
            } aside: {
                if runtime.runsInApp {
                    MinecraftSigningPanel()
                    MinecraftTweaksPanel(buildID: nil)
                    MinecraftDiagnosticsPanel()
                    howItWorks
                } else {
                    liveContainer
                }
                advanced
            }
        }
    }

    private var howItWorks: some View {
        LauncherPanel(title: "HOW IT WORKS") {
            LauncherStep(number: 1, title: "Import your IPA", detail: "Decrypted, and your own copy.")
            LauncherStep(number: 2, title: "Get your certificate", detail: "From SideStore, once. It signs Minecraft for this iPad.")
            LauncherStep(number: 3, title: "Minecraft is set up", detail: "Once per version, in the background.")
            LauncherStep(number: 4, title: "Press Play", detail: "Blockintouch reopens as Minecraft. To come back, hold three fingers on the screen for two seconds.")
        }
    }

    private var advanced: some View {
        LauncherPanel(title: "ADVANCED") {
            ChunkyToggle(title: "Open builds in LiveContainer instead",
                         detail: "For when Minecraft won't run inside Blockintouch. Needs LiveContainer installed.",
                         isOn: Binding(get: { runtime.useLiveContainer }, set: { runtime.useLiveContainer = $0 }))
            if runtime.runsInApp {
                Text("Signing").font(look.font(17, .bold))
                HStack(spacing: look.s(8)) {
                    ForEach(BedrockSigning.Signer.allCases, id: \.self) { signer in
                        ChunkyChoice(title: signer.title, selected: signer == signerChoice) {
                            signerChoice = signer
                            BedrockSigning.preferred = signer
                        }
                    }
                }
                LauncherNote("Automatic signs with Apple’s code and uses Blockintouch’s own signer if iOS doesn’t accept it. Set Minecraft up again after changing this.")
            }
        }
    }

    private var liveContainer: some View {
        let available = model.bedrock.liveContainerAvailable
        return LauncherPanel(title: "LIVECONTAINER", badge: available ? "FOUND" : "NOT FOUND") {
            Text(available ? "Ready to run your builds." : "LiveContainer runs Minecraft beside Blockintouch.")
                .font(look.font(19, .bold))
            LauncherNote(available ? "Share a build to it below, then tell Blockintouch what it was installed as."
                                   : "Install LiveContainer (with SideStore), open it once, then come back.")
            Button("Open LiveContainer") {
                guard let url = URL(string: "livecontainer://") else { return }
                UIApplication.shared.open(url) { opened in
                    guard !opened else { return }
                    Task { @MainActor in
                        model.inbox.post(.warning, "LiveContainer didn’t open", "Install it first, then try again.")
                    }
                }
            }
            .buttonStyle(.chunky(.secondary, fill: true))
        }
    }
}

// MARK: - A build, played in Blockintouch

private struct MinecraftBuildCard: View {
    let build: BedrockBuild
    @EnvironmentObject private var model: LauncherModel
    @ObservedObject private var runtime = BedrockRuntime.shared
    @Environment(\.look) private var look
    @State private var showSettings = false
    @State private var showTweaks = false

    private var profile: GameProfile? {
        model.profiles(for: .bedrock).first { $0.version == build.id }
    }

    var body: some View {
        let install = runtime.install(for: build)
        let preparing = runtime.preparing[build.id]
        LauncherPanel(title: build.isPreview ? "PREVIEW" : "RELEASE",
                      badge: preparing != nil ? "SETTING UP" : install != nil ? "READY TO PLAY" : "NOT SET UP") {
            BuildHeader(build: build)
            if build.isEncrypted {
                EncryptedNote()
            } else if let preparing {
                VStack(alignment: .leading, spacing: look.s(8)) {
                    Text(preparing.detail).font(look.font(17, .bold))
                    ProgressView(value: preparing.fraction ?? 0).tint(look.mint)
                }
            } else if install == nil {
                LauncherNote(runtime.certificate == nil && !runtime.jitAvailable
                             ? "Get your certificate from SideStore first (on the right), then set Minecraft up."
                             : "Minecraft is unpacked and signed for this iPad once. Play then starts straight away.")
                Button { setUp() } label: { Label("SET UP MINECRAFT", systemImage: "hammer.fill") }
                    .buttonStyle(.chunky(.primary, fill: true, height: 68))
                    .disabled(model.working != nil || (runtime.certificate == nil && !runtime.jitAvailable))
            }
            if install != nil, preparing == nil {
                if let profile {
                    Button { play(profile, safe: false) } label: { Label("PLAY " + profile.name.uppercased(), systemImage: "play.fill") }
                        .buttonStyle(.chunky(.primary, fill: true, height: 68))
                        .disabled(model.launch != nil)
                    Button { play(profile, safe: true) } label: { Label("Safe launch", systemImage: "shield.lefthalf.filled") }
                        .buttonStyle(.chunky(.secondary, fill: true))
                        .disabled(model.launch != nil)
                    if !BTGuestHasEntitlement("com.apple.developer.kernel.increased-memory-limit") {
                        LauncherNote(BedrockRuntime.extraMemoryMissing)
                    }
                } else {
                    Button {
                        model.save(GameProfile(name: "Minecraft " + build.version, engine: .bedrockIPA,
                                               version: build.id, icon: LauncherArt.bedrockBlock), isNew: true)
                    } label: { Label("MAKE AN INSTALLATION", systemImage: "plus") }
                        .buttonStyle(.chunky(.primary, fill: true))
                }
                let missing = runtime.missingURLSchemes(for: build)
                if !missing.isEmpty {
                    LauncherNote("Links Minecraft expects back (" + missing.joined(separator: ", ")
                                 + ") aren’t registered by this Blockintouch build. Xbox sign-in in the game’s own browser sheet still works.")
                }
            }
            DisclosureGroup(isExpanded: $showSettings) {
                MinecraftSettingsForm(buildID: build.id)
            } label: { Label("Minecraft settings", systemImage: "slider.horizontal.3").font(look.font(19, .bold)) }
            DisclosureGroup(isExpanded: $showTweaks) {
                MinecraftTweaksList(buildID: build.id)
            } label: { Label("Tweaks for this version", systemImage: "puzzlepiece.extension.fill").font(look.font(19, .bold)) }
            if install != nil {
                Button { setUp() } label: { Label("Set Minecraft up again", systemImage: "arrow.clockwise") }
                    .buttonStyle(.chunky(.secondary, fill: true))
                    .disabled(model.working != nil || preparing != nil)
            }
            Button { model.deleteBuild(build) } label: { Label("Delete build", systemImage: "trash.fill") }
                .buttonStyle(.chunky(.destructive, fill: true))
        }
    }

    private func play(_ profile: GameProfile, safe: Bool) {
        runtime.safeModeOnce = safe
        model.select(profile)
        model.page = .play
        model.play(profile)
    }

    private func setUp() {
        guard model.working == nil else { return }
        let build = self.build
        let model = self.model
        Task {
            do {
                try await BedrockRuntime.shared.prepare(build)
                ChunkyHaptics.success()
                model.inbox.post(.success, "Minecraft \(build.version) is ready", "Press Play to start it in Blockintouch.")
            } catch {
                model.fail("Minecraft isn’t set up", error.localizedDescription)
            }
        }
    }
}

private struct BuildHeader: View {
    let build: BedrockBuild
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: look.s(14)) {
            LauncherAssetImage(file: LauncherArt.bedrockBlock).frame(width: look.s(64), height: look.s(64))
            VStack(alignment: .leading, spacing: 4) {
                Text("Minecraft " + build.version).font(look.font(24, .heavy)).lineLimit(2)
                Text("Build \(build.build) · \(LauncherFormat.bytes(build.bytes)) · "
                     + build.imported.formatted(date: .abbreviated, time: .omitted))
                    .font(look.font(15)).foregroundStyle(look.muted)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct EncryptedNote: View {
    @Environment(\.look) private var look
    var body: some View {
        HStack(alignment: .top, spacing: look.s(12)) {
            Image(systemName: "lock.trianglebadge.exclamationmark.fill").font(look.font(26))
                .foregroundStyle(LauncherLook.sand)
            LauncherNote("Encrypted (App Store protection). It won’t run sideloaded: import a decrypted copy you own.")
        }
        .padding(look.s(12))
        .background(LauncherLook.sand.opacity(0.14), in: RoundedRectangle(cornerRadius: look.radius(16)))
    }
}

// MARK: - Minecraft settings (per version)

private struct MinecraftSettingsForm: View {
    let buildID: String
    @ObservedObject private var runtime = BedrockRuntime.shared
    @Environment(\.look) private var look

    private func binding<T>(_ key: WritableKeyPath<BedrockRuntime.MinecraftSettings, T>) -> Binding<T> {
        Binding(get: { runtime.settings(for: buildID)[keyPath: key] },
                set: { value in
                    var settings = runtime.settings(for: buildID)
                    settings[keyPath: key] = value
                    runtime.setSettings(settings, for: buildID)
                })
    }

    var body: some View {
        let settings = runtime.settings(for: buildID)
        VStack(alignment: .leading, spacing: look.s(14)) {
            Text("How Minecraft is loaded").font(look.font(17, .bold))
            HStack(spacing: look.s(8)) {
                ChunkyChoice(title: "Automatic", selected: settings.signing == .automatic) { binding(\.signing).wrappedValue = .automatic }
                ChunkyChoice(title: "Certificate", selected: settings.signing == .certificate) { binding(\.signing).wrappedValue = .certificate }
                ChunkyChoice(title: "JIT", selected: settings.signing == .jit) { binding(\.signing).wrappedValue = .jit }
            }
            LauncherNote("Certificate (JIT-less) is signed once for this iPad. JIT needs StikDebug, and iOS 25 or earlier.")

            Text("Worlds and packs").font(look.font(17, .bold))
            HStack(spacing: look.s(8)) {
                ChunkyChoice(title: "This version’s own", selected: settings.data == .own) { binding(\.data).wrappedValue = .own }
                ChunkyChoice(title: "Shared by all versions", selected: settings.data == .shared) { binding(\.data).wrappedValue = .shared }
            }
            LauncherNote("Shared moves this version’s worlds and packs into one folder every sharing version uses. Options and sign-in stay per version.")

            ChunkyToggle(title: "One Xbox sign-in for all versions", detail: "Off: each version keeps its own.",
                         isOn: binding(\.sharedKeychain))
            ChunkyToggle(title: "Three-finger hold to go back", detail: "Hold three fingers on the screen for two seconds to return to Blockintouch.",
                         isOn: binding(\.backGesture))
            ChunkyToggle(title: "Load tweaks", detail: "Off: Minecraft starts with no tweaks at all.",
                         isOn: binding(\.tweaksEnabled))
            ChunkyToggle(title: "Hide Blockintouch from the game", detail: "For tweaks or anti-cheat that list loaded libraries.",
                         isOn: binding(\.hideBlockintouch))
            ChunkyToggle(title: "Use Blockintouch’s bundle ID", detail: "Off: Minecraft keeps com.mojang.minecraftpe (recommended).",
                         isOn: binding(\.useBlockintouchBundleID))
            Text("Language").font(look.font(17, .bold))
            ChunkyField(placeholder: "Empty: the iPad’s language (or en, de, ja…)", text: binding(\.language))
            Text("Launch arguments").font(look.font(17, .bold))
            ChunkyField(placeholder: "Separated by spaces", text: binding(\.arguments))
            Text("Environment").font(look.font(17, .bold))
            TextEditor(text: binding(\.environment))
                .font(look.font(16, design: .monospaced))
                .frame(minHeight: look.s(80))
                .scrollContentBackground(.hidden)
                .padding(look.s(8))
                .background(look.button.opacity(0.6), in: RoundedRectangle(cornerRadius: look.radius(14)))
            LauncherNote("One KEY=VALUE per line.")
        }
        .padding(.top, look.s(8))
    }
}

// MARK: - Tweaks

private struct MinecraftTweaksPanel: View {
    let buildID: String?
    var body: some View {
        LauncherPanel(title: "TWEAKS FOR EVERY VERSION") { MinecraftTweaksList(buildID: buildID) }
    }
}

private struct MinecraftTweaksList: View {
    /// nil: the tweaks for every version.
    let buildID: String?
    @EnvironmentObject private var model: LauncherModel
    @ObservedObject private var runtime = BedrockRuntime.shared
    @Environment(\.look) private var look
    @State private var picking = false

    var body: some View {
        let tweaks = runtime.state.tweaks.filter { $0.buildID == buildID }
        VStack(alignment: .leading, spacing: look.s(12)) {
            if tweaks.isEmpty {
                LauncherNote(buildID == nil ? "Mods, FPS unlockers and client tweaks (.dylib or .framework) that load into every version."
                                            : "Tweaks only this version loads.")
            }
            ForEach(tweaks) { tweak in
                HStack(spacing: look.s(10)) {
                    Button { runtime.setTweak(tweak, enabled: !tweak.enabled) } label: {
                        Image(systemName: tweak.enabled ? "checkmark.circle.fill" : "circle").font(look.font(24))
                            .foregroundStyle(tweak.enabled ? look.mint : look.muted)
                    }
                    Text(tweak.name).font(look.font(17, .bold)).lineLimit(2)
                    Spacer(minLength: 0)
                    Button { runtime.moveTweak(tweak, by: -1) } label: { Image(systemName: "chevron.up") }
                    Button { runtime.moveTweak(tweak, by: 1) } label: { Image(systemName: "chevron.down") }
                    Button(role: .destructive) { runtime.removeTweak(tweak) } label: { Image(systemName: "trash") }
                }
                .buttonStyle(.plain)
            }
            Button { picking = true } label: { Label("Add a tweak", systemImage: "plus") }
                .buttonStyle(.chunky(.secondary, fill: true))
            LauncherNote("Tweaks load in this order, after Minecraft and before it starts, signed with your certificate.")
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.types, allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task {
                for url in urls {
                    do {
                        let added = try await runtime.importTweak(url, buildID: buildID)
                        model.inbox.post(.success, "Tweak added", added.map(\.name).joined(separator: ", "))
                    } catch {
                        model.fail("Tweak not added", error.localizedDescription)
                    }
                }
            }
        }
    }

    static var types: [UTType] {
        [UTType(filenameExtension: "dylib"), .framework, .zip].compactMap { $0 }
    }
}

// MARK: - Signing certificate

private struct MinecraftSigningPanel: View {
    @EnvironmentObject private var model: LauncherModel
    @ObservedObject private var runtime = BedrockRuntime.shared
    @Environment(\.look) private var look
    @State private var picking = false
    @State private var pickedFile: Data?
    @State private var password = ""
    @State private var askPassword = false

    var body: some View {
        LauncherPanel(title: "PLAY IN BLOCKINTOUCH", badge: runtime.certificate == nil ? "NO CERTIFICATE" : "SIGNED") {
            if let certificate = runtime.certificate {
                Text("Minecraft is signed for this iPad").font(look.font(19, .bold))
                LauncherDetail(title: "Team", value: certificate.team.isEmpty ? "?" : certificate.team)
                if let expires = certificate.expires {
                    LauncherDetail(title: "Certificate until", value: expires.formatted(date: .abbreviated, time: .omitted))
                }
            } else {
                Text("Get your signing certificate").font(look.font(19, .bold))
                LauncherNote("Blockintouch signs Minecraft with the certificate that SideStore installed it with, so it runs without JIT.")
            }
            Button {
                guard let url = BedrockCertificate.sideStoreRequest else { return }
                UIApplication.shared.open(url) { opened in
                    guard !opened else { return }
                    Task { @MainActor in model.inbox.post(.warning, "SideStore didn’t open", "Install SideStore, or import a .p12 file.") }
                }
            } label: { Label(runtime.certificate == nil ? "GET IT FROM SIDESTORE" : "Refresh from SideStore", systemImage: "key.fill") }
                .buttonStyle(.chunky(runtime.certificate == nil ? .primary : .secondary, fill: true))
            Button { picking = true } label: { Label("Import a .p12 file", systemImage: "doc.badge.plus") }
                .buttonStyle(.chunky(.secondary, fill: true))
            if runtime.certificate != nil {
                Button { runtime.removeCertificate() } label: { Label("Remove certificate", systemImage: "trash") }
                    .buttonStyle(.chunky(.destructive, fill: true))
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.pkcs12]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            pickedFile = try? Data(contentsOf: url)
            password = ""
            askPassword = pickedFile != nil
        }
        .alert("Certificate password", isPresented: $askPassword) {
            SecureField("Password", text: $password)
            Button("Import") { importPicked() }
            Button("Cancel", role: .cancel) { pickedFile = nil }
        } message: { Text("The password the .p12 file was exported with (often empty).") }
    }

    private func importPicked() {
        guard let data = pickedFile else { return }
        pickedFile = nil
        do {
            try runtime.importCertificate(data, password: password)
            model.inbox.post(.success, "Certificate imported", "Minecraft is signed for this iPad when it’s set up.")
            for build in model.bedrock.builds { runtime.prewarm(build) }
        } catch {
            model.fail("Certificate not imported", error.localizedDescription)
        }
    }
}

// MARK: - Diagnostics, to compare with the standalone app

private struct MinecraftDiagnosticsPanel: View {
    @ObservedObject private var runtime = BedrockRuntime.shared
    @Environment(\.look) private var look

    var body: some View {
        LauncherPanel(title: "MINECRAFT DIAGNOSTICS") {
            if let crash = runtime.lastCrash { MinecraftCrashView(crash: crash) }
            let memory = BTGuestHasEntitlement("com.apple.developer.kernel.increased-memory-limit")
            let addressing = BTGuestHasEntitlement("com.apple.developer.kernel.extended-virtual-addressing")
            LauncherDetail(title: "Extra memory", value: memory ? "Granted" : "Not granted")
            LauncherDetail(title: "Extended addressing", value: addressing ? "Granted" : "Not granted")
            LauncherDetail(title: "Memory available now", value: LauncherFormat.bytes(Int64(os_proc_available_memory())))
            LauncherDetail(title: "Screen", value: "\(UIScreen.main.maximumFramesPerSecond) Hz")
            LauncherDetail(title: "Game Mode", value: Bundle.main.object(forInfoDictionaryKey: "GCSupportsGameMode") as? Bool == true
                           ? "Requested" : "Not requested")
            LauncherDetail(title: "Thermal state", value: Self.thermal(ProcessInfo.processInfo.thermalState.rawValue))
            LauncherDivider()
            HStack {
                Text("Self-test").font(look.font(17, .bold))
                Spacer(minLength: 0)
                if let report = runtime.state.selfTest {
                    Text(report.passed ? "PASSED" : "PROBLEMS").font(look.font(15, .heavy))
                        .foregroundStyle(report.passed ? look.mint : LauncherLook.sand)
                }
            }
            if let report = runtime.state.selfTest {
                ForEach(report.steps) { step in
                    HStack(alignment: .top, spacing: look.s(8)) {
                        Image(systemName: Self.symbol(step.outcome)).foregroundStyle(Self.tint(step.outcome, look))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(step.title).font(look.font(16, .bold))
                            Text(step.detail + (step.milliseconds.map { String(format: " · %.0f ms", $0) } ?? ""))
                                .font(look.font(14)).foregroundStyle(look.muted)
                        }
                        Spacer(minLength: 0)
                    }
                }
                Text("Run " + report.date.formatted(date: .abbreviated, time: .shortened)).font(look.font(13)).foregroundStyle(look.muted)
            } else {
                LauncherNote("Checks on this iPad what Minecraft needs: memory, keychain, links, and patching, signing and loading a tiny stand-in program the way Minecraft is.")
            }
            Button { Task { await runtime.runSelfTest() } } label: {
                Label(runtime.selfTestRunning ? "Testing…" : "Run self-test", systemImage: "checkmark.seal")
            }
            .buttonStyle(.chunky(.secondary, fill: true))
            .disabled(runtime.selfTestRunning)
            if let last = runtime.state.timings.first {
                LauncherDivider()
                Text("Last game").font(look.font(17, .bold))
                LauncherDetail(title: "Play to Minecraft", value: String(format: "%.2f s", last.toMain))
                if let frame = last.toFirstFrame {
                    LauncherDetail(title: "Play to first frame", value: String(format: "%.2f s", frame))
                }
                if let available = last.availableMemory {
                    LauncherDetail(title: "Memory for the game", value: LauncherFormat.bytes(Int64(available)))
                }
                if let fps = last.maximumFramesPerSecond { LauncherDetail(title: "Refresh rate", value: "\(fps) Hz") }
                if let hooks = last.hooks, !hooks.isEmpty {
                    LauncherNote("Active hooks (all one-time, none on render, input, audio or file paths): " + hooks.joined(separator: "; "))
                }
                if let tweaks = last.tweaks, !tweaks.isEmpty {
                    LauncherNote("Tweaks: " + tweaks.joined(separator: "; "))
                }
            }
            if !memory {
                LauncherNote("Without extra memory Minecraft can stutter or close in big worlds. Install Blockintouch with SideStore (or siboot) from a build that asks for it.")
            }
        }
    }

    static func symbol(_ outcome: SelfTestReport.Outcome) -> String {
        switch outcome {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .skipped: "minus.circle"
        case .info: "info.circle"
        }
    }

    static func tint(_ outcome: SelfTestReport.Outcome, _ look: LauncherLook) -> Color {
        switch outcome {
        case .passed: look.mint
        case .failed: LauncherLook.sand
        case .skipped, .info: look.muted
        }
    }

    static func thermal(_ state: Int) -> String {
        ["Nominal", "Fair", "Serious", "Critical"].indices.contains(state) ? ["Nominal", "Fair", "Serious", "Critical"][state] : "?"
    }
}

// MARK: - Hidden fallback: a build handed to LiveContainer

private struct LiveContainerBuildCard: View {
    let build: BedrockBuild
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var appName = ""

    private var profile: GameProfile? {
        model.profiles(for: .bedrock).first { $0.version == build.id }
    }

    var body: some View {
        LauncherPanel(title: build.isPreview ? "PREVIEW" : "RELEASE",
                      badge: build.liveContainerBundleName?.isEmpty == false ? "IN LIVECONTAINER" : nil) {
            HStack(spacing: look.s(14)) {
                LauncherAssetImage(file: LauncherArt.bedrockBlock).frame(width: look.s(64), height: look.s(64))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Minecraft " + build.version).font(look.font(24, .heavy)).lineLimit(2)
                    Text("Build \(build.build) · \(LauncherFormat.bytes(build.bytes)) · "
                         + build.imported.formatted(date: .abbreviated, time: .omitted))
                        .font(look.font(15)).foregroundStyle(look.muted)
                    Text(build.bundleID).font(look.font(13, design: .monospaced)).foregroundStyle(look.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            if build.isEncrypted {
                HStack(alignment: .top, spacing: look.s(12)) {
                    Image(systemName: "lock.trianglebadge.exclamationmark.fill").font(look.font(26))
                        .foregroundStyle(LauncherLook.sand)
                    LauncherNote("Encrypted (App Store protection). It won’t run sideloaded: import a decrypted copy you own.")
                }
                .padding(look.s(12))
                .background(LauncherLook.sand.opacity(0.14), in: RoundedRectangle(cornerRadius: look.radius(16)))
            }
            Button {
                model.sheet = .share(model.bedrock.fileURL(for: build))
            } label: { Label("INSTALL IN LIVECONTAINER", systemImage: "square.and.arrow.up.fill") }
                .buttonStyle(.chunky(.primary, fill: true, height: 68))
            nameField
            if let profile {
                Button {
                    model.select(profile)
                    model.page = .play
                    model.play(profile)
                } label: { Label("PLAY " + profile.name.uppercased(), systemImage: "play.fill") }
                    .buttonStyle(.chunky(.secondary, fill: true))
                    .disabled(model.launch != nil)
            } else {
                Button {
                    let new = GameProfile(name: "Minecraft " + build.version, engine: .bedrockIPA,
                                          version: build.id, icon: LauncherArt.bedrockBlock)
                    model.save(new, isNew: true)
                } label: { Label("MAKE AN INSTALLATION", systemImage: "plus") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
            Button { model.deleteBuild(build) } label: { Label("Delete build", systemImage: "trash.fill") }
                .buttonStyle(.chunky(.destructive, fill: true))
        }
        .onAppear { appName = build.liveContainerBundleName ?? model.bedrock.suggestedBundleName(for: build) }
    }

    private var nameField: some View {
        let stored = build.liveContainerBundleName ?? ""
        return VStack(alignment: .leading, spacing: look.s(10)) {
            Text("Installed app name").font(look.font(19, .bold))
            LauncherNote(stored.isEmpty
                         ? "Once LiveContainer has installed it, confirm the name. A first install is usually the one filled in below. If Play fails, copy Minecraft’s launch URL in LiveContainer and paste it here."
                         : "Play opens this app in LiveContainer.")
            ChunkyField(placeholder: "Name ending in .app", text: $appName) { saveName() }
            HStack(spacing: look.s(10)) {
                Button { if let text = UIPasteboard.general.string { appName = Self.bundleName(from: text) } } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.chunky(.secondary, fill: true))
                Button(stored.isEmpty ? "I installed it" : "Save name") { saveName() }
                    .buttonStyle(.chunky(.primary, fill: true))
                    .disabled(Self.bundleName(from: appName) == stored)
            }
        }
    }

    private func saveName() {
        let name = Self.bundleName(from: appName)
        appName = name
        guard name != (build.liveContainerBundleName ?? "") else { return }
        model.bedrock.setLiveContainerBundleName(name, for: build)
        ChunkyHaptics.success()
        model.inbox.post(.success, "App name saved", name.isEmpty ? "Cleared." : name)
    }

    /// Accepts the name itself, or a LiveContainer launch URL carrying it as bundle-name.
    /// Matches how BedrockLibrary stores it: trimmed, ending in ".app".
    static func bundleName(from text: String) -> String {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: name),
           let value = components.queryItems?.first(where: { $0.name == "bundle-name" })?.value {
            name = value
        }
        if !name.isEmpty && !name.hasSuffix(".app") { name += ".app" }
        return name
    }
}

/// Files waiting in Documents/Import, offered for import.
struct DroppedFiles: View {
    let title: String
    /// Lower-case extensions wanted; empty takes anything, and "" also matches folders.
    let extensions: [String]
    var buttonTitle = "Import"
    /// Offered when several .jar mods wait, so they are converted together.
    var convertAll: (([URL]) -> Void)? = nil
    let run: (URL) -> Void
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        let files = model.dropped.filter { extensions.isEmpty || extensions.contains($0.pathExtension.lowercased()) }
        if !files.isEmpty {
            LauncherPanel(title: title.uppercased()) {
                ForEach(files, id: \.self) { url in
                    HStack(spacing: look.s(12)) {
                        Image(systemName: "doc.badge.plus").font(look.font(24)).foregroundStyle(look.mint)
                        Text(url.lastPathComponent).font(look.font(17, .bold)).lineLimit(2)
                        Spacer(minLength: 0)
                        Button(buttonTitle) { run(url) }.buttonStyle(.chunkyPrimary).disabled(model.working != nil)
                    }
                }
                let jars = files.filter { $0.pathExtension.lowercased() == "jar" }
                if let convertAll, jars.count > 1 {
                    Button("Convert all \(jars.count) .jar mods") { convertAll(jars) }
                        .buttonStyle(.chunky(.primary, fill: true))
                        .disabled(model.working != nil)
                }
            }
        }
    }
}

// MARK: - The last crash

private struct MinecraftCrashView: View {
    let crash: BedrockRuntime.CrashReport
    @EnvironmentObject private var model: LauncherModel
    @ObservedObject private var runtime = BedrockRuntime.shared
    @Environment(\.look) private var look
    @State private var showing = false

    private var url: URL { BedrockRuntime.reportURL(crash) }
    private var text: String { (try? String(contentsOf: url, encoding: .utf8)) ?? "The report file is gone." }

    var body: some View {
        VStack(alignment: .leading, spacing: look.s(10)) {
            Label("Minecraft crashed last time", systemImage: "exclamationmark.triangle.fill")
                .font(look.font(19, .heavy)).foregroundStyle(LauncherLook.sand)
            Text(crash.summary).font(look.font(15))
            Text(crash.date.formatted(date: .abbreviated, time: .shortened)).font(look.font(13)).foregroundStyle(look.muted)
            HStack(spacing: look.s(8)) {
                Button("View") { showing = true }.buttonStyle(.chunky(.secondary, fill: true))
                ShareLink(item: url) { Text("Share") }.buttonStyle(.chunky(.secondary, fill: true))
                Button("Copy") {
                    UIPasteboard.general.string = text
                    model.inbox.post(.success, "Crash report copied", "Paste it wherever you need it.")
                }
                .buttonStyle(.chunky(.secondary, fill: true))
            }
            Button("Dismiss") { runtime.dismissCrash() }.buttonStyle(.chunky(.secondary))
            LauncherDivider()
        }
        .sheet(isPresented: $showing) {
            NavigationStack {
                ScrollView([.vertical, .horizontal]) {
                    Text(text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding()
                }
                .navigationTitle("Crash report")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showing = false } } }
            }
        }
    }
}
