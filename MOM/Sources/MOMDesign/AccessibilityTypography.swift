import SwiftUI

// MARK: - 动态字体（Dynamic Type）
/// 通过 @ScaledMetric 读取系统 Dynamic Type，将自定义 pt 字号映射到最接近的文字样式并按比例缩放。
/// 默认上限 2 倍，满足 HIG「至少支持 200%」并避免极端字号把固定尺寸播放器控件撑破。
private struct MOMScaledFontContent<Content: View>: View {
    @ScaledMetric private var scaledSize: CGFloat
    private let content: Content
    private let baseSize: CGFloat
    private let maxScale: CGFloat
    private let weight: Font.Weight

    init(size: CGFloat, weight: Font.Weight, maxScale: CGFloat, content: Content) {
        _scaledSize = ScaledMetric(wrappedValue: size, relativeTo: Self.textStyle(for: size))
        self.baseSize = size
        self.maxScale = maxScale
        self.weight = weight
        self.content = content
    }

    var body: some View {
        content.font(.system(size: min(scaledSize, baseSize * maxScale), weight: weight))
    }

    private static func textStyle(for size: CGFloat) -> Font.TextStyle {
        switch size {
        case ..<12: return .caption2
        case ..<14: return .footnote
        case ..<16: return .subheadline
        case ..<18: return .body
        case ..<21: return .title3
        case ..<25: return .title2
        default: return .largeTitle
        }
    }
}

private struct MOMScaledFontModifier: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let size: CGFloat
    let weight: Font.Weight
    let maxScale: CGFloat

    func body(content: Content) -> some View {
        let _ = dynamicTypeSize
        MOMScaledFontContent(size: size, weight: weight, maxScale: maxScale, content: content)
    }
}

public extension View {
    /// 动态字体入口：用于需要精确字号/粗细的界面文字与图标。
    func momScaledFont(_ size: CGFloat, weight: Font.Weight = .regular, maxScale: CGFloat = 2.0) -> some View {
        modifier(MOMScaledFontModifier(size: size, weight: weight, maxScale: maxScale))
    }
}

// MARK: - 滚动到顶部（响应减弱动态效果）
public extension ScrollViewProxy {
    /// 统一回顶动画：开启「减弱动态效果」时即时跳转，不使用 spring。
    func momScrollToTop(_ id: String, reduceMotion: Bool) {
        if reduceMotion {
            scrollTo(id, anchor: .top)
        } else {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                scrollTo(id, anchor: .top)
            }
        }
    }
}
