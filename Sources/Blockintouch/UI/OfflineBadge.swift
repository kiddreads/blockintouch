import SwiftUI

/// The chunky "no network" sign. Only Java shows it: Bedrock is unaffected.
struct OfflineBadge: View {
    /// Just "OFFLINE", for narrow headers.
    var short = false
    var fill = false
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        if !model.network.isOnline && model.edition == .java {
            HStack(spacing: look.s(8)) {
                Image(systemName: "wifi.slash")
                Text(short ? "OFFLINE" : "OFFLINE — SINGLEPLAYER ONLY")
                    .lineLimit(2).minimumScaleFactor(0.7)
            }
            .font(look.font(16, .black))
            .foregroundStyle(.black)
            .padding(.horizontal, look.s(14))
            .frame(maxWidth: fill ? .infinity : nil, minHeight: look.s(short ? 56 : 48))
            .background(LauncherLook.sand, in: PixelCornerShape(step: 4))
            .overlay(PixelCornerShape(step: 4).strokeBorder(Color.black.opacity(0.45), lineWidth: 2))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Offline, singleplayer only")
        }
    }
}
