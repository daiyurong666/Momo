import SwiftUI
import MOMDesign

/// Hub 原生液态玻璃胶囊：iOS 26+ 走系统 `glassEffect`，低版本回退系统材质；
/// 开启「降低透明度」时退回系统语义实色，保证文字可读性。
public struct HubGlassCapsule: ViewModifier {
    var tint: Color?

    public init(tint: Color? = nil) {
        self.tint = tint
    }

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    public func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Capsule().fill(scheme == .dark ? Color(hex: 0x1E1E24) : Color.white))
                .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            if let tint {
                content.glassEffect(.regular.tint(tint).interactive(), in: Capsule())
            } else {
                content.glassEffect(.regular.interactive(), in: Capsule())
            }
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .background(tint?.opacity(0.85) ?? Color.clear, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

/// Hub 按压反馈：与全局卡片/按钮保持同一套 Spring 曲线。
public struct HubPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? Motion.pressScale : 1))
            .opacity(configuration.isPressed ? 0.76 : 1)
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
    }
}