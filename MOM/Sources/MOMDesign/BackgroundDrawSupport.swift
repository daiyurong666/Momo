import SwiftUI

// MARK: - 动态背景绘制基础工具
/// 背景渲染直接使用系统 `TimelineView(.animation)` + `Canvas`：
/// 每个动画时钟周期由 SwiftUI 重新计算 `time` 并把新的闭包交给 Canvas 重绘，
/// 不依赖 `ObservableObject` / `@Published` 的间接刷新，也不再挂任何可能滞留的暂停状态
/// （重任务、转场、页面可见性、scenePhase 均不再阻断背景动画）。
/// 这样 3 个保留背景（流动渐变、虹彩流光、北极光）与设置里的实时缩略图
/// 都走在同一条系统动画时间线上，不会停在静态首帧。

struct BackgroundRGB {
    let r: Double
    let g: Double
    let b: Double

    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    init(hex: UInt32) {
        self.r = Double((hex >> 16) & 0xFF) / 255.0
        self.g = Double((hex >> 8) & 0xFF) / 255.0
        self.b = Double(hex & 0xFF) / 255.0
    }

    var color: Color {
        Color(red: r, green: g, blue: b)
    }

    func opacity(_ alpha: Double) -> Color {
        Color(red: r, green: g, blue: b, opacity: max(0, min(1, alpha)))
    }

    func mixed(with other: BackgroundRGB, amount: Double) -> BackgroundRGB {
        let t = max(0, min(1, amount))
        return BackgroundRGB(
            r + (other.r - r) * t,
            g + (other.g - g) * t,
            b + (other.b - b) * t
        )
    }
}

enum BackgroundMath {
    static let tau = Double.pi * 2.0
    static let staticTime: Double = 11.0

    static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(max(value, lower), upper)
    }

    static func fract(_ value: Double) -> Double {
        value - floor(value)
    }

    /// 与附件 WebGL 中 hash / hash12 同类的确定性伪随机，范围 [0, 1)。
    static func hash(_ n: Double) -> Double {
        let v = sin(n * 127.1 + 311.7) * 43758.5453123
        return v - floor(v)
    }

    static func hash(_ a: Double, _ b: Double) -> Double {
        hash(a * 12.9898 + b * 78.233)
    }

    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge0 != edge1 else { return x < edge0 ? 0 : 1 }
        let t = clamp((x - edge0) / (edge1 - edge0), 0, 1)
        return t * t * (3 - 2 * t)
    }

    static func bell(_ x: Double) -> Double {
        exp(-x * x)
    }
}

// MARK: - 统一动态背景容器
/// 由系统动画时间线直接驱动 Canvas。`fps` 控制最小刷新间隔（主画布 30fps、缩略图 12fps），
/// `animated == false`（开启减弱动态效果）时暂停时间线并固定绘制 `staticTime` 静态帧。
struct BackgroundMotionView: View {
    let animated: Bool
    let fps: Int
    let renderer: (inout GraphicsContext, CGSize, Double) -> Void

    var body: some View {
        let interval = 1.0 / Double(min(60, max(1, fps)))
        TimelineView(.animation(minimumInterval: interval, paused: !animated)) { timeline in
            let time = animated ? timeline.date.timeIntervalSinceReferenceDate : BackgroundMath.staticTime
            Canvas { context, size in
                renderer(&context, size, time)
            }
        }
    }
}
