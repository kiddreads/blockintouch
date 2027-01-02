// What came of converting one or several .jar mods, and the way to play them unchanged in Geode or Classic Java.

import SwiftUI

struct JarReportSheet: View {
    let batch: JarBatch
    let profile: GameProfile
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        LauncherSheetScaffold(title: batch.reports.count == 1 ? batch.reports[0].name : "\(batch.reports.count) mods",
                              subtitle: "Converted for " + profile.name,
                              close: { model.sheet = nil }) {
            ForEach(batch.reports) { report in panel(report) }
        } footer: {
            Button("Done") { model.sheet = nil }.buttonStyle(.chunky(.secondary, fill: true))
        }
    }

    private func panel(_ report: JarReport) -> some View {
        LauncherPanel(title: "") {
            VStack(alignment: .leading, spacing: look.s(8)) {
                Text(report.name).font(look.font(20, .heavy)).lineLimit(2)
                Text(details(report)).font(look.font(15)).foregroundStyle(look.muted).lineLimit(2)
                Text(report.verdict).font(look.font(18, .bold))
                    .foregroundStyle(report.kind == .full || report.kind == .partial ? look.mint : look.text)
                if !report.converted.isEmpty { LauncherNote("Converted: " + report.converted.joined(separator: ", ") + ".") }
                if !report.notConverted.isEmpty { LauncherNote("Not converted: " + report.notConverted.joined(separator: ", ") + ".") }
                ForEach(report.notes, id: \.self) { LauncherNote($0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            classic(report)
        }
    }

    private func details(_ report: JarReport) -> String {
        [report.version, report.loaders.map(\.title).joined(separator: ", "),
         report.minecraft.map { "Minecraft " + $0 } ?? "", report.fileName]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Geode plays them unchanged where it is built in, else Classic Java.
    private var engine: EngineKind { EmbeddedGeode.included ? .geode : .amethyst }

    private func lacksFabricAPI(_ report: JarReport) -> Bool {
        let going = Set(report.classicJars(in: batch.reports, for: engine))
        return report.needsFabricAPI && !batch.reports.contains { other in
            other.modID.hasPrefix("fabric") && other.jar.map(going.contains) == true
        }
    }

    /// Only for mods that lose something here.
    @ViewBuilder private func classic(_ report: JarReport) -> some View {
        if (EmbeddedGeode.included || EmbeddedJava.included) && [.partial, .codeOnly, .nothing, .failed].contains(report.kind) && !report.loaders.isEmpty {
            if engine == .amethyst && !EmbeddedJava.active {
                LauncherNote("To play it unchanged, turn on built-in Java in Classic Java setup.")
            } else if let loader = report.loader(for: engine), let version = report.minecraft, report.jar != nil {
                if lacksFabricAPI(report) {
                    LauncherNote("It also needs Fabric API: convert that jar together with this one, or add it on Worlds & Content.")
                }
                Button { model.playUnchanged(report, among: batch.reports, with: engine) } label: {
                    Label("Play unchanged in \(engine.title) (\(loader.title) \(version))", systemImage: engine == .geode ? "diamond.fill" : "cup.and.saucer.fill")
                }
                .buttonStyle(.chunky(.primary, fill: true))
            } else if report.loader(for: engine) == nil {
                LauncherNote("Classic Java installs only Fabric and Quilt itself. For \(report.loaders[0].title), use Amethyst’s launcher.")
            }
        }
    }
}
