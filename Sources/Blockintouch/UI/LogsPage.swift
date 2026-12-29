// The Logs screen: live tail with level and category filters, the last launch, and a zip to share.

import SwiftUI
import UIKit
import ZIPFoundation

struct LogsPage: View {
    let close: () -> Void
    @ObservedObject private var tail = LogTail.shared
    @Environment(\.look) private var look
    @State private var minimum = LogLevel.debug
    @State private var category: LogCategory?
    @State private var follow = true
    @State private var shared: LauncherShareItem?
    @State private var exportError: String?
    @State private var lastLaunch = LaunchBreadcrumb.read()

    private var lines: [LogLine] {
        tail.lines.filter { $0.level >= minimum && (category == nil || $0.category == category) }
    }

    var body: some View {
        VStack(spacing: look.s(12)) {
            HStack(spacing: look.s(12)) {
                Text("Logs").font(look.font(28, .heavy))
                Spacer(minLength: 0)
                Button(action: export) { Label("Share", systemImage: "square.and.arrow.up.fill") }
                    .buttonStyle(.chunkyPrimary)
                Button(action: close) { ChunkyIcon(symbol: "xmark") }.buttonStyle(ChunkyTileStyle())
                    .accessibilityLabel("Close")
            }
            if let exportError { LauncherNote(exportError) }
            if let lastLaunch { LauncherNote(summary(lastLaunch)).frame(maxWidth: .infinity, alignment: .leading) }
            HStack(spacing: look.s(8)) {
                ChunkyChoice(title: "All", selected: minimum == .debug) { minimum = .debug }
                ChunkyChoice(title: "Info", selected: minimum == .info) { minimum = .info }
                ChunkyChoice(title: "Notices", selected: minimum == .notice) { minimum = .notice }
                ChunkyChoice(title: "Errors", selected: minimum == .error) { minimum = .error }
            }
            HStack(spacing: look.s(12)) {
                Menu {
                    Picker("Category", selection: $category) {
                        Text("Everything").tag(LogCategory?.none)
                        ForEach(LogCategory.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(LogCategory?.some($0)) }
                    }
                } label: {
                    Label(category?.rawValue.capitalized ?? "Everything", systemImage: "line.3.horizontal.decrease.circle.fill")
                        .font(look.font(17, .heavy))
                        .frame(maxWidth: .infinity, minHeight: look.s(56))
                        .background(look.button, in: RoundedRectangle(cornerRadius: look.radius(28, 6)))
                }
                ChunkyChoice(title: "Follow", symbol: "arrow.down.to.line", selected: follow) { follow.toggle() }
            }
            list
        }
        .padding(look.s(18))
        .background(look.content.ignoresSafeArea())
        .foregroundStyle(look.text)
        .tint(look.mint)
        .sheet(item: $shared) { LauncherShareSheet(items: [$0.url]).ignoresSafeArea() }
    }

    private var list: some View {
        let shown = lines
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if shown.isEmpty { Text("Nothing here yet.").foregroundStyle(look.muted) }
                    ForEach(shown) { line in
                        Text(line.text)
                            .foregroundStyle(line.level == .error ? Color.red : line.level == .notice ? look.mint
                                             : line.level == .debug ? look.muted : look.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }
                .font(look.font(13, design: .monospaced))
                .padding(look.s(12))
            }
            .background(Color.black.opacity(look.classic ? 0.06 : 0.35), in: RoundedRectangle(cornerRadius: look.radius(16)))
            .onAppear { if let last = shown.last { scroll.scrollTo(last.id, anchor: .bottom) } }
            .onChange(of: shown.last?.id) { _, last in
                if follow, let last { scroll.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private func summary(_ crumb: LaunchBreadcrumb) -> String {
        let outcome = switch crumb.status {
        case .launching: "starting"
        case .launched: "game took over"
        case .handedOff: "handed off"
        case .failed: "didn’t start"
        case .cancelled: "cancelled"
        case .exited: "exited"
        case .endedUnexpectedly: "ended unexpectedly"
        }
        return "Last launch: \(crumb.profile) \(crumb.version), \(crumb.time.formatted(date: .abbreviated, time: .shortened)) (\(outcome))"
    }

    private func export() {
        do {
            shared = LauncherShareItem(url: try LogExport.zip())
            exportError = nil
        } catch {
            exportError = "Couldn’t pack the logs: " + error.localizedDescription
            Log.error(.launcher, "Log export failed: \(error.localizedDescription)")
        }
    }
}

/// The logs, the last launch and device facts in one zip.
@MainActor
enum LogExport {
    static func zip() throws -> URL {
        let manager = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let temporary = manager.temporaryDirectory
        for old in (try? manager.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("Blockintouch-logs-") {
            try? manager.removeItem(at: old)
        }
        let target = temporary.appendingPathComponent("Blockintouch-logs-\(formatter.string(from: Date())).zip")
        let archive = try Archive(url: target, accessMode: .create)

        let info = Data(deviceInfo().utf8)
        try archive.addEntry(with: "device-info.txt", type: .file, uncompressedSize: Int64(info.count),
                             compressionMethod: .deflate) { position, size in
            info.subdata(in: Int(position)..<Int(position) + size)
        }
        for file in try manager.contentsOfDirectory(at: Log.directory, includingPropertiesForKeys: nil)
        where ["log", "json"].contains(file.pathExtension) {
            try archive.addEntry(with: file.lastPathComponent, fileURL: file, compressionMethod: .deflate)
        }
        return target
    }

    static func deviceInfo() -> String {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let values = try? AppPaths.documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let free = values?.volumeAvailableCapacityForImportantUsage
            .map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "unknown"
        let memory = ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory)
        return """
        Model: \(model) (\(UIDevice.current.model))
        System: \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)
        Blockintouch: \(Log.appVersion)
        Memory: \(memory)
        Free space: \(free)
        JIT: \(DeviceCapabilities.jitEnabled ? "enabled" : "off")
        Horizon dylib: \(FileManager.default.fileExists(atPath: HorizonResources.engineLibraryPath) ? "present" : "missing")
        Verbose logging: \(Log.verbose ? "on" : "off")

        """
    }
}

/// Settings' Logs card: the way to the Logs screen and the verbose switch.
struct LogsSettingsPanel: View {
    @Environment(\.look) private var look
    @AppStorage(Log.verboseKey) private var verbose = false
    @State private var shown = false

    var body: some View {
        LauncherPanel(title: "LOGS") {
            Button { shown = true } label: { Label("Open logs", systemImage: "doc.text.magnifyingglass") }
                .buttonStyle(.chunky(.secondary, fill: true))
            ChunkyToggle(title: "Verbose logging", detail: "More detail, for tracking down a problem.", isOn: $verbose)
            LauncherNote("Also in the Files app, in Blockintouch → Logs. Sign-in tokens are never written.")
        }
        .fullScreenCover(isPresented: $shown) {
            LogsPage(close: { shown = false })
                .environment(\.look, look)
                .preferredColorScheme(look.classic ? nil : .dark)
        }
    }
}
