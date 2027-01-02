import SwiftUI

// MARK: - 按压反馈（规范：0.96 + spring 0.22/0.72，减弱动态效果时只保留透明度反馈）
/// 仅保留交互动效，不承担任何材质绘制；材质全部交给系统。
public struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var scale: CGFloat = Motion.pressScale
    var animation: Animation = Motion.press

    public init(scale: CGFloat = Motion.pressScale, animation: Animation = Motion.press) {
        self.scale = scale
        self.animation = animation
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? scale : 1))
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : animation, value: configuration.isPressed)
    }
}

/// 全仓 `.buttonStyle(.momRowPress)` 的统一替代：轻微缩放 + 透明度反馈。
/// 开启「减弱动态效果」时禁用几何缩放与动画，仅保留即时透明度变化。
public struct MOMRowPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.985 : 1))
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
    }
}

public extension ButtonStyle where Self == MOMRowPressStyle {
    static var momRowPress: MOMRowPressStyle { MOMRowPressStyle() }
}
