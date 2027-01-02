import SwiftUI

// MARK: - iOS 原生液态玻璃按钮（普通文字用系统默认语义前景；强调按钮使用深一档强调底 + 纯白前景）

public struct NativeLiquidGlassButtonStyle: ButtonStyle {
    public enum Emphasis {
        case regular
        case prominent
    }

    private let emphasis: Emphasis
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ emphasis: Emphasis = .regular) {
        self.emphasis = emphasis
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(emphasis == .prominent ? Brand.onAccentControl : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .padding(.horizontal, Space.md)
            .contentShape(Capsule())
            .modifier(NativeLiquidGlassButtonSurface(
                emphasis: emphasis,
                pressed: configuration.isPressed
            ))
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.96 : 1))
            .opacity(isEnabled ? 1 : 0.45)
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
    }
}

private struct NativeLiquidGlassButtonSurface: ViewModifier {
    let emphasis: NativeLiquidGlassButtonStyle.Emphasis
    let pressed: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Capsule().fill(surfaceFill))
                .overlay(Capsule().strokeBorder(LineColor.hairline, lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            if emphasis == .prominent {
                content.glassEffect(.regular.tint(Brand.accentControl).interactive(), in: Capsule())
            } else {
                content.glassEffect(.regular.interactive(), in: Capsule())
            }
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(LineColor.hairline, lineWidth: 0.5))
        }
    }

    private var surfaceFill: Color {
        if emphasis == .prominent { return Brand.accentControl }
        return scheme == .dark ? Color(hex: 0x1E1E24) : Color(hex: 0xFFFFFF)
    }
}