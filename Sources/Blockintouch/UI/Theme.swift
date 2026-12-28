// Colours, themes and block shapes, ported from Blockintosh's LauncherStyle.swift (AGPL-3.0).

import SwiftUI
import UIKit

/// The launcher's accent colour (LauncherSettings.theme), green by default.
enum LauncherAccent: String, CaseIterable, Identifiable {
    case green, blue, red, purple, orange

    var id: String { rawValue }
    var title: String { self == .green ? "Default (Green)" : rawValue.capitalized }

    private typealias RGB = (Double, Double, Double)
    private var rgb: (face: RGB, light: RGB, dark: RGB, text: RGB) {
        switch self {
        case .green: ((0.235, 0.522, 0.153), (0.322, 0.647, 0.208), (0.165, 0.392, 0.110), (0.52, 0.80, 0.36))
        case .blue: ((0.184, 0.420, 0.800), (0.290, 0.545, 0.910), (0.118, 0.290, 0.588), (0.47, 0.69, 1.00))
        case .red: ((0.745, 0.196, 0.196), (0.860, 0.318, 0.300), (0.545, 0.118, 0.118), (1.00, 0.49, 0.47))
        case .purple: ((0.490, 0.290, 0.780), (0.600, 0.420, 0.880), (0.345, 0.180, 0.580), (0.75, 0.60, 1.00))
        case .orange: ((0.850, 0.459, 0.118), (0.950, 0.580, 0.240), (0.620, 0.310, 0.059), (1.00, 0.69, 0.37))
        }
    }
    private static func color(_ value: RGB) -> Color { Color(red: value.0, green: value.1, blue: value.2) }
    var face: Color { Self.color(rgb.face) }
    var light: Color { Self.color(rgb.light) }
    var dark: Color { Self.color(rgb.dark) }
    var text: Color { Self.color(rgb.text) }
}

/// Everything a view needs to draw itself: theme, classic look, size. Passed down the environment.
struct LauncherLook: Equatable {
    var accent: LauncherAccent = .green
    /// The classic Blockintosh look: rounded panels, mint accent, light or dark appearance.
    var classic = false
    /// 1.0 chunky, 1.25 extra chunky.
    var scale: CGFloat = 1
    /// iPhone-sized layout.
    var compact = false
    /// Width of the page area, for choosing one or two columns.
    var contentWidth: CGFloat = 800

    /// A metric scaled for the chosen chunkiness.
    func s(_ value: CGFloat) -> CGFloat { (value * scale).rounded() }
    func font(_ size: CGFloat, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: s(size), weight: weight, design: design)
    }
    /// A corner: the classic look's radius, or the launcher layout's nearly square one.
    func radius(_ classicRadius: CGFloat, _ launcher: CGFloat = 8) -> CGFloat { classic ? classicRadius : launcher }
    var pagePadding: CGFloat { s(compact ? 16 : 28) }
    var isWide: Bool { contentWidth >= 860 * scale }
    /// Card columns that never ask for more room than the page has.
    func columns(_ minimum: CGFloat) -> [GridItem] {
        [GridItem(.adaptive(minimum: max(120, min(s(minimum), contentWidth - pagePadding * 2))), spacing: s(14), alignment: .top)]
    }

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> UIColor {
        UIColor(red: r, green: g, blue: b, alpha: a)
    }
    private static func adaptive(_ light: UIColor, _ dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    private static let classicMint = adaptive(rgb(0.13, 0.36, 0.30), rgb(0.80, 0.91, 0.88))
    private static let classicOnAccent = adaptive(.white, .black)
    private static let classicCanvas = adaptive(.white, .black)
    private static let classicFrame = adaptive(rgb(0.89, 0.90, 0.91), .black)
    private static let classicSurface = adaptive(rgb(0.97, 0.975, 0.98), rgb(0.066, 0.064, 0.070))
    private static let classicMuted = adaptive(rgb(0.34, 0.35, 0.37), rgb(0.58, 0.58, 0.60))
    private static let classicBorder = adaptive(UIColor.black.withAlphaComponent(0.10), UIColor.white.withAlphaComponent(0.10))
    private static let classicHeader = adaptive(rgb(0.95, 0.955, 0.96), rgb(0.085, 0.085, 0.09))
    private static let classicButton = adaptive(rgb(0.86, 0.87, 0.88), rgb(0.17, 0.17, 0.18))
    static let sand = adaptive(rgb(0.48, 0.27, 0.14), rgb(0.82, 0.63, 0.50))

    var mint: Color { classic ? Self.classicMint : accent.text }          // accent text, underlines, highlights
    var green: Color { accent.face }                                      // the Play button's face
    var onAccent: Color { classic ? Self.classicOnAccent : .white }
    var sidebar: Color { classic ? Self.classicFrame : Color(red: 0.122, green: 0.122, blue: 0.125) }          // #1F1F20
    var sidebarItem: Color { classic ? Self.classicSurface : Color(red: 0.165, green: 0.165, blue: 0.169) }    // #2A2A2B
    var sidebarSelected: Color { classic ? Self.classicButton : Color(red: 0.235, green: 0.235, blue: 0.239) }
    var header: Color { classic ? Self.classicHeader : Color(red: 0.149, green: 0.149, blue: 0.153) }          // #262627
    var content: Color { classic ? Self.classicCanvas : Color(red: 0.192, green: 0.196, blue: 0.200) }         // #313233
    var bar: Color { classic ? Self.classicHeader : Color(red: 0.137, green: 0.137, blue: 0.141) }
    var button: Color { classic ? Self.classicButton : Color(red: 0.282, green: 0.286, blue: 0.290) }          // #48494A
    var frame: Color { classic ? Self.classicFrame : Color(red: 0.149, green: 0.149, blue: 0.153) }
    var surface: Color { classic ? Self.classicSurface : Color(red: 0.118, green: 0.118, blue: 0.122) }
    var panel: Color { classic ? Self.classicSurface : header }
    var muted: Color { classic ? Self.classicMuted : Color(red: 0.69, green: 0.69, blue: 0.70) }
    var text: Color { .primary }
    var border: Color { classic ? Self.classicBorder : Color.white.opacity(0.09) }
}

private struct LauncherLookKey: EnvironmentKey {
    static let defaultValue = LauncherLook()
}

extension EnvironmentValues {
    var look: LauncherLook {
        get { self[LauncherLookKey.self] }
        set { self[LauncherLookKey.self] = newValue }
    }
}

/// The Minecraft Launcher's button outline: a rectangle with one pixel-sized step cut from each corner.
struct PixelCornerShape: InsettableShape {
    var step: CGFloat = 3
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let s = max(0, min(step, r.width / 2, r.height / 2))
        var path = Path()
        path.move(to: CGPoint(x: r.minX + s, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - s, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - s, y: r.minY + s))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + s))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - s))
        path.addLine(to: CGPoint(x: r.maxX - s, y: r.maxY - s))
        path.addLine(to: CGPoint(x: r.maxX - s, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + s, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + s, y: r.maxY - s))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY - s))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + s))
        path.addLine(to: CGPoint(x: r.minX + s, y: r.minY + s))
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> PixelCornerShape {
        var shape = self
        shape.inset += amount
        return shape
    }
}

/// A raised block with a lighter top edge and a darker bottom edge: the Play button's look at any size.
struct BlockBevel: View {
    var accent: LauncherAccent
    var pressed = false
    var enabled = true
    var bevel: CGFloat = 6
    var disabledFace: Color

    var body: some View {
        let face: Color = !enabled ? disabledFace : pressed ? accent.dark : accent.face
        ZStack(alignment: .top) {
            Rectangle().fill(enabled ? accent.dark : Color.black.opacity(0.35))
            Rectangle().fill(face).padding(.bottom, pressed ? bevel / 2 : bevel)
            Rectangle().fill(Color.white.opacity(enabled ? (pressed ? 0.08 : 0.22) : 0.08)).frame(height: bevel / 1.5)
        }
        .clipShape(PixelCornerShape(step: 4))
        .overlay(PixelCornerShape(step: 4).strokeBorder(Color.black.opacity(0.55), lineWidth: 1.5))
    }
}
