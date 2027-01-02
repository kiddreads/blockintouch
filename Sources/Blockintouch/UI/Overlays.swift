// The progress bar, toasts and big alert cards that float over every page.

import SwiftUI

struct LauncherOverlays: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @ObservedObject private var downloads = ContentJobs.shared

    var body: some View {
        VStack(spacing: 0) {
            if let toast = model.inbox.toast {
                LauncherToast(notice: toast)
                    .padding(look.s(12))
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer(minLength: 0).allowsHitTesting(false)
            ForEach(downloads.jobs.suffix(3)) { job in
                LauncherProgressCard(progress: job.progress, cancel: { downloads.cancel(job.id) })
                    .frame(maxWidth: look.s(620))
                    .shadow(color: .black.opacity(0.4), radius: 18, y: 6)
                    .padding(.horizontal, look.s(16))
                    .padding(.bottom, model.working == nil ? look.s(16) + (look.compact ? look.s(72) : 0) : look.s(8))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let working = model.working {
                LauncherProgressCard(progress: working)
                    .frame(maxWidth: look.s(620))
                    .shadow(color: .black.opacity(0.4), radius: 18, y: 6)
                    .padding(look.s(16))
                    .padding(.bottom, look.compact ? look.s(72) : 0)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.inbox.toast)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.working == nil)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: downloads.jobs.count)
    }
}

/// An "achievement" style flash for something that just happened.
struct LauncherToast: View {
    let notice: LauncherNotice
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        Button { model.inbox.dismissToast() } label: {
            HStack(spacing: look.s(14)) {
                Image(systemName: notice.symbol).font(look.font(28, .bold))
                    .foregroundStyle(notice.kind == .warning ? LauncherLook.sand : look.mint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.title).font(look.font(18, .heavy)).lineLimit(2)
                    Text(notice.message).font(look.font(15)).foregroundStyle(look.muted).lineLimit(2)
                }
                .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, look.s(20)).padding(.vertical, look.s(12))
            .frame(minHeight: look.s(64))
            .background(look.surface, in: PixelCornerShape(step: 4))
            .overlay(PixelCornerShape(step: 4).strokeBorder(look.mint.opacity(0.5), lineWidth: 2))
            .shadow(color: .black.opacity(0.4), radius: 14, y: 5)
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityHint("Dismisses the message")
    }
}

struct LauncherAlertCard: View {
    let alert: LauncherAlert
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()
                .accessibilityHidden(true)
            ViewThatFits(in: .vertical) {
                card
                ScrollView { card }
            }
            .frame(maxWidth: look.s(520))
            .padding(look.s(20))
        }
        .accessibilityAddTraits(.isModal)
        .transition(.opacity)
    }

    private var card: some View {
        VStack(spacing: look.s(16)) {
            Image(systemName: alert.symbol).font(look.font(40, .bold)).foregroundStyle(LauncherLook.sand)
            Text(alert.title).font(look.font(26, .heavy)).multilineTextAlignment(.center)
            Text(alert.message).font(look.font(18)).foregroundStyle(look.muted)
                .multilineTextAlignment(.center).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: look.s(10)) {
                ForEach(Array(alert.actions.enumerated()), id: \.element.id) { index, action in
                    let kind: ChunkyButtonStyle.Kind = action.destructive ? .destructive
                        : index == 0 ? .primary : .secondary
                    Button(action.title) {
                        model.alert = nil
                        action.run()
                    }
                    .buttonStyle(.chunky(kind, fill: true, height: 60))
                }
            }
            .padding(.top, look.s(6))
        }
        .padding(look.s(26))
        .frame(maxWidth: .infinity)
        .background(look.panel, in: RoundedRectangle(cornerRadius: look.radius(30, 10)))
        .overlay(RoundedRectangle(cornerRadius: look.radius(30, 10)).strokeBorder(look.border, lineWidth: 2))
    }
}
