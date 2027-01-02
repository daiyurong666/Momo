import SwiftUI
import UIKit

// MARK: - 卡片：原生液态玻璃
/// iOS 26+  → 系统 `glassEffect(.regular, in:)`，材质、折射、高光全部由系统渲染
/// iOS 15–25 → 系统 `UIBlurEffect(.systemThickMaterial)`，仍是系统材质，不自绘渐变
/// 「降低透明度」开启 → 退回系统不透明底衬（HIG 要求）
public struct GlassCard<Content: View>: View {
    var radius: CGFloat
    var padding: CGFloat
    let content: Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    public init(
        radius: CGFloat = Radius.card,
        padding: CGFloat = Space.md,
        @ViewBuilder content: () -> Content
    ) {
        self.radius = radius
        self.padding = padding
        self.content = content()
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(GlassCardModifier(
                shape: shape,
                scheme: scheme,
                reduceTransparency: reduceTransparency
            ))
    }
}

// MARK: - 多行卡片组：玻璃作为独立背景层
/// 同一张玻璃卡片内的多行入口必须把行内容放在 `glassEffect` 之外：
/// 1. 视觉仍是同一张连续液态玻璃卡片（背景独立渲染）；
/// 2. 行上的 `matchedTransitionSource` 以自身几何为锚点，不会被外层玻璃容器合并成整张卡片；
/// 3. 行状态刷新不会带着玻璃材质重绘，push/pop 更稳定，减少闪烁。
public struct GlassCardGroup<Content: View>: View {
    var radius: CGFloat
    var padding: CGFloat
    let content: Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    public init(
        radius: CGFloat = Radius.card,
        padding: CGFloat = Space.md,
        @ViewBuilder content: () -> Content
    ) {
        self.radius = radius
        self.padding = padding
        self.content = content()
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(GlassCardModifier(
                        shape: shape,
                        scheme: scheme,
                        reduceTransparency: reduceTransparency
                    ))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

// MARK: - 材质分支
private struct GlassCardModifier<S: Shape>: ViewModifier {
    let shape: S
    let scheme: ColorScheme
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    shape.fill(scheme == .dark
                               ? Color(hex: 0x1E1E24)
                               : Color(hex: 0xFFFFFF))
                )
                .overlay(shape.stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            // 系统液态玻璃：不叠加任何自绘底
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(
                    SystemMaterialView(style: .systemThickMaterial)
                        .clipShape(shape)
                )
                .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                .clipShape(shape)
        }
    }
}

// MARK: - 系统材质（低版本退回，系统 API 非自绘）
struct SystemMaterialView: UIViewRepresentable {
    var style: UIBlurEffect.Style

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {
        uiView.effect = UIBlurEffect(style: style)
    }
}