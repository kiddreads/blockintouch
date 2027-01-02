// What went wrong the last time, in plain words, and what to try.

import SwiftUI

struct CrashHelpSheet: View {
    let profile: GameProfile
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var found: CrashFiles.Remembered?
    /// Mod files the diagnosis points at.
    @State private var blamed: [URL] = []
    @State private var turnedOff: [URL] = []
    @State private var report: URL?
    @State private var loaded = false
    @State private var message: String?
    @State private var shared: LauncherShareItem?

    private var instance: URL { AppPaths.instance(profile) }

    var body: some View {
        LauncherSheetScaffold(title: "Crash help", subtitle: profile.name + " · " + profile.launcherVersionText,
                              close: { model.sheet = nil }) {
            ExtrasMessage(text: message)
            if let found {
                LauncherPanel(title: found.date.formatted(date: .abbreviated, time: .shortened).uppercased()) {
                    Text(found.diagnosis.title).font(look.font(22, .heavy))
                    LauncherNote(found.diagnosis.message)
                    Text(found.diagnosis.advice).font(look.font(17, .bold)).fixedSize(horizontal: false, vertical: true)
                    ForEach(blamed, id: \.self) { jar in
                        Button { change { try CrashFiles.turnOff(jar) } } label: {
                            Label("Turn off " + jar.lastPathComponent, systemImage: "pause.circle.fill")
                        }
                        .buttonStyle(.chunky(.primary, fill: true))
                        .disabled(model.launch != nil)
                    }
                }
            } else if loaded {
                LauncherEmpty(title: "Nothing to report",
                              message: "When Minecraft fails, what it said is explained here.", symbol: "stethoscope")
                if profile.engine == .horizon {
                    LauncherNote("Horizon isn’t Java: only its crash reports are read, and Activity has its output.")
                }
            }
            if !turnedOff.isEmpty {
                LauncherPanel(title: "TURNED OFF") {
                    ForEach(turnedOff, id: \.self) { file in
                        HStack {
                            Text(file.deletingPathExtension().lastPathComponent).font(look.font(17, .bold)).lineLimit(2)
                            Spacer(minLength: 0)
                            Button("Turn back on") { change { try CrashFiles.turnOn(file) } }
                                .buttonStyle(.chunky(.secondary))
                        }
                    }
                }
            }
            if let report {
                Button { shared = LauncherShareItem(url: report) } label: { Label("Share crash report", systemImage: "doc.text.fill") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
            Button { shared = LauncherShareItem(url: Log.directory.appendingPathComponent("blockintouch.log")) } label: {
                Label("Share Blockintouch’s log", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.chunky(.secondary, fill: true))
            LauncherNote("Nothing is sent anywhere unless you share it.")
        } footer: {
            Button("DONE") { model.sheet = nil }.buttonStyle(.chunky(.primary, fill: true))
        }
        .task { await load() }
        .sheet(item: $shared) { item in LauncherShareSheet(items: [item.url]).ignoresSafeArea() }
    }

    private func load() async {
        let instance = instance, engine = profile.engine
        let result = try? await offMain {
            let found = CrashFiles.latest(instance, engine: engine)
            let blamed = (found?.diagnosis.turnOff ?? []).compactMap { CrashFiles.jar(ofMod: $0, in: instance) }
            return (found, Array(Set(blamed)).sorted { $0.lastPathComponent < $1.lastPathComponent },
                    CrashFiles.turnedOff(instance), CrashFiles.newestReport(instance))
        }
        if let result { (found, blamed, turnedOff, report) = result }
        loaded = true
    }

    private func change(_ work: () throws -> Void) {
        message = nil
        do {
            try work()
            model.revision += 1
        } catch {
            message = error.localizedDescription
        }
        Task { await load() }
    }
}
