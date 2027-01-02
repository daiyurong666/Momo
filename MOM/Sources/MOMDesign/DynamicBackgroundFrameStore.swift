import SwiftUI
import UIKit

/// 全 App 共享的动态背景帧缓存：按当前时间以 30fps 量化后，只在首个页面请求时
/// 用 `ImageRenderer` 把当前风格渲染成一张低分辨率位图，其余页面、详情页、窗口底板
/// 直接复用同一张 `UIImage` 显示。
///
/// 性能约束：
/// - 每个 `DynamicBackground()` 仍然各自可见并填满所在页面（不依赖窗口透明让位）；
/// - 同一时刻全 App 只执行一次背景绘制，多层叠加只剩 GPU 贴图合成；
/// - 共享帧按低清目标尺寸 + 简化细节（少采样、少星点/光纹、小半径模糊）渲染，
///   把 30fps 下的主线程绘制耗时压到最低；显示端用低插值放大，观感仍是柔光背景。
@MainActor
final class DynamicBackgroundFrameStore {
    static let shared = DynamicBackgroundFrameStore()

    private struct FrameKey: Equatable {
        let style: DynamicBackgroundStyle
        let dark: Bool
        let tick: Int
        let width: Int
        let height: Int
    }

    private var cachedKey: FrameKey?
    private var cachedImage: UIImage?

    private init() {}

    func frame(style: DynamicBackgroundStyle, scheme: ColorScheme, time: Double) -> UIImage? {
        guard #available(iOS 16.0, *) else { return nil }
        let tick = Int((time * 30.0).rounded(.down))
        let size = renderSize(for: style)
        let key = FrameKey(
            style: style,
            dark: scheme == .dark,
            tick: tick,
            width: Int(size.width),
            height: Int(size.height)
        )
        if key == cachedKey, let cachedImage {
            return cachedImage
        }
        cachedKey = key
        cachedImage = nil

        let canvas = BackgroundFrameCanvas(
            style: style,
            scheme: scheme,
            time: Double(tick) / 30.0
        )
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, scheme)

        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 1
        let image = renderer.uiImage
        cachedImage = image
        return image
    }

    /// 共享帧只承载柔光渐变背景，不需要原尺寸细节：
    /// 流动渐变 96px、虹彩 128px、北极光 148px 宽已足够放大铺满全屏，
    /// 绘制像素量相对 200/360/420 降低约 5–8 倍。
    private func renderSize(for style: DynamicBackgroundStyle) -> CGSize {
        let aspect = screenAspect()
        let targetWidth: CGFloat
        switch style {
        case .flowingGradient:
            targetWidth = 96
        case .iridescence:
            targetWidth = 128
        case .northernLights:
            targetWidth = 148
        }
        return CGSize(width: targetWidth, height: max(1, (targetWidth * aspect).rounded()))
    }

    private func screenAspect() -> CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        let window = windows.first(where: \.isKeyWindow) ?? windows.first
        if let window, window.bounds.width > 1, window.bounds.height > 1 {
            return window.bounds.height / window.bounds.width
        }
        return 844.0 / 390.0
    }
}
