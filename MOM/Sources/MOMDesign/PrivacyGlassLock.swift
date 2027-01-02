import SwiftUI

// MARK: - 隐私模式液态玻璃锁
/// 隐私模式下图片 / 视频画面上方的统一锁标记。
/// 参照图 1：半透明圆底 + 白色锁图标。
/// iOS 26+ 使用系统原生液态玻璃并叠加强调高光描边；旧系统退回 ultraThinMaterial + 液态高光边；
/// 降低透明度开启时退回不透明深色语义底，保证白色锁图标始终清晰可辨。
public struct PrivacyGlassLock: View {
    public let size: CGFloat
    public let foreground: Color

    public init(size: CGFloat = 44, foreground: Color = .white) {
        self.size = size
        self.foreground = foreground
    }

    public var body: some View {
        Image(systemName: "lock.fill")
            .momScaledFont(max(10, size * 0.36), weight: .semibold)
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .modifier(PrivacyGlassLockSurface())
            .accessibilityHidden(true)
    }
}

/// 按图片容器尺寸自适应大小的锁标记层：小封面不遮挡内容，详情大图保持醒目。
public struct PrivacyLockOverlay: View {
    public let minSize: CGFloat
    public let maxSize: CGFloat
    public let foreground: Color

    public init(minSize: CGFloat = 26, maxSize: CGFloat = 44, foreground: Color = .white) {
        self.minSize = minSize
        self.maxSize = maxSize
        self.foreground = foreground
    }

    public var body: some View {
        GeometryReader { proxy in
            let minSide = min(proxy.size.width, proxy.size.height)
            let side = max(minSize, min(maxSize, minSide * 0.34))
            PrivacyGlassLock(size: side, foreground: foreground)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
    }
}

private struct PrivacyGlassLockSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var rim: Color {
        Color.white.opacity(0.72)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Circle().fill(Color(hex: 0x1B1B20).opacity(0.88)))
                .overlay(Circle().strokeBorder(rim, lineWidth: 0.8))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1.6).padding(1.5))
        } else if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.tint(Color.black.opacity(0.16)).interactive(), in: Circle())
                .overlay(Circle().strokeBorder(rim, lineWidth: 0.9))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1.8).padding(1.6))
                .shadow(color: Color.black.opacity(0.18), radius: 8, y: 2)
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .background(Circle().fill(Color.black.opacity(0.14)))
                .overlay(Circle().strokeBorder(rim, lineWidth: 0.9))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1.6).padding(1.5))
                .shadow(color: Color.black.opacity(0.16), radius: 7, y: 2)
        }
    }
}