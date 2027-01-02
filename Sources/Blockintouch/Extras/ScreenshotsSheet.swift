// The screenshots an installation's game has taken: look, share, delete.

import ImageIO
import SwiftUI

struct ScreenshotsSheet: View {
    let profile: GameProfile
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var files: [URL] = []
    @State private var loaded = false
    @State private var opened: Screenshot?

    private struct Screenshot: Identifiable {
        var url: URL
        var id: String { url.path }
    }

    private var folder: URL { AppPaths.instance(profile).appendingPathComponent("screenshots", isDirectory: true) }

    var body: some View {
        LauncherSheetScaffold(title: "Screenshots", subtitle: profile.name, close: { model.sheet = nil }) {
            if loaded && files.isEmpty {
                LauncherEmpty(title: "No screenshots yet", message: "Take one in the game with F2, and it appears here.",
                              symbol: "photo.fill")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: look.s(180)), spacing: look.s(10))], spacing: look.s(10)) {
                ForEach(files, id: \.self) { file in
                    Button { opened = Screenshot(url: file) } label: {
                        ScreenshotPicture(file: file, side: 480)
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: look.radius(14)))
                    }
                    .buttonStyle(ChunkyTileStyle())
                    .accessibilityLabel(file.deletingPathExtension().lastPathComponent)
                }
            }
        } footer: {
            Button("DONE") { model.sheet = nil }.buttonStyle(.chunky(.primary, fill: true))
        }
        .task { await load() }
        .fullScreenCover(item: $opened) { shot in
            ScreenshotViewer(file: shot.url) { deleted in
                opened = nil
                if deleted { Task { await load() } }
            }
            .environment(\.look, look)
        }
    }

    private func load() async {
        let folder = folder
        files = (try? await offMain {
            let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                     options: .skipsHiddenFiles)) ?? []
            return all.filter { ["png", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
                .sorted { Files.modified($0) > Files.modified($1) }
        }) ?? []
        loaded = true
    }
}

/// A picture read at the size it is shown, off the main thread.
private struct ScreenshotPicture: View {
    let file: URL
    let side: Int
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color.black.opacity(0.4)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            }
        }
        .task(id: file) {
            let file = file, side = side
            image = try? await offMain {
                guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: side,
                ] as CFDictionary)
            }
        }
    }
}

private struct ScreenshotViewer: View {
    let file: URL
    let close: (_ deleted: Bool) -> Void
    @Environment(\.look) private var look
    @State private var sharing = false
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 12) {
            ScreenshotPicture(file: file, side: 2732)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 12) {
                Button("CLOSE") { close(false) }.buttonStyle(.chunky(.secondary, fill: true))
                Button { sharing = true } label: { Label("SHARE", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.chunky(.primary, fill: true))
                Button { confirming = true } label: { Image(systemName: "trash.fill") }
                    .buttonStyle(.chunkyDestructive)
                    .accessibilityLabel("Delete this screenshot")
            }
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $sharing) { LauncherShareSheet(items: [file]).ignoresSafeArea() }
        .confirmationDialog("Delete this screenshot?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                try? FileManager.default.removeItem(at: file)
                close(true)
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
