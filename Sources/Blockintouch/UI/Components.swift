// Shared building blocks, ported from Blockintosh's page shell, panels and empty states.

import SwiftUI
import UIKit

// MARK: - Bundled artwork

/// Loose image files from Resources/, loaded once.
@MainActor
enum LauncherArt {
    private static var cache: [String: UIImage] = [:]

    static func image(_ file: String) -> UIImage? {
        let file = renamed[file] ?? file
        if let cached = cache[file] { return cached }
        let name = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        let image = Bundle.main.path(forResource: name, ofType: ext).flatMap(UIImage.init(contentsOfFile:))
            ?? UIImage(named: file)
        cache[file] = image
        return image
    }

    // Original artwork, drawn by tools/art/render.swift.
    nonisolated static let grassBlock = "block-grass.png"
    nonisolated static let worldsBlock = "block-world.png"
    nonisolated static let bedrockBlock = "block-stone.png"
    /// The app icon's block with its touch ripple, for headers.
    nonisolated static let appBlock = "block-touch.png"
    nonisolated static let javaKeyArt = "art-java.png"
    nonisolated static let iosKeyArt = "art-bedrock.png"
    nonisolated static let defaultBackground = "bg-default.png"
    nonisolated static let worldsBackground = "bg-worlds.png"
    nonisolated static let modsBackground = "bg-mods.png"
    nonisolated static let bell = "glyph-bell.png"
    nonisolated static let palette = "glyph-palette.png"
    nonisolated static let trash = "glyph-trash.png"
    nonisolated static let pencil = "glyph-pencil.png"

    /// Pictures earlier versions bundled, which saved profiles may still name as their icon.
    nonisolated static let renamed = [
        "minecraft-block.png": grassBlock, "worlds-block.png": worldsBlock, "bedrock-sidebar-block.png": bedrockBlock,
        "java-key-art.webp": javaKeyArt, "ios-edition-art.webp": iosKeyArt,
        "launcher-default-background.png": defaultBackground, "worlds-card-background.png": worldsBackground,
        "mods-card-background.png": modsBackground,
    ]
}

/// A bundled picture that fits its frame; `pixel` keeps tiny pixel art sharp and tinted.
struct LauncherAssetImage: View {
    let file: String
    var pixel = false
    var fallback = "cube.fill"

    var body: some View {
        if let image = LauncherArt.image(file) {
            Image(uiImage: image)
                .renderingMode(pixel ? .template : .original)
                .interpolation(pixel ? .none : .high)
                .resizable()
                .scaledToFit()
                .accessibilityHidden(true)
        } else {
            Image(systemName: fallback).resizable().scaledToFit().accessibilityHidden(true)
        }
    }
}

/// Key art filling a frame, clipped, and never catching touches outside it.
struct LauncherKeyArt: View {
    let file: String
    var fallback = LauncherArt.defaultBackground
    @Environment(\.look) private var look

    var body: some View {
        GeometryReader { geometry in
            if let image = LauncherArt.image(file) ?? LauncherArt.image(fallback) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            } else {
                BlockLandscape()
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Blockintosh's drawn block landscape, used when a picture is missing.
struct BlockLandscape: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Color(red: 0.14, green: 0.24, blue: 0.25), Color(red: 0.025, green: 0.055, blue: 0.06)]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            let unit = size.width / 14
            for row in 0..<5 {
                for column in 0..<16 {
                    let x = CGFloat(column - row) * unit + size.width * 0.25
                    let y = CGFloat(column + row) * unit * 0.36 + size.height * 0.40
                    let height = CGFloat((column * 13 + row * 7) % 4 + 1) * unit * 0.45
                    var top = Path()
                    top.addLines([CGPoint(x: x, y: y - height), CGPoint(x: x + unit, y: y - height + unit * 0.36),
                                  CGPoint(x: x, y: y - height + unit * 0.72), CGPoint(x: x - unit, y: y - height + unit * 0.36)])
                    top.closeSubpath()
                    var left = Path()
                    left.addLines([CGPoint(x: x - unit, y: y - height + unit * 0.36), CGPoint(x: x, y: y - height + unit * 0.72),
                                   CGPoint(x: x, y: y + unit * 0.72), CGPoint(x: x - unit, y: y + unit * 0.36)])
                    left.closeSubpath()
                    var right = Path()
                    right.addLines([CGPoint(x: x + unit, y: y - height + unit * 0.36), CGPoint(x: x, y: y - height + unit * 0.72),
                                    CGPoint(x: x, y: y + unit * 0.72), CGPoint(x: x + unit, y: y + unit * 0.36)])
                    right.closeSubpath()
                    context.fill(left, with: .color(Color(red: 0.10, green: 0.20, blue: 0.15)))
                    context.fill(right, with: .color(Color(red: 0.07, green: 0.12, blue: 0.11)))
                    context.fill(top, with: .color(Color(red: 0.27, green: 0.39, blue: 0.27)))
                    context.stroke(top, with: .color(.white.opacity(0.05)), lineWidth: 0.5)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Page layout

/// A scrolling page with a heading, its main actions and a note, over optional artwork.
struct LauncherPageShell<Actions: View, Content: View>: View {
    let title: String
    let subtitle: String
    var artwork: String? = nil
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: look.s(22)) {
                if let artwork {
                    header
                        .padding(look.s(20))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            ZStack {
                                LauncherKeyArt(file: artwork)
                                LinearGradient(colors: [.black.opacity(0.82), .black.opacity(0.45), .black.opacity(0.15)],
                                               startPoint: .leading, endPoint: .trailing)
                            }
                        }
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: look.radius(24)))
                        .overlay(RoundedRectangle(cornerRadius: look.radius(24)).strokeBorder(look.border))
                        .environment(\.colorScheme, .dark)
                } else {
                    header
                }
                content
            }
            .padding(look.pagePadding)
            .frame(maxWidth: 1400, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: look.s(12)) {
            Text(title).font(look.font(look.compact ? 28 : 34, .heavy))
                .shadow(color: .black.opacity(look.classic ? 0 : 0.35), radius: 3, y: 1)
            Text(subtitle).font(look.font(17, .medium)).opacity(0.8)
                .fixedSize(horizontal: false, vertical: true)
            LauncherFlow(spacing: look.s(12)) { actions }
        }
    }
}

/// Lays buttons out in a row and wraps them when they no longer fit.
struct LauncherFlow: Layout {
    var spacing: CGFloat = 12

    private func arrange(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > width { size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if x > 0 && x + size.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: subviews.isEmpty ? 0 : y + row))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .greatestFiniteMagnitude, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(width: bounds.width, subviews: subviews).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }
}

/// Main column and a side column on wide screens; stacked otherwise.
struct LauncherColumns<Main: View, Aside: View>: View {
    @ViewBuilder var main: Main
    @ViewBuilder var aside: Aside
    @Environment(\.look) private var look

    var body: some View {
        if look.isWide {
            HStack(alignment: .top, spacing: look.s(20)) {
                VStack(spacing: look.s(20)) { main }.frame(maxWidth: .infinity)
                VStack(spacing: look.s(20)) { aside }.frame(width: look.s(360))
            }
        } else {
            VStack(spacing: look.s(20)) {
                main
                aside
            }
        }
    }
}

/// A titled card.
struct LauncherPanel<Content: View>: View {
    let title: String
    var badge: String? = nil
    var selected = false
    @ViewBuilder var content: Content
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: look.s(16)) {
            if !title.isEmpty || badge != nil {
                HStack {
                    Text(title).font(look.font(14, .heavy)).tracking(1.2).foregroundStyle(look.muted)
                    Spacer(minLength: 0)
                    if let badge { Text(badge).font(look.font(14, .bold)).foregroundStyle(look.mint) }
                }
            }
            content.font(look.font(17, .medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(look.s(20))
        .background(look.panel, in: RoundedRectangle(cornerRadius: look.radius(26), style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: look.radius(26), style: .continuous)
            .strokeBorder(selected ? look.mint : look.border, lineWidth: selected ? 3 : 1.5))
    }
}

struct LauncherDivider: View {
    @Environment(\.look) private var look
    var body: some View { Rectangle().fill(look.text.opacity(0.09)).frame(height: 1) }
}

struct LauncherNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    @Environment(\.look) private var look

    var body: some View {
        Text(text).font(look.font(17)).foregroundStyle(look.muted)
            .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
    }
}

struct LauncherDetail: View {
    let title: String
    let value: String
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: look.s(12)) {
            Text(title).foregroundStyle(look.muted)
            Spacer(minLength: 0)
            Text(value).fontWeight(.bold).multilineTextAlignment(.trailing).lineLimit(3)
        }
        .font(look.font(17))
        .accessibilityElement(children: .combine)
    }
}

struct LauncherBadge: View {
    let text: String
    var symbol: String? = nil
    var tint: Color? = nil
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(look.font(14, .heavy))
        .foregroundStyle(tint ?? look.mint)
        .padding(.horizontal, look.s(10)).padding(.vertical, look.s(6))
        .background((tint ?? look.mint).opacity(0.14), in: RoundedRectangle(cornerRadius: look.radius(14, 4)))
    }
}

struct LauncherEmpty: View {
    let title: String
    let message: String
    var symbol = "cube.fill"
    var art: String? = nil
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: look.s(14)) {
            Group {
                if let art { LauncherAssetImage(file: art).padding(look.s(16)) }
                else { Image(systemName: symbol).font(look.font(36)) }
            }
            .foregroundStyle(look.mint)
            .frame(width: look.s(96), height: look.s(96))
            .background(look.surface, in: Circle())
            Text(title).font(look.font(22, .heavy)).multilineTextAlignment(.center)
            LauncherNote(message).multilineTextAlignment(.center).frame(maxWidth: look.s(420))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, look.s(32))
    }
}

/// A big "do this next" card: what's wrong, and the button that fixes it.
struct LauncherGuidanceCard: View {
    let title: String
    let message: String
    var symbol = "exclamationmark.triangle.fill"
    var buttonTitle: String? = nil
    var action: () -> Void = {}
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: look.s(14)) {
            HStack(alignment: .top, spacing: look.s(14)) {
                Image(systemName: symbol).font(look.font(32, .bold)).foregroundStyle(LauncherLook.sand)
                    .frame(width: look.s(48))
                VStack(alignment: .leading, spacing: look.s(6)) {
                    Text(title).font(look.font(22, .heavy))
                    LauncherNote(message)
                }
                Spacer(minLength: 0)
            }
            if let buttonTitle {
                Button(buttonTitle, action: action).buttonStyle(.chunky(.primary, fill: true, height: 64))
            }
        }
        .padding(look.s(20))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(look.panel, in: RoundedRectangle(cornerRadius: look.radius(26)))
        .overlay(RoundedRectangle(cornerRadius: look.radius(26)).strokeBorder(LauncherLook.sand.opacity(0.6), lineWidth: 2))
    }
}

/// One numbered instruction.
struct LauncherStep: View {
    let number: Int
    let title: String
    let detail: String
    var done = false
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .top, spacing: look.s(14)) {
            ZStack {
                Circle().fill(done ? look.mint : look.mint.opacity(0.16))
                if done { Image(systemName: "checkmark").foregroundStyle(look.classic ? look.onAccent : .black) }
                else { Text("\(number)").foregroundStyle(look.mint) }
            }
            .font(look.font(19, .heavy, design: .monospaced))
            .frame(width: look.s(44), height: look.s(44))
            VStack(alignment: .leading, spacing: look.s(4)) {
                Text(title).font(look.font(19, .bold))
                LauncherNote(detail)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Progress

/// The ring shared by launch, import and sign-in.
struct LauncherProgressRing: View {
    var fraction: Double? = nil
    var symbol = "arrow.down"
    var tint: Color? = nil
    var size: CGFloat = 40
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || fraction != nil)) { context in
            let rotation = reduceMotion || fraction != nil ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4 * 360
            let color = tint ?? look.mint
            ZStack {
                Circle().stroke(color.opacity(0.18), lineWidth: 5)
                Circle().trim(from: 0, to: fraction ?? 0.23)
                    .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90 + rotation))
                if !symbol.isEmpty {
                    Image(systemName: symbol).font(.system(size: size * 0.4, weight: .bold)).foregroundStyle(color)
                }
            }
            .frame(width: size, height: size)
        }
        .accessibilityHidden(true)
    }
}

/// A long operation: title, detail and bar.
struct LauncherProgressCard: View {
    let progress: TaskProgress
    var cancel: (() -> Void)? = nil
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: look.s(14)) {
            LauncherProgressRing(fraction: progress.fraction, size: look.s(44))
            VStack(alignment: .leading, spacing: look.s(6)) {
                HStack {
                    Text(progress.title).font(look.font(17, .heavy)).lineLimit(2)
                    Spacer(minLength: 0)
                    if let fraction = progress.fraction {
                        Text("\(Int(min(1, max(0, fraction)) * 100))%").font(look.font(17, .heavy)).monospacedDigit()
                    }
                }
                if let fraction = progress.fraction {
                    ProgressView(value: min(1, max(0, fraction))).progressViewStyle(.linear).tint(look.mint)
                } else {
                    ProgressView().progressViewStyle(.linear).tint(look.mint)
                }
                if !progress.detail.isEmpty {
                    Text(progress.detail).font(look.font(15)).foregroundStyle(look.muted).lineLimit(2).monospacedDigit()
                }
            }
            if let cancel {
                Button(action: cancel) { Image(systemName: "xmark") }.buttonStyle(.chunkyDestructive)
                    .accessibilityLabel("Cancel")
            }
        }
        .padding(look.s(16))
        .background(look.header, in: RoundedRectangle(cornerRadius: look.radius(22)))
        .overlay(RoundedRectangle(cornerRadius: look.radius(22)).strokeBorder(look.mint.opacity(0.45), lineWidth: 1.5))
        .accessibilityElement(children: .contain)
    }
}

// MARK: - System bridges

/// The system share sheet (hand an IPA to LiveContainer, send a world).
struct LauncherShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct LauncherShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// A sheet's frame: a big title, a close button and scrolling content.
struct LauncherSheetScaffold<Content: View, Footer: View>: View {
    let title: String
    var subtitle: String? = nil
    let close: () -> Void
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: look.s(14)) {
                LauncherAssetImage(file: LauncherArt.grassBlock).frame(width: look.s(44), height: look.s(44))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(look.font(24, .heavy)).lineLimit(2).minimumScaleFactor(0.7)
                    if let subtitle { Text(subtitle).font(look.font(15)).foregroundStyle(look.muted).lineLimit(2) }
                }
                Spacer(minLength: 0)
                Button(action: close) { ChunkyIcon(symbol: "xmark") }.buttonStyle(ChunkyTileStyle())
                    .accessibilityLabel("Close")
            }
            .padding(look.s(18))
            LauncherDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: look.s(18)) { content }
                    .padding(look.s(18))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            footer
                .padding(.horizontal, look.s(18))
                .padding(.vertical, look.s(10))
        }
        .background(look.content)
    }
}

// MARK: - Portraits

/// A player's face cut from their Java skin, else their initial on a block.
struct LauncherPortrait: View {
    let name: String
    var skinURL: String? = nil
    var size: CGFloat = 56
    @Environment(\.look) private var look
    @State private var face: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.18).fill(look.frame)
            if let face {
                Image(uiImage: face).resizable().interpolation(.none)
                    .frame(width: size * 0.8, height: size * 0.8)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.08))
            } else {
                Text(String(name.first ?? "?").uppercased())
                    .font(.system(size: size * 0.46, weight: .black))
                    .foregroundStyle(look.mint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: skinURL) { face = await LauncherSkinFaces.face(skinURL) }
    }
}

/// Skin textures from Minecraft's own server: the 8×8 face with the hat layer over it.
@MainActor
enum LauncherSkinFaces {
    private static var faces: [String: UIImage] = [:]

    static func face(_ address: String?) async -> UIImage? {
        guard let address else { return nil }
        if let face = faces[address] { return face }
        // profile responses often give http links, which App Transport Security refuses
        let secure = address.hasPrefix("http://") ? "https://" + address.dropFirst("http://".count) : address
        guard let url = URL(string: secure), url.scheme == "https",
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let skin = UIImage(data: data)?.cgImage,
              let head = skin.cropping(to: CGRect(x: 8, y: 8, width: 8, height: 8)) else { return nil }
        let hat = skin.cropping(to: CGRect(x: 40, y: 8, width: 8, height: 8))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 64, height: 64)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            context.cgContext.interpolationQuality = .none
            UIImage(cgImage: head).draw(in: CGRect(origin: .zero, size: size))
            if let hat { UIImage(cgImage: hat).draw(in: CGRect(origin: .zero, size: size)) }
        }
        faces[address] = image
        return image
    }
}

// MARK: - Text

enum LauncherFormat {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func playtime(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return seconds > 0 ? "Under a minute" : "Not played yet" }
        let hours = minutes / 60
        return hours > 0 ? "\(hours) h \(minutes % 60) min" : "\(minutes) min"
    }

    static func lastPlayed(_ date: Date?) -> String {
        guard let date else { return "Never played" }
        if abs(date.timeIntervalSinceNow) < 60 { return "Played just now" }
        return "Played " + date.formatted(.relative(presentation: .named))
    }
}

extension GameProfile {
    var launcherVersionText: String {
        let loaderName = loader.map { " · " + $0.capitalized } ?? ""
        switch engine {
        case .bedrockIPA: return version.isEmpty ? "No build chosen" : "Build " + version
        case .horizon, .amethyst: return (version.isEmpty ? "No version chosen" : "Minecraft " + version) + loaderName
        }
    }

    var launcherSubtitle: String { engine.title + " · " + launcherVersionText }
}

/// A profile's icon: a bundled block or an SF Symbol.
struct LauncherProfileIcon: View {
    let icon: String
    var size: CGFloat = 56
    @Environment(\.look) private var look

    static let choices = [LauncherArt.grassBlock, LauncherArt.bedrockBlock, LauncherArt.worldsBlock, "cube.fill",
                          "hammer.fill", "flame.fill", "leaf.fill", "bolt.fill", "star.fill", "shield.fill",
                          "mountain.2.fill", "sparkles"]

    var body: some View {
        Group {
            if icon.contains(".png") || icon.contains(".webp") {
                LauncherAssetImage(file: icon)
            } else {
                Image(systemName: UIImage(systemName: icon) == nil ? "cube.fill" : icon)
                    .font(.system(size: size * 0.55, weight: .bold))
                    .foregroundStyle(look.mint)
            }
        }
        .padding(size * 0.1)
        .frame(width: size, height: size)
        .background(look.surface, in: RoundedRectangle(cornerRadius: size * 0.18))
        .accessibilityHidden(true)
    }
}
