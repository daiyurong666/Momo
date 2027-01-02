import SwiftUI
import UIKit

// MARK: - 原生 Sheet 环境标记
/// 当页面作为原生液态玻璃 Sheet 内容呈现时，调用方把该环境值设为 true；
/// DynamicBackground 随即让出画布，不再铺不透明的动态/静态底色，由系统 Sheet 材质显示。
private struct MOMInNativeSheetKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    var momInNativeSheet: Bool {
        get { self[MOMInNativeSheetKey.self] }
        set { self[MOMInNativeSheetKey.self] = newValue }
    }
}

// MARK: - 动态背景风格
/// 设置 → 外观 → 动态背景风格使用该枚举持久化选择。
/// 0.11.3 上线「流动渐变」并设为默认；0.11.4 新增「虹彩流光」；
/// 0.11.6 按用户要求移除 4 款模板背景，仅保留以下 3 个选项：
/// 流动渐变、虹彩流光、北极光。旧的 4 个持久化值会自动回退到流动渐变。
public enum DynamicBackgroundStyle: String, CaseIterable, Identifiable {
    case flowingGradient = "flowingGradient"
    case iridescence = "iridescence"
    case northernLights = "northernLights"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .flowingGradient:
            return "流动渐变"
        case .iridescence:
            return "虹彩流光"
        case .northernLights:
            return "北极光"
        }
    }

    public var subtitle: String {
        switch self {
        case .flowingGradient:
            return "柔光粉彩云团"
        case .iridescence:
            return "珀彩折射波纹"
        case .northernLights:
            return "极光幕帘与星夜"
        }
    }

    /// 当前风格在全屏 / 缩略图下的兜底基色，跟随深浅模式。
    func canvasColor(for scheme: ColorScheme) -> Color {
        switch self {
        case .flowingGradient:
            return scheme == .dark ? Color(hex: 0x0F0E17) : Color(hex: 0xF8F7FC)
        case .iridescence:
            return scheme == .dark ? Color(hex: 0x1B1038) : Color(hex: 0xF8F4FF)
        case .northernLights:
            return scheme == .dark ? Color(hex: 0x040712) : Color(hex: 0xEFF8FF)
        }
    }
}

// MARK: - 流动渐变模板常量
/// 参数对齐附件「流动渐变 装饰背景」模板（模板名 aurora）：
/// count 5、size 0.55、speed 10、intensity 浅色 0.8 / 深色 0.68、flipY true。
/// 模板用毫秒计时：K = speed × 0.00005，换算到秒为 speed × 0.00005 × 1000 = 0.5 rad/s。
private enum FlowingGradientTemplate {
    static let blobCount = 5
    static let size = 0.55
    static let speed = 10.0
    static let angularSpeed = speed * 0.00005 * 1000.0
    static let radiusPulseSpeed = angularSpeed * 1.7
    static let lightBackground = Color(hex: 0xF8F7FC)
    static let darkBackground = Color(hex: 0x0F0E17)
    static let lightColors: [Color] = [
        Color(hex: 0xC4B5FD),
        Color(hex: 0xF0ABFC),
        Color(hex: 0x93C5FD),
        Color(hex: 0xA5F3FC)
    ]
    static let darkColors: [Color] = [
        Color(hex: 0xB39DFF),
        Color(hex: 0xFF9CF0),
        Color(hex: 0x7FBFFF),
        Color(hex: 0x7DEEFF)
    ]
}

// MARK: - 流动渐变色团种子
/// 每个色团固定一组随机位置基准、双相位与横纵速度倍率；
/// 进程内只初始化一次，切换主题、页面跳转、旋转都不会重新生成，避免底色突然换位。
private struct FlowingGradientBlob {
    let baseX: Double
    let baseY: Double
    let phase: Double
    let phase2: Double
    let speedX: Double
    let speedY: Double
}

private struct DynamicBackgroundPalette {
    static let shared = DynamicBackgroundPalette()

    let blobs: [FlowingGradientBlob]

    private init() {
        self.blobs = (0..<FlowingGradientTemplate.blobCount).map { _ in
            FlowingGradientBlob(
                baseX: Double.random(in: 0.0...1.0),
                baseY: Double.random(in: 0.0...1.0),
                phase: Double.random(in: 0.0..<(Double.pi * 2.0)),
                phase2: Double.random(in: 0.0..<(Double.pi * 2.0)),
                speedX: Double.random(in: 0.6...1.4),
                speedY: Double.random(in: 0.6...1.4)
            )
        }
    }
}

private struct FlowingTemplatePalette {
    let colors: [Color]
    let background: Color
    let intensity: Double
}

// MARK: - 动态背景（App 画布层）
/// 支持 3 种可切换风格：
/// 1. 流动渐变：5 个大半径径向渐变云团沿正弦轨迹漂移并呼吸；
/// 2. 虹彩流光：Canvas 实时绘制的珀彩折射波纹；
/// 3. 北极光：3 条极光幕帘 + 星空 + 流星。
///
/// 所有风格统一按绝对时间 30fps 常驻动画，无可见性/后台/动画栈暂停；
/// 开启「减弱动态效果」时固定静态帧；关闭动态背景开关回退主题基色。
///
/// 性能：全 App 同一时刻只通过 `DynamicBackgroundFrameStore` 渲染一张低分辨率
/// 背景位图，所有页面的 `DynamicBackground()` 复用同一张图显示；每个页面仍然
/// 自己拥有完整背景（不依赖窗口透明让位），多层叠加只剩 GPU 贴图合成。
public struct DynamicBackground: View {
    @AppStorage("mom.dynamicBackground") private var enabled: Bool = true
    @AppStorage("mom.dynamicBackgroundStyle") private var styleRaw: String = DynamicBackgroundStyle.flowingGradient.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.momInNativeSheet) private var inNativeSheet

    /// 窗口底板可指定样式，其余页面使用设置里的当前风格。
    private let styleOverride: DynamicBackgroundStyle?

    public init(styleOverride: DynamicBackgroundStyle? = nil) {
        self.styleOverride = styleOverride
    }

    public var body: some View {
        if inNativeSheet {
            Color.clear
        } else if enabled {
            DynamicBackgroundLiveCanvas(
                style: style,
                scheme: scheme,
                animated: !reduceMotion
            )
            .background(canvasColor)
        } else {
            canvasColor
        }
    }

    private var style: DynamicBackgroundStyle {
        styleOverride ?? DynamicBackgroundStyle(rawValue: styleRaw) ?? .flowingGradient
    }

    /// 当前风格的画布基色，随主题即时切换。
    private var canvasColor: Color {
        style.canvasColor(for: scheme)
    }
}

// MARK: - 共享帧实时显示
/// 全 App 每个 `DynamicBackground()` 都走这里：`TimelineView` 仍按 30fps 驱动，
/// 但只从共享帧缓存取当前时刻的低分辨率位图显示，不再让每个页面各自绘制全屏 Canvas。
/// 显示层保留 `GeometryReader` 作为固定尺寸布局容器：没有它时 ZStack 根页会按背景
/// 自适应尺寸撑开并吞掉导航栏安全区，导致设置/订阅/发现大标题与滚动内容错位；
/// 位图仍由共享缓存提供，并用低插值放大把每帧合成成本降到最低。
private struct DynamicBackgroundLiveCanvas: View {
    let style: DynamicBackgroundStyle
    let scheme: ColorScheme
    let animated: Bool

    var body: some View {
        if #available(iOS 16.0, *) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animated)) { timeline in
                let time = animated ? timeline.date.timeIntervalSinceReferenceDate : BackgroundMath.staticTime
                if let image = DynamicBackgroundFrameStore.shared.frame(style: style, scheme: scheme, time: time) {
                    GeometryReader { proxy in
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.low)
                            .antialiased(false)
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                            .clipped()
                    }
                } else {
                    fallbackCanvas
                }
            }
        } else {
            fallbackCanvas
        }
    }

    @ViewBuilder
    private var fallbackCanvas: some View {
        switch style {
        case .flowingGradient:
            FlowingGradientCanvas(scheme: scheme, animated: animated)
        case .iridescence:
            IridescenceBackgroundCanvas(scheme: scheme, animated: animated)
        case .northernLights:
            NorthernLightsBackgroundCanvas(scheme: scheme, animated: animated)
        }
    }
}

// MARK: - 固定时刻画布（供共享帧离屏渲染）
struct BackgroundFrameCanvas: View {
    let style: DynamicBackgroundStyle
    let scheme: ColorScheme
    let time: Double

    var body: some View {
        Canvas { context, size in
            switch style {
            case .flowingGradient:
                FlowingGradientRenderer.draw(context: &context, size: size, time: time, scheme: scheme)
            case .iridescence:
                IridescenceCanvasRenderer.draw(
                    context: &context,
                    size: size,
                    time: time,
                    dark: scheme == .dark,
                    preview: true
                )
            case .northernLights:
                NorthernLightsRenderer.draw(
                    context: &context,
                    size: size,
                    time: time,
                    dark: scheme == .dark,
                    preview: true
                )
            }
        }
    }
}

// MARK: - 动态背景缩略图预览
/// 设置 → 外观 → 动态背景风格弹层中的实时动态缩略图。
/// 不读取 momInNativeSheet，因此即使位于半屏 Sheet 内也会正常绘制动态背景；
/// 同时忽略交互，避免缩略图抢走按钮点击。
public struct DynamicBackgroundPreview: View {
    public let style: DynamicBackgroundStyle

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    public init(style: DynamicBackgroundStyle) {
        self.style = style
    }

    public var body: some View {
        Group {
            switch style {
            case .flowingGradient:
                FlowingGradientCanvas(scheme: scheme, animated: !reduceMotion, preview: true)
            case .iridescence:
                IridescenceBackgroundCanvas(scheme: scheme, animated: !reduceMotion, preview: true)
            case .northernLights:
                NorthernLightsBackgroundCanvas(scheme: scheme, animated: !reduceMotion, preview: true)
            }
        }
        .background(style.canvasColor(for: scheme))
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 流动渐变画布
private struct FlowingGradientCanvas: View {
    let scheme: ColorScheme
    let animated: Bool
    var preview: Bool = false

    var body: some View {
        BackgroundMotionView(
            animated: animated,
            fps: preview ? 12 : 30
        ) { context, size, time in
            FlowingGradientRenderer.draw(context: &context, size: size, time: time, scheme: scheme)
        }
    }
}

// MARK: - 流动渐变绘制
enum FlowingGradientRenderer {
    static func draw(context: inout GraphicsContext, size: CGSize, time: Double, scheme: ColorScheme) {
        guard size.width > 1, size.height > 1 else { return }

        let palette: FlowingTemplatePalette
        if scheme == .dark {
            palette = FlowingTemplatePalette(
                colors: FlowingGradientTemplate.darkColors,
                background: FlowingGradientTemplate.darkBackground,
                intensity: 0.68
            )
        } else {
            palette = FlowingTemplatePalette(
                colors: FlowingGradientTemplate.lightColors,
                background: FlowingGradientTemplate.lightBackground,
                intensity: 0.80
            )
        }
        let blobs = DynamicBackgroundPalette.shared.blobs

        let rect = CGRect(origin: .zero, size: size)
        let width = size.width
        let height = size.height
        let longSide = max(width, height)
        let angularSpeed = FlowingGradientTemplate.angularSpeed

        // 1. 模板 bg：整屏铺主题基色。
        context.fill(Path(rect), with: .color(palette.background))

        // 2. 依次叠加 5 个柔光色团；索引按 palette.colors 循环取色（第 5 个回到第 1 色）。
        for (index, blob) in blobs.enumerated() {
            let phaseX = time * angularSpeed * blob.speedX + blob.phase
            let phaseY = time * angularSpeed * blob.speedY + blob.phase2
            let x = blob.baseX + sin(phaseX) * 0.35
            let y = blob.baseY + cos(phaseY) * 0.30
            // 附件模板 flipY: true —— 整张缓冲上下镜像，色团纵向位置取 1 - y。
            let normalizedY = 1.0 - y
            let center = CGPoint(
                x: CGFloat(x) * width,
                y: CGFloat(normalizedY) * height
            )

            let pulse = 0.8 + 0.2 * sin(time * FlowingGradientTemplate.radiusPulseSpeed + blob.phase)
            let radius = CGFloat(FlowingGradientTemplate.size * pulse) * longSide
            let color = palette.colors[index % palette.colors.count]

            // 模板径向渐变三段透明度：中心 intensity → 0.5 半径 intensity × 0.45 → 外缘 0。
            let stops = Gradient(stops: [
                .init(color: color.opacity(palette.intensity), location: 0.0),
                .init(color: color.opacity(palette.intensity * 0.45), location: 0.5),
                .init(color: color.opacity(0), location: 1.0)
            ])
            context.fill(
                Path(rect),
                with: .radialGradient(
                    stops,
                    center: center,
                    startRadius: 0,
                    endRadius: max(1, radius)
                )
            )
        }
    }
}

// MARK: - 颜色混合
extension Color {
    /// 与另一色按比例混合，结果只混 RGB
    func mixed(with other: Color, amount: Double) -> Color {
        let c1 = UIColor(self)
        let c2 = UIColor(other)

        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        c1.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        c2.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)

        let k = CGFloat(min(max(amount, 0), 1))
        return Color(
            red: Double(r1 * (1 - k) + r2 * k),
            green: Double(g1 * (1 - k) + g2 * k),
            blue: Double(b1 * (1 - k) + b2 * k)
        )
    }
}
