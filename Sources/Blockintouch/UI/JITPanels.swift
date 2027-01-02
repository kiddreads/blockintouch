// Settings → JIT, and JIT diagnostics.

import SwiftUI
import UniformTypeIdentifiers

struct JITSettingsPanel: View {
    @EnvironmentObject private var model: LauncherModel
    @ObservedObject private var jit = JITService.shared
    @ObservedObject private var pairing = PairingHost.shared
    @Environment(\.look) private var look
    @State private var picking = false

    static let types: [UTType] = [
        UTType(filenameExtension: "mobiledevicepairing", conformingTo: .data),
        UTType(filenameExtension: "mobiledevicepair", conformingTo: .data),
        .propertyList, .xml, .data,
    ].compactMap { $0 }

    /// "Pair on this iPad": the pairing file made on the iPad itself (iPadOS 27 and later).
    @ViewBuilder private var pairHere: some View {
        if !PairingHost.isSupported {
            LauncherNote("Pairing on this iPad needs iPadOS 27 or later. On iPadOS \(UIDevice.current.systemVersion), import a pairing file made on a computer.")
        } else if pairing.running {
            LauncherNote(pairing.status)
            if let code = pairing.code {
                LauncherDetail(title: "Code, if Settings asks", value: code)
            }
            Button { Task { await PairingHost.openSettings() } } label: { Label("Open Settings", systemImage: "gear") }
                .buttonStyle(.chunky(.primary, fill: true))
            Button { pairing.cancel() } label: { Label("Cancel pairing", systemImage: "xmark") }
                .buttonStyle(.chunky(.secondary, fill: true))
        } else {
            Button { pairing.start() } label: { Label("Pair on this iPad", systemImage: "ipad.and.arrow.forward") }
                .buttonStyle(.chunky(jit.pairingKind == nil ? .primary : .secondary, fill: true))
            if !pairing.status.isEmpty {
                LauncherNote(pairing.status)
            }
            LauncherNote("1. Be on Wi-Fi with Developer Mode on. 2. Tap Pair on this iPad and allow Local Network and notifications. 3. In Settings → Privacy & Security → Developer Mode, scroll down and tap “Pair with \(PairingHost.name)”, then enter your passcode. 4. Come back here. LocalDevVPN isn’t needed to pair.")
        }
    }

    var body: some View {
        LauncherPanel(title: "JIT", badge: jit.isOn ? "ON" : nil) {
            LauncherDetail(title: "JIT", value: jit.isOn ? "On" : "Off")
            LauncherDetail(title: "Pairing file", value: jit.pairingKind?.rawValue ?? (PairingStore.bundled != nil ? "From the installer" : "None"))
            Button {
                Task { await jit.enable() }
            } label: {
                Label(jit.busy ? (jit.step ?? "Working…") : "Enable JIT now", systemImage: "bolt.fill")
            }
            .buttonStyle(.chunky(.primary, fill: true))
            .disabled(jit.busy || jit.isOn)
            if let last = jit.last {
                LauncherNote(last.title + ". " + last.detail)
            }
            ChunkyToggle(title: "Enable automatically before Play",
                         detail: "For Geode and Classic Java. If it fails, Play shows the other ways to turn JIT on.",
                         isOn: model.setting(\.jitAutoEnable))
            LauncherDivider()
            pairHere
            LauncherDivider()
            Button { picking = true } label: { Label("Import pairing file", systemImage: "doc.badge.plus") }
                .buttonStyle(.chunky(.secondary, fill: true))
            if JITService.sideStoreInstalled {
                Button {
                    Task { await JITService.askSideStoreForPairing() }
                } label: { Label("Use SideStore’s pairing file", systemImage: "arrow.down.doc.fill") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
            if PairingStore.exists {
                Button(role: .destructive) { jit.removePairing() } label: { Label("Remove pairing file", systemImage: "trash.fill") }
                    .buttonStyle(.chunky(.destructive, fill: true))
            }
            LauncherNote("Turning JIT on needs LocalDevVPN on (Wi-Fi or airplane mode, not mobile data alone) and a pairing file for this iPad: made here, or imported from SideStore, StikDebug or iloader. The pairing file stays on this iPad and is never logged.")
            if JITService.hasTXM {
                LauncherNote("This iPad has TXM: JIT needs StikDebug, which keeps a debugger attached. Blockintouch’s own pairing file can’t turn JIT on here, because an app can’t stay attached to itself; StikDebug makes its own.")
            }
            if JITService.stikDebugInstalled || JITService.sideStoreInstalled {
                LauncherDivider()
                if JITService.stikDebugInstalled {
                    Button { Task { await JITService.openStikDebug(script: JITService.hasTXM ? JITService.universalScript : nil) } } label: { Label("Enable with StikDebug", systemImage: "ladybug.fill") }
                        .buttonStyle(.chunky(.secondary, fill: true))
                }
                if JITService.sideStoreInstalled {
                    Button { Task { await JITService.openSideStore() } } label: { Label("Enable with SideStore", systemImage: "arrow.up.forward.app.fill") }
                        .buttonStyle(.chunky(.secondary, fill: true))
                    LauncherNote("In SideStore, long-press Blockintouch in My Apps and choose Enable JIT.")
                }
            }
        }
        .onAppear { jit.refresh() }
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.types) { result in
            guard case .success(let url) = result else { return }
            let answer = jit.importPairing(url)
            model.inbox.post(answer.ok ? .success : .warning, answer.title, answer.detail)
        }
    }
}

struct JITDiagnosticsPanel: View {
    @ObservedObject private var jit = JITService.shared
    @ObservedObject private var tail = LogTail.shared
    @Environment(\.look) private var look

    private var lines: [LogLine] { Array(tail.lines.filter { $0.category == .jit }.suffix(8)) }

    var body: some View {
        LauncherPanel(title: "JIT DIAGNOSTICS") {
            LauncherDetail(title: "Debugger flag", value: jit.isOn ? "Set" : "Not set")
            LauncherDetail(title: "Code memory test", value: jit.memoryWorks.map { $0 ? "Works" : "Fails" } ?? "Not tried")
            LauncherDetail(title: "Device", value: "\(JITService.hardware) · iPadOS \(UIDevice.current.systemVersion)")
            LauncherDetail(title: "TXM", value: JITService.hasTXM ? "Yes" : "No")
            LauncherDetail(title: "Built-in enabler", value: JITKit.included ? "Included" : "Missing")
            LauncherDetail(title: "Disk image", value: DeveloperDiskImage.isCached() ? "Downloaded" : "Not downloaded")
            if let last = jit.last {
                LauncherDetail(title: "Last result", value: (last.ok ? "OK · " : "Failed · ") + last.date.formatted(date: .omitted, time: .shortened))
                LauncherNote(last.title + ". " + last.detail)
            }
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(lines) { line in
                        Text(line.text).font(.system(size: look.s(13), design: .monospaced)).foregroundStyle(look.muted)
                            .lineLimit(3)
                    }
                }
            }
            HStack(spacing: look.s(8)) {
                Button { Task { await jit.check() } } label: { Label("Check connection", systemImage: "network") }
                    .buttonStyle(.chunky(.secondary, fill: true))
                    .disabled(jit.busy)
                Button { jit.refresh(); jit.testCodeMemory() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
        }
    }
}
