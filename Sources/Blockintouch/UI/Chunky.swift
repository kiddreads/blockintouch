// Chunky touch controls: every hit target is at least 56 pt, scaled by the chosen UI size.

import SwiftUI
import UIKit

/// Light taps under the finger.
@MainActor
enum ChunkyHaptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let heavy = UIImpactFeedbackGenerator(style: .medium)
    private static let notify = UINotificationFeedbackGenerator()

    static func tap() { light.impactOccurred() }
    static func press() { heavy.impactOccurred() }
    static func success() { notify.notificationOccurred(.success) }
    static func failure() { notify.notificationOccurred(.error) }
}

// MARK: - Buttons

/// The launcher's block buttons: primary (theme colour), secondary (flat grey) and destructive (red).
struct ChunkyButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive }
    var kind: Kind = .secondary
    var fill = false
    var height: CGFloat = 56

    func makeBody(configuration: Configuration) -> some View {
        ChunkyButtonBody(configuration: configuration, kind: kind, fill: fill, height: height)
    }
}

private struct ChunkyButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: ChunkyButtonStyle.Kind
    let fill: Bool
    let height: CGFloat
    @Environment(\.look) private var look
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(look.font(17, .heavy))
            .multilineTextAlignment(.center)
            .foregroundStyle(foreground)
            .padding(.horizontal, look.s(20))
            .padding(.vertical, look.s(8))
            .frame(maxWidth: fill ? .infinity : nil, minHeight: look.s(height))
            .background { background(pressed: pressed) }
            .contentShape(Rectangle())
            .scaleEffect(pressed && !reduceMotion ? 0.95 : 1)
            .opacity(enabled ? 1 : 0.55)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.7), value: pressed)
            .onChange(of: pressed) { _, down in if down { ChunkyHaptics.tap() } }
    }

    private var foreground: Color {
        if !enabled { return look.muted }
        switch kind {
        case .primary: return look.classic ? look.onAccent : .white
        case .destructive: return .white
        case .secondary: return look.classic ? look.mint : .white
        }
    }

    @ViewBuilder private func background(pressed: Bool) -> some View {
        if look.classic {
            let color: Color = kind == .primary ? look.mint : kind == .destructive ? LauncherAccent.red.face : look.button
            Capsule().fill(enabled ? color : look.button).opacity(pressed ? 0.8 : 1)
        } else if kind == .secondary {
            ZStack {
                PixelCornerShape().fill(pressed ? look.sidebar : look.button)
                PixelCornerShape().strokeBorder(Color.white.opacity(0.12), lineWidth: 1.5)
            }
        } else {
            BlockBevel(accent: kind == .destructive ? .red : look.accent, pressed: pressed, enabled: enabled, bevel: 4,
                       disabledFace: look.button)
        }
    }
}

extension ButtonStyle where Self == ChunkyButtonStyle {
    static var chunkyPrimary: ChunkyButtonStyle { ChunkyButtonStyle(kind: .primary) }
    static var chunkySecondary: ChunkyButtonStyle { ChunkyButtonStyle(kind: .secondary) }
    static var chunkyDestructive: ChunkyButtonStyle { ChunkyButtonStyle(kind: .destructive) }
    static func chunky(_ kind: ChunkyButtonStyle.Kind = .secondary, fill: Bool = false, height: CGFloat = 56) -> ChunkyButtonStyle {
        ChunkyButtonStyle(kind: kind, fill: fill, height: height)
    }
}

/// The big Play button: a raised green block with heavy white type; red as Cancel.
struct PlayButtonStyle: ButtonStyle {
    var stop = false
    var height: CGFloat = 84

    func makeBody(configuration: Configuration) -> some View {
        PlayButtonBody(configuration: configuration, stop: stop, height: height)
    }
}

private struct PlayButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let stop: Bool
    let height: CGFloat
    @Environment(\.look) private var look
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(look.font(28, .black))
            .tracking(2)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(enabled ? Color.white : Color.white.opacity(0.6))
            .shadow(color: .black.opacity(enabled ? 0.45 : 0), radius: 0, x: 1.5, y: 2.5)
            .padding(.horizontal, look.s(16))
            .frame(maxWidth: .infinity, minHeight: look.s(height))
            .background {
                BlockBevel(accent: stop ? .red : look.accent, pressed: pressed, enabled: enabled, bevel: 8,
                           disabledFace: Color(red: 0.282, green: 0.286, blue: 0.290))
            }
            .contentShape(Rectangle())
            .offset(y: pressed ? 3 : 0)
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.7), value: pressed)
            .onChange(of: pressed) { _, down in if down { ChunkyHaptics.press() } }
    }
}

/// For whole cards and rows that are buttons: a press dims and shrinks them.
struct ChunkyTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ChunkyTileBody(configuration: configuration)
    }
}

private struct ChunkyTileBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .contentShape(Rectangle())
            .brightness(configuration.isPressed ? 0.08 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(enabled ? 1 : 0.5)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, down in if down { ChunkyHaptics.tap() } }
    }
}

/// A square icon button (bell, theme, close).
struct ChunkyIcon: View {
    let symbol: String
    @Environment(\.look) private var look

    var body: some View {
        Image(systemName: symbol)
            .font(look.font(22, .bold))
            .frame(width: look.s(56), height: look.s(56))
            .background(look.button, in: RoundedRectangle(cornerRadius: look.radius(28)))
            .contentShape(Rectangle())
    }
}

// MARK: - Toggle, stepper, field, choice

/// A big setting row whose whole surface flips the switch.
struct ChunkyToggle: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    @Environment(\.look) private var look

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: look.s(16)) {
                VStack(alignment: .leading, spacing: look.s(6)) {
                    Text(title).font(look.font(19, .bold)).foregroundStyle(look.text)
                    if let detail { LauncherNote(detail) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    PixelCornerShape(step: 4).fill(isOn ? look.green : look.button)
                    PixelCornerShape(step: 4).strokeBorder(Color.black.opacity(0.45), lineWidth: 1.5)
                    PixelCornerShape(step: 3).fill(Color.white)
                        .frame(width: look.s(38), height: look.s(38))
                        .padding(.horizontal, look.s(5))
                }
                .frame(width: look.s(88), height: look.s(48))
                .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isOn)
            }
            .padding(.vertical, look.s(8))
            .frame(minHeight: look.s(64))
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityHint(detail ?? "")
        .accessibilityAddTraits(.isButton)
    }
}

/// Minus and plus blocks around a large value.
struct ChunkyStepper: View {
    let title: String
    var detail: String? = nil
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1
    var unit = ""
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: look.s(12)) {
            Text(title).font(look.font(19, .bold))
            if let detail { LauncherNote(detail) }
            HStack(spacing: look.s(12)) {
                button("minus", by: -step).disabled(value <= range.lowerBound)
                Text("\(value)\(unit.isEmpty ? "" : " " + unit)")
                    .font(look.font(26, .heavy)).monospacedDigit()
                    .frame(maxWidth: .infinity, minHeight: look.s(56))
                    .background(look.surface, in: RoundedRectangle(cornerRadius: look.radius(16)))
                button("plus", by: step).disabled(value >= range.upperBound)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(value) \(unit)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: change(step)
            case .decrement: change(-step)
            @unknown default: break
            }
        }
    }

    private func change(_ delta: Int) {
        value = min(range.upperBound, max(range.lowerBound, value + delta))
    }

    private func button(_ symbol: String, by delta: Int) -> some View {
        Button { change(delta) } label: {
            Image(systemName: symbol).font(look.font(24, .black)).frame(width: look.s(40))
        }
        .buttonStyle(.chunkySecondary)
    }
}

struct ChunkyField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}
    @Environment(\.look) private var look

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(look.font(20, .semibold))
            .autocorrectionDisabled()
            .submitLabel(.done)
            .onSubmit(onSubmit)
            .padding(.horizontal, look.s(16))
            .frame(minHeight: look.s(60))
            .background(look.surface, in: RoundedRectangle(cornerRadius: look.radius(16)))
            .overlay(RoundedRectangle(cornerRadius: look.radius(16)).strokeBorder(Color.white.opacity(0.16), lineWidth: 1.5))
            .accessibilityLabel(placeholder)
    }
}

/// One block of a segmented choice.
struct ChunkyChoice: View {
    let title: String
    var symbol: String? = nil
    let selected: Bool
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            HStack(spacing: look.s(8)) {
                if let symbol { Image(systemName: symbol) }
                Text(title).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center)
            }
            .font(look.font(17, .heavy))
            .foregroundStyle(selected ? (look.classic ? look.onAccent : Color.white) : look.muted)
            .padding(.horizontal, look.s(10))
            .frame(maxWidth: .infinity, minHeight: look.s(56))
            .background(selected ? (look.classic ? look.mint : look.green) : look.button.opacity(0.6),
                        in: RoundedRectangle(cornerRadius: look.radius(28, 6)))
            .overlay(RoundedRectangle(cornerRadius: look.radius(28, 6))
                .strokeBorder(Color.black.opacity(selected && !look.classic ? 0.45 : 0), lineWidth: 1.5))
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
