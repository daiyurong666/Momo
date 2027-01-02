import SwiftUI
import MOMDesign

/// 抽奖结果揭晓时的节日庆祝层：彩带、彩纸、烟花、星星与持续向外发散的光效。
/// 所有粒子都从画面中心爆开并越过放大封面散落到卡片四周；使用单个 Canvas + TimelineView 绘制，
/// 不阻塞主线程、不拦截点击。开启「减弱动态效果」时保留一帧静态庆祝画面。
struct PeachCelebrationOverlay: View {
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt: Date = Date()

    /// 粒子从画面中心爆开的周期；中心发散光束不受周期影响，持续向外扩散。
    private let cycle: Double = 5.8
    private let staticMoment: Double = 1.05

    /// 鲜艳高饱和的庆祝配色，暗色背景上保持足够亮度与区分度。
    private let colors: [Color] = [
        Color(hex: 0xFFE14D), // 亮黄
        Color(hex: 0xFF2D95), // 玫红
        Color(hex: 0x00E5FF), // 电光青
        Color(hex: 0xFF7A00), // 亮橙
        Color(hex: 0x6CFF3D), // 荧光绿
        Color(hex: 0xB44CFF)  // 亮紫
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isActive || reduceMotion)) { timeline in
            // 在 TimelineView 内容闭包里先算出具体 elapsed，再交给 Canvas：
            // Canvas 闭包不再读取可选 @State（旧实现在 Canvas 内 guard let startedAt，
            // 首帧 onAppear 写入前一直 return，导致庆祝层完全不显示）。
            let elapsed = celebrationElapsed(at: timeline.date)
            Canvas { context, size in
                guard isActive, elapsed >= 0 else { return }
                var ctx = context
                draw(in: &ctx, size: size, elapsed: elapsed)
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            if isActive { startedAt = Date() }
        }
        .onChange(of: isActive) { _ in
            startedAt = Date()
        }
        .accessibilityHidden(true)
    }

    /// 把时间计算收敛到普通方法里，避免 ViewBuilder 内多分支赋值影响 TimelineView 泛型推断。
    private func celebrationElapsed(at date: Date) -> Double {
        if reduceMotion {
            // 减弱动态效果：不播放连续动画，保留一帧静态庆祝画面。
            return staticMoment
        }
        guard isActive else { return -1 }
        return max(0, date.timeIntervalSince(startedAt))
    }

    // MARK: - 总绘制

    private func draw(in context: inout GraphicsContext, size: CGSize, elapsed: Double) {
        guard size.width > 1, size.height > 1 else { return }
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        // 持续向四周发散的光束与光环：不呼吸、不收缩，只向外传播。
        drawRadiantLight(in: &context, center: center, size: size, elapsed: elapsed)
        let t = elapsed.truncatingRemainder(dividingBy: cycle)
        drawCenterFlash(in: &context, center: center, size: size, t: t)
        drawFireworks(in: &context, center: center, size: size, t: t)
        drawStreamers(in: &context, center: center, size: size, t: t)
        drawStars(in: &context, center: center, size: size, t: t)
        drawConfetti(in: &context, center: center, size: size, t: t)
    }

    // MARK: - 持续向外发散的光效（无呼吸）

    private func drawRadiantLight(in context: inout GraphicsContext, center: CGPoint, size: CGSize, elapsed: Double) {
        let maxR = max(size.width, size.height) * 0.62

        // 中心恒定柔光：只向外染色，不做明暗呼吸。
        let haloRadius = maxR * 0.95
        let haloRect = CGRect(
            x: center.x - haloRadius,
            y: center.y - haloRadius,
            width: haloRadius * 2,
            height: haloRadius * 2
        )
        context.fill(
            Path(ellipseIn: haloRect),
            with: .radialGradient(
                Gradient(colors: [
                    colors[0].opacity(0.17),
                    colors[1].opacity(0.07),
                    Color.clear
                ]),
                center: center,
                startRadius: 10,
                endRadius: haloRadius
            )
        )

        // 连续向外扩张的光环：半径单调增大、透明度单调衰减。
        for ring in 0..<3 {
            let phase = fract(elapsed / 2.35 + Double(ring) / 3.0)
            let radius = maxR * CGFloat(0.10 + 0.95 * phase)
            let alpha = (1.0 - phase) * 0.44
            guard alpha > 0.01, radius > 1 else { continue }
            let color = colors[(ring * 2) % colors.count]
            let rect = CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            )
            context.stroke(
                Path(ellipseIn: rect),
                with: .color(color.opacity(alpha)),
                lineWidth: 1.5 + 1.8 * CGFloat(1 - phase)
            )
        }

        // 持续从画面中心向四周飞散的光束。
        let rayCount = 30
        let travelPeriod = 1.75
        for index in 0..<rayCount {
            let angle = Double(index) / Double(rayCount) * Double.pi * 2
                + (unit(index, 201) - 0.5) * 0.16
            let phase = fract(elapsed / travelPeriod + unit(index, 203))
            let startR = maxR * CGFloat(0.04 + 0.94 * phase)
            let length = maxR * CGFloat(0.10 + 0.16 * unit(index, 205))
            let endR = startR + length
            // 光束沿向外传播的路径渐显、渐隐，而不是原地明暗呼吸。
            let alpha = sin(min(1.0, max(0.0, phase)) * Double.pi) * (0.42 + 0.34 * unit(index, 207))
            guard alpha > 0.02 else { continue }
            let dx = CGFloat(cos(angle))
            let dy = CGFloat(sin(angle))
            var path = Path()
            path.move(to: CGPoint(x: center.x + dx * startR, y: center.y + dy * startR))
            path.addLine(to: CGPoint(x: center.x + dx * endR, y: center.y + dy * endR))
            let color = colors[index % colors.count]
            context.stroke(
                path,
                with: .color(color.opacity(alpha * 0.24)),
                style: StrokeStyle(lineWidth: 7, lineCap: .round)
            )
            context.stroke(
                path,
                with: .color(color.opacity(alpha)),
                style: StrokeStyle(lineWidth: 2.1, lineCap: .round)
            )
        }
    }

    private func drawCenterFlash(in context: inout GraphicsContext, center: CGPoint, size: CGSize, t: Double) {
        let flashLife = 0.46
        guard t >= 0, t < flashLife else { return }
        let maxR = max(size.width, size.height) * 0.62
        let progress = t / flashLife
        let radius = maxR * CGFloat(0.10 + 0.42 * progress)
        let alpha = 1.0 - progress
        let rect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        context.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(colors: [
                    Color.white.opacity(0.88 * alpha),
                    colors[0].opacity(0.62 * alpha),
                    colors[1].opacity(0.20 * alpha),
                    Color.clear
                ]),
                center: center,
                startRadius: 0,
                endRadius: radius
            )
        )
    }

    // MARK: - 烟花：三波均从画面中心爆开

    private func drawFireworks(in context: inout GraphicsContext, center: CGPoint, size: CGSize, t: Double) {
        let maxR = max(size.width, size.height) * 0.62
        let bursts: [(delay: Double, reach: CGFloat, base: Color)] = [
            (0.0, 1.0, colors[1]),
            (0.34, 0.88, colors[2]),
            (0.72, 0.76, colors[4])
        ]
        let life = 1.85
        for (burstIndex, burst) in bursts.enumerated() {
            let age = t - burst.delay
            guard age > 0, age < life else { continue }
            let raw = age / life
            let radius = maxR * burst.reach * CGFloat(1 - pow(1 - raw, 3))
            let alpha = pow(1 - raw, 1.1)
            guard alpha > 0.02, radius > 2 else { continue }
            let rayCount = 34 - burstIndex * 4
            for ray in 0..<rayCount {
                let angle = Double(ray) / Double(rayCount) * Double.pi * 2
                    + (unit(ray, 211 + burstIndex) - 0.5) * 0.12
                let inner = radius * CGFloat(0.30 + 0.10 * unit(ray, 213))
                let outer = radius * CGFloat(0.82 + 0.18 * unit(ray, 215))
                let dx = CGFloat(cos(angle))
                let dy = CGFloat(sin(angle))
                var path = Path()
                path.move(to: CGPoint(x: center.x + dx * inner, y: center.y + dy * inner))
                path.addLine(to: CGPoint(x: center.x + dx * outer, y: center.y + dy * outer))
                let color: Color
                if ray % 7 == 0 {
                    color = colors[0]
                } else if ray % 5 == 0 {
                    color = colors[3]
                } else if ray % 3 == 0 {
                    color = colors[5]
                } else {
                    color = burst.base
                }
                context.stroke(
                    path,
                    with: .color(color.opacity(alpha * 0.22)),
                    style: StrokeStyle(lineWidth: 6.5, lineCap: .round)
                )
                context.stroke(
                    path,
                    with: .color(color.opacity(alpha * 0.96)),
                    style: StrokeStyle(lineWidth: 2.0 + 0.8 * CGFloat(unit(ray, 217)), lineCap: .round)
                )
                let tip = CGPoint(x: center.x + dx * outer, y: center.y + dy * outer)
                let dotRadius = CGFloat(2.0 + 1.4 * unit(ray, 219))
                let dotRect = CGRect(
                    x: tip.x - dotRadius,
                    y: tip.y - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
                context.fill(Path(ellipseIn: dotRect), with: .color(colors[0].opacity(alpha * 0.95)))
                if ray % 6 == 0 {
                    let starRadius = CGFloat(4.0 + 2.5 * unit(ray, 221))
                    context.fill(
                        starPath(center: tip, radius: starRadius * 1.8),
                        with: .color(color.opacity(alpha * 0.26))
                    )
                    context.fill(
                        starPath(center: tip, radius: starRadius),
                        with: .color(colors[0].opacity(alpha))
                    )
                }
            }
        }
    }

    // MARK: - 彩带：从中心径向弹出并沿路径卷曲

    private func drawStreamers(in context: inout GraphicsContext, center: CGPoint, size: CGSize, t: Double) {
        let maxR = max(size.width, size.height) * 0.62
        let count = 10
        let cycleFade = min(1.0, max(0.0, (cycle - t) / 0.85))
        for index in 0..<count {
            let delay = unit(index, 301) * 0.18
            let age = t - delay
            guard age > 0 else { continue }
            let phase = min(1.0, age / 1.25)
            let ease = 1.0 - pow(1.0 - phase, 2.6)
            let angle = Double(index) / Double(count) * Double.pi * 2
                + (unit(index, 303) - 0.5) * 0.35
            let reach = CGFloat(0.66 + 0.36 * unit(index, 305))
            let travel = maxR * reach * CGFloat(ease)
            guard travel > 20 else { continue }
            let dirX = CGFloat(cos(angle))
            let dirY = CGFloat(sin(angle))
            let perpX = -dirY
            let perpY = dirX
            let waveAmp = maxR * CGFloat(0.026 + 0.018 * unit(index, 307))
            let wave = CGFloat(sin(age * (5.2 + 1.8 * unit(index, 309)) + Double(index))) * waveAmp
                * CGFloat(min(1.0, age / 0.30))
            let start = CGPoint(
                x: center.x + dirX * (travel * 0.52) + perpX * (wave * 0.45),
                y: center.y + dirY * (travel * 0.52) + perpY * (wave * 0.45)
            )
            let end = CGPoint(
                x: center.x + dirX * travel + perpX * wave,
                y: center.y + dirY * travel + perpY * wave
            )
            let control1 = CGPoint(
                x: center.x + dirX * (travel * 0.72) + perpX * (wave * 1.35),
                y: center.y + dirY * (travel * 0.72) + perpY * (wave * 1.35)
            )
            let control2 = CGPoint(
                x: center.x + dirX * (travel * 0.88) - perpX * (wave * 0.55),
                y: center.y + dirY * (travel * 0.88) - perpY * (wave * 0.55)
            )
            var path = Path()
            path.move(to: start)
            path.addCurve(to: end, control1: control1, control2: control2)
            let ageFade = age > 4.7 ? max(0.0, 1.0 - (age - 4.7) / 0.9) : 1.0
            let alpha = min(1.0, age / 0.08) * cycleFade * ageFade
            guard alpha > 0.01 else { continue }
            let color = colors[(index * 2 + 1) % colors.count]
            let lineWidth = 2.4 + 1.4 * CGFloat(unit(index, 311))
            context.stroke(
                path,
                with: .color(color.opacity(alpha * 0.22)),
                style: StrokeStyle(lineWidth: lineWidth + 4.5, lineCap: .round, lineJoin: .round)
            )
            context.stroke(
                path,
                with: .color(color.opacity(alpha * 0.97)),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            )
            let dotR = lineWidth * 1.1
            let dotRect = CGRect(x: end.x - dotR, y: end.y - dotR, width: dotR * 2, height: dotR * 2)
            context.fill(Path(ellipseIn: dotRect), with: .color(colors[0].opacity(alpha * 0.95)))
        }
    }

    // MARK: - 星星：从中心径向爆开

    private func drawStars(in context: inout GraphicsContext, center: CGPoint, size: CGSize, t: Double) {
        let maxR = max(size.width, size.height) * 0.62
        let count = 26
        let cycleFade = min(1.0, max(0.0, (cycle - t) / 0.85))
        for index in 0..<count {
            let delay = 0.02 + unit(index, 501) * 0.24
            let age = t - delay
            guard age > 0 else { continue }
            let angle = Double(index) / Double(count) * Double.pi * 2
                + (unit(index, 503) - 0.5) * 0.42
            let travel = maxR * CGFloat(0.55 + 0.49 * unit(index, 505))
            let ease = 1.0 - exp(-age * 2.05)
            let distance = travel * CGFloat(ease)
            let fall = CGFloat(5.0 + 6.0 * unit(index, 507)) * CGFloat(age * age)
            let spin = age * (1.1 + 1.9 * unit(index, 509)) * (index % 2 == 0 ? 1 : -1)
            let x = center.x + CGFloat(cos(angle)) * distance
            let y = center.y + CGFloat(sin(angle)) * distance + fall
            let radius = CGFloat(5.2 + 5.6 * unit(index, 511))
            let ageFade = age > 3.9 ? max(0.0, 1.0 - (age - 3.9) / 1.4) : 1.0
            let alpha = min(1.0, age / 0.08) * cycleFade * ageFade
            guard alpha > 0.01 else { continue }
            let color = colors[(index * 2 + 2) % colors.count]
            context.drawLayer { layer in
                layer.translateBy(x: x, y: y)
                layer.rotate(by: .radians(spin))
                layer.fill(
                    starPath(center: .zero, radius: radius * 1.9),
                    with: .color(color.opacity(alpha * 0.24))
                )
                layer.fill(
                    starPath(center: .zero, radius: radius),
                    with: .color(color.opacity(alpha))
                )
                layer.fill(
                    starPath(center: .zero, radius: radius * 0.46),
                    with: .color(colors[0].opacity(alpha * 0.95))
                )
            }
        }
    }

    // MARK: - 彩纸：从中心爆开、减速并受重力飘落

    private func drawConfetti(in context: inout GraphicsContext, center: CGPoint, size: CGSize, t: Double) {
        let maxR = max(size.width, size.height) * 0.62
        let count = 68
        let cycleFade = min(1.0, max(0.0, (cycle - t) / 0.85))
        for index in 0..<count {
            let delay = unit(index, 401) * 0.22
            let age = t - delay
            guard age > 0 else { continue }
            let angle = Double(index) / Double(count) * Double.pi * 2
                + (unit(index, 403) - 0.5) * 0.26
            let travel = maxR * CGFloat(0.54 + 0.50 * unit(index, 405))
            let ease = 1.0 - exp(-age * 2.35)
            let distance = travel * CGFloat(ease)
            let dirX = CGFloat(cos(angle))
            let dirY = CGFloat(sin(angle))
            let perpX = -dirY
            let perpY = dirX
            let sway = CGFloat(sin(age * (2.3 + 2.0 * unit(index, 407)) + Double(index)))
                * CGFloat(7.0 + 12.0 * unit(index, 409))
                * CGFloat(min(1.0, age / 0.35))
            let gravity = CGFloat(6.0 + 8.0 * unit(index, 411)) * CGFloat(age * age)
            let x = center.x + dirX * distance + perpX * sway
            let y = center.y + dirY * distance + perpY * sway + gravity
            let rotation = age * (2.0 + 4.4 * unit(index, 413)) * (index % 2 == 0 ? 1 : -1) + Double(index)
            let ageFade = age > 4.4 ? max(0.0, 1.0 - (age - 4.4) / 1.25) : 1.0
            let alpha = min(1.0, age / 0.07) * cycleFade * ageFade
            guard alpha > 0.01 else { continue }
            let color = colors[(index * 3 + index / 7) % colors.count]
            let shaded = color.opacity(alpha)
            let kind = index % 5

            context.drawLayer { layer in
                layer.translateBy(x: x, y: y)
                layer.rotate(by: .radians(rotation))
                switch kind {
                case 0, 1:
                    // 彩纸片
                    let w = CGFloat(7.0 + 7.0 * unit(index, 417))
                    let h = CGFloat(3.4 + 3.6 * unit(index, 419))
                    let rect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
                    layer.fill(
                        Path(roundedRect: rect, cornerRadius: 1.2),
                        with: .color(shaded)
                    )
                case 2:
                    // 弯曲卷彩带
                    let w = CGFloat(16.0 + 14.0 * unit(index, 421))
                    var ribbon = Path()
                    ribbon.move(to: CGPoint(x: -w / 2, y: 0))
                    ribbon.addCurve(
                        to: CGPoint(x: w / 2, y: 0),
                        control1: CGPoint(x: -w / 6, y: -9),
                        control2: CGPoint(x: w / 6, y: 9)
                    )
                    layer.stroke(
                        ribbon,
                        with: .color(shaded),
                        style: StrokeStyle(lineWidth: 2.8, lineCap: .round)
                    )
                case 3:
                    // 圆形亮片
                    let r = CGFloat(3.2 + 4.0 * unit(index, 423))
                    layer.fill(
                        Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)),
                        with: .color(shaded)
                    )
                default:
                    // 小三角彩旗
                    let w = CGFloat(9.0 + 7.0 * unit(index, 425))
                    var triangle = Path()
                    triangle.move(to: CGPoint(x: -w / 2, y: w / 2))
                    triangle.addLine(to: CGPoint(x: w / 2, y: w / 2))
                    triangle.addLine(to: CGPoint(x: 0, y: -w / 2))
                    triangle.closeSubpath()
                    layer.fill(triangle, with: .color(shaded))
                }
            }
        }
    }

    // MARK: - 工具

    private func starPath(center: CGPoint, radius: CGFloat) -> Path {
        var path = Path()
        let inner = radius * 0.28
        for point in 0..<8 {
            let angle = Double(point) * Double.pi / 4 - Double.pi / 2
            let r = point % 2 == 0 ? radius : inner
            let p = CGPoint(
                x: center.x + CGFloat(cos(angle)) * r,
                y: center.y + CGFloat(sin(angle)) * r
            )
            if point == 0 {
                path.move(to: p)
            } else {
                path.addLine(to: p)
            }
        }
        path.closeSubpath()
        return path
    }

    private func fract(_ value: Double) -> Double {
        value - floor(value)
    }

    private func unit(_ index: Int, _ salt: Int) -> Double {
        Double(rand(index, salt))
    }

    /// 确定性伪随机，避免每帧跳变。
    private func rand(_ index: Int, _ salt: Int) -> CGFloat {
        var value = UInt64(truncatingIfNeeded: index &* 374761393 &+ salt &* 668265263)
        value = (value ^ (value >> 13)) &* 1274126177
        value = value ^ (value >> 16)
        return CGFloat(value % 10000) / 10000
    }
}