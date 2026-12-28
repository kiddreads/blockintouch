// Launch activity and notifications.

import SwiftUI
import UIKit

struct ActivityPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        LauncherPageShell(title: "Activity", subtitle: "What the launcher has been doing") {
            Button {
                UIPasteboard.general.string = model.log.shown
                model.inbox.post(.info, "Log copied", "Paste it wherever you need it.")
            } label: { Label("Copy log", systemImage: "doc.on.doc.fill") }
                .buttonStyle(.chunkyPrimary)
            Button { model.log.clear() } label: { Label("Clear", systemImage: "trash.fill") }
                .buttonStyle(.chunkySecondary)
        } content: {
            LauncherColumns {
                ActivityLogPanel(log: model.log, lines: nil)
            } aside: {
                LauncherPanel(title: "NOTIFICATIONS") { NotificationList() }
            }
        }
    }
}

/// The live output: the only view that watches the log. `lines` shows just the newest ones.
struct ActivityLogPanel: View {
    @ObservedObject var log: LauncherActivityLog
    var lines: Int?
    @Environment(\.look) private var look

    var body: some View {
        LauncherPanel(title: "LAUNCH ACTIVITY") {
            Text(text)
                .font(look.font(15, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(look.s(14))
                .background(Color.black.opacity(look.classic ? 0.06 : 0.35), in: RoundedRectangle(cornerRadius: look.radius(16)))
        }
    }

    private var text: String {
        if log.shown.isEmpty { return "Ready when you are.\nLauncher output will appear here." }
        guard let lines else { return log.shown }
        return log.shown.split(separator: "\n").suffix(lines).joined(separator: "\n")
    }
}

struct NotificationList: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        if model.inbox.items.isEmpty {
            LauncherEmpty(title: "No notifications yet", message: "Imports, sign-ins and launches show up here.",
                          symbol: "bell.fill")
        } else {
            LazyVStack(spacing: look.s(10)) {
                ForEach(model.inbox.items) { item in
                    HStack(alignment: .top, spacing: look.s(12)) {
                        Image(systemName: item.symbol).font(look.font(22))
                            .foregroundStyle(item.kind == .warning ? LauncherLook.sand : look.mint)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(item.title).font(look.font(17, .bold))
                                if !item.read { Circle().fill(look.mint).frame(width: 8, height: 8) }
                            }
                            Text(item.message).font(look.font(15)).foregroundStyle(look.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                .font(look.font(13)).foregroundStyle(look.muted)
                        }
                        Spacer(minLength: 0)
                        Button { model.inbox.dismiss(item.id) } label: {
                            Image(systemName: "xmark").font(look.font(16, .bold))
                                .frame(width: look.s(56), height: look.s(56))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ChunkyTileStyle())
                        .accessibilityLabel("Dismiss " + item.title)
                    }
                    .padding(look.s(12))
                    .background(look.surface, in: RoundedRectangle(cornerRadius: look.radius(16)))
                }
            }
        }
    }
}

struct NotificationsSheet: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        LauncherSheetScaffold(title: "Notifications", close: { model.sheet = nil }) {
            NotificationList()
        } footer: {
            HStack(spacing: look.s(12)) {
                Button("Clear all") { model.inbox.clear() }
                    .buttonStyle(.chunky(.secondary, fill: true))
                    .disabled(model.inbox.items.isEmpty)
                Button("Activity log") {
                    model.sheet = nil
                    model.page = .activity
                }
                .buttonStyle(.chunky(.primary, fill: true))
            }
        }
        .onDisappear { model.inbox.markAllRead() }
    }
}
