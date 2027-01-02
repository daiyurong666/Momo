import SwiftUI

// MARK: - 北极光动态背景
/// 移植附件「北极光」Canvas 模板的核心视觉：
/// 夜空渐变、闪烁星空、偶发流星，以及 3 条底边起伏、向上渐隐、内部带竖向光纹的极光幕帘。
/// 由统一 BackgroundMotionView 直接通过系统 TimelineView(.animation) 驱动，深浅模式分别配色。
struct NorthernLightsBackgroundCanvas: View {
    let scheme: ColorScheme
    let animated: Bool
    var preview: Bool = false

    var body: some View {
        BackgroundMotionView(
            animated: animated,
            fps: preview ? 12 : 30
        ) { context, size, time in
            NorthernLightsRenderer.draw(
                context: &context,
                size: size,
                time: time,
                dark: scheme == .dark,
                preview: preview
            )
        }
    }
}

enum NorthernLightsRenderer {
    // 附件模板参数：bg #040712 / bg2 #0a1a28，3 条光幕，colors 绿 / 青 / 紫，星星 90，流星 0.5，速度 10，流动 0.6。
    private static let darkColors: [BackgroundRGB] = [
        BackgroundRGB(hex: 0x3DFFA8),
        BackgroundRGB(hex: 0x22D3EE),
        BackgroundRGB(hex: 0xA78BFA)
    ]
    private static let lightColors: [BackgroundRGB] = [
        BackgroundRGB(hex: 0x16B98C),
        BackgroundRGB(hex: 0x1499C7),
        BackgroundRGB(hex: 0x7460E0)
    ]

    static func draw(
        context: inout GraphicsContext,
        size: CGSize,
        time: Double,
        dark: Bool,
        preview: Bool
    ) {
        let width = Double(size.width)
        let height = Double(size.height)
        guard width > 1, height > 1 else { return }

        let rect = CGRect(origin: .zero, size: size)
        let colors = dark ? darkColors : lightColors
        let intensity = dark ? 1.1 : 0.62
        let bgTop = dark ? BackgroundRGB(hex: 0x040712) : BackgroundRGB(hex: 0xEFF8FF)
        let bgBottom = dark ? BackgroundRGB(hex: 0x0A1A28) : BackgroundRGB(hex: 0xDDEFF5)

        // 1. 夜空 / 浅色天空渐变。
        context.fill(
            Path(rect),
            with: .linearGradient(
                Gradient(colors: [bgTop.color, bgBottom.color]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )

        // 2. 星空与流星（仅深色夜空；浅色模式保持干净通透）。
        if dark {
            drawStars(context: &context, width: width, height: height, time: time, preview: preview)
            drawMeteor(context: &context, width: width, height: height, time: time)
        }

        // 3. 极光幕帘。模板的 env.time 为毫秒，换算为秒后各相位角速度为：
        // A1: speed*0.0001*(0.6+flow*2)*1000 = 1.8 rad/s；A2 0.9；A3 0.7；A4 3.8；A5 1.3；A6 0.2。
        let speed = 10.0 * 0.0001
        let flow = 0.6
        let K = speed * 1000.0
        let A1 = time * K * (0.6 + flow * 2.0)
        let A2 = time * K * 0.9
        let A3 = time * K * 0.7
        let A4 = time * K * (2.0 + flow * 3.0)
        let A5 = time * K * 1.3
        let A6 = time * K * 0.2

        let bands = 3
        let baseY = 0.70
        let bandHeight = 0.55 * Double(height)
        let amp = 0.09 * Double(height)
        let rayDensity = 1.0
        let steps = preview ? 18 : 34

        for band in 0..<bands {
            let phase = Double(band) * 1.7 + 0.6
            let bandBaseY = Double(height) * (baseY - Double(band) * 0.075)
            let color0 = colors[band % colors.count]
            let color1 = colors[(band + 1) % colors.count]

            var basePoints: [CGPoint] = []
            var topPoints: [CGPoint] = []
            basePoints.reserveCapacity(steps + 1)
            topPoints.reserveCapacity(steps + 1)

            for step in 0...steps {
                let u = Double(step) / Double(steps)
                let x = u * Double(width)
                let yBase = bandBaseY
                    + amp * (
                        sin(u * BackgroundMath.tau * 1.0 * 0.8 + A1 + phase)
                        + 0.5 * sin(u * BackgroundMath.tau * 1.0 * 2.1 - A2 + phase * 1.3)
                    )
                let hh = bandHeight * (0.55 + 0.45 * (0.5 + 0.5 * sin(u * 9.1 + A3 + phase)))
                basePoints.append(CGPoint(x: x, y: yBase))
                topPoints.append(CGPoint(x: x, y: yBase - hh))
            }

            var curtain = Path()
            curtain.move(to: basePoints[0])
            for point in basePoints.dropFirst() {
                curtain.addLine(to: point)
            }
            for point in topPoints.reversed() {
                curtain.addLine(to: point)
            }
            curtain.closeSubpath()

            let gradient = Gradient(stops: [
                .init(color: color1.opacity(0.0), location: 0.0),
                .init(color: color1.opacity(0.26 * intensity), location: 0.36),
                .init(color: color0.opacity(0.70 * intensity), location: 0.70),
                .init(color: color0.opacity(0.95 * intensity), location: 0.87),
                .init(color: color0.opacity(0.0), location: 1.0)
            ])

            context.drawLayer { layer in
                layer.addFilter(.blur(radius: preview ? 4 : 11))
                layer.fill(
                    curtain,
                    with: .linearGradient(
                        gradient,
                        startPoint: CGPoint(x: 0, y: bandBaseY - bandHeight * 1.05),
                        endPoint: CGPoint(x: 0, y: bandBaseY + amp * 0.9)
                    )
                )

                // 幕帘内部的竖向光纹：剪裁在幕帘形状内，随横向位置与时间明灭。
                layer.clip(to: curtain)
                let rayCount = preview ? 10 : 24
                let rayWidth = max(2.0, Double(width) / Double(rayCount) * 0.58)
                for ray in 0..<rayCount {
                    let u = (Double(ray) + 0.5) / Double(rayCount)
                    let x = u * Double(width)
                    let streak = (0.5 + 0.5 * sin(x * 0.08 * rayDensity + A4 + phase))
                        * (0.5 + 0.5 * sin(x * 0.031 * rayDensity - A5 + phase))
                    let gamma = min(1.0, streak * 1.6)
                    let rayAlpha = max(0.0, min(1.0, intensity * 0.55 * gamma))
                    guard rayAlpha > 0.01 else { continue }

                    let envl = 0.35 + 0.65 * (0.5 + 0.5 * sin(u * 3.1 + phase + A6))
                    let index = min(steps, max(0, Int(u * Double(steps))))
                    let topY = Double(topPoints[index].y)
                    let bottomY = Double(basePoints[index].y)
                    var rayPath = Path()
                    rayPath.addRect(CGRect(
                        x: x - rayWidth / 2.0,
                        y: topY,
                        width: rayWidth,
                        height: max(1.0, bottomY - topY)
                    ))
                    layer.fill(
                        rayPath,
                        with: .linearGradient(
                            Gradient(stops: [
                                .init(color: color1.opacity(0.0), location: 0.0),
                                .init(color: color0.opacity(rayAlpha * envl * 0.55), location: 0.62),
                                .init(color: color0.opacity(rayAlpha * envl), location: 1.0)
                            ]),
                            startPoint: CGPoint(x: x, y: topY),
                            endPoint: CGPoint(x: x, y: bottomY)
                        )
                    )
                }
            }
        }

        // 4. 地平线反光。
        let horizon = Gradient(stops: [
            .init(color: colors[0].opacity(0.0), location: 0.0),
            .init(color: colors[0].opacity(0.18 * intensity), location: 1.0)
        ])
        context.fill(
            Path(CGRect(x: 0, y: Double(height) * 0.65, width: width, height: Double(height) * 0.35)),
            with: .linearGradient(
                horizon,
                startPoint: CGPoint(x: 0, y: Double(height) * 0.65),
                endPoint: CGPoint(x: 0, y: Double(height))
            )
        )
    }

    private static func drawStars(
        context: inout GraphicsContext,
        width: Double,
        height: Double,
        time: Double,
        preview: Bool
    ) {
        let count = preview ? 36 : 90
        let tints: [BackgroundRGB] = [
            BackgroundRGB(hex: 0xFFFFFF),
            BackgroundRGB(hex: 0xFFFFFF),
            BackgroundRGB(hex: 0xD6E4FF),
            BackgroundRGB(hex: 0xFFF1DE)
        ]

        for index in 0..<count {
            let id = Double(index + 1)
            let m = pow(BackgroundMath.hash(id, 3), 2.6)
            let x = BackgroundMath.hash(id, 1) * width
            let y = pow(BackgroundMath.hash(id, 2), 1.4) * 0.85 * height
            let baseAlpha = 0.1 + 0.8 * m
            let radius = 0.3 + 0.9 * m
            let twinkleAmount = 0.2 + 0.8 * m
            let phase = BackgroundMath.hash(id, 4) * 6.28
            let speed = 0.6 + BackgroundMath.hash(id, 5) * 1.6
            let fade = pow(1.0 - (y / (0.85 * height)) * 0.7, 1.5)
            let twinkle = 1.0 - 0.6 * 0.6 * twinkleAmount * (0.5 - 0.5 * sin(time * 0.001 * speed * 1000.0 + phase))
            let alpha = baseAlpha * fade * twinkle
            guard alpha > 0.02 else { continue }
            let tint = tints[index % tints.count]

            if m > 0.7 {
                let haloRadius = radius * 5.0
                let halo = Gradient(stops: [
                    .init(color: tint.opacity(alpha * 0.35), location: 0.0),
                    .init(color: tint.opacity(0.0), location: 1.0)
                ])
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: x - haloRadius,
                        y: y - haloRadius,
                        width: haloRadius * 2,
                        height: haloRadius * 2
                    )),
                    with: .radialGradient(
                        halo,
                        center: CGPoint(x: x, y: y),
                        startRadius: 0,
                        endRadius: haloRadius
                    )
                )
            }

            context.fill(
                Path(ellipseIn: CGRect(
                    x: x - radius,
                    y: y - radius,
                    width: radius * 2,
                    height: radius * 2
                )),
                with: .color(tint.opacity(alpha))
            )
        }
    }

    private static func drawMeteor(
        context: inout GraphicsContext,
        width: Double,
        height: Double,
        time: Double
    ) {
        let meteors = 0.5
        let period = 16.0 - 12.0 * meteors
        let duration = 1.1
        let slot = floor(time / period)
        guard BackgroundMath.hash(slot, 0) <= 0.35 + 0.65 * meteors else { return }

        let start = slot * period + BackgroundMath.hash(slot, 1) * (period - duration)
        let k = (time - start) / duration
        guard k >= 0, k <= 1 else { return }

        let dir = BackgroundMath.hash(slot, 2) < 0.5 ? -1.0 : 1.0
        let angle = 0.3 + 0.4 * BackgroundMath.hash(slot, 3)
        let x0 = width * (dir > 0
            ? 0.1 + 0.5 * BackgroundMath.hash(slot, 4)
            : 0.4 + 0.5 * BackgroundMath.hash(slot, 4))
        let y0 = height * 0.3 * BackgroundMath.hash(slot, 5)
        let length = max(width, height) * (0.5 + 0.25 * BackgroundMath.hash(slot, 6))
        let dx = cos(angle) * dir
        let dy = sin(angle)

        let e = k * (0.75 + 0.25 * k)
        let headX = x0 + dx * length * e
        let headY = y0 + dy * length * e
        let tailLength = length * 0.2 * min(1.0, k * 4.0)
        let alpha = min(1.0, k * 8.0, (1.0 - k) / 0.3) * 0.85
        guard alpha > 0.01 else { return }

        var path = Path()
        path.move(to: CGPoint(x: headX - dx * tailLength, y: headY - dy * tailLength))
        path.addLine(to: CGPoint(x: headX, y: headY))
        context.stroke(
            path,
            with: .linearGradient(
                Gradient(colors: [
                    Color.white.opacity(0.0),
                    Color.white.opacity(alpha)
                ]),
                startPoint: CGPoint(x: headX - dx * tailLength, y: headY - dy * tailLength),
                endPoint: CGPoint(x: headX, y: headY)
            ),
            lineWidth: 0.9
        )

        let headRadius = 2.4
        let headGradient = Gradient(stops: [
            .init(color: Color.white.opacity(alpha * 0.7), location: 0.0),
            .init(color: Color.white.opacity(0.0), location: 1.0)
        ])
        context.fill(
            Path(ellipseIn: CGRect(
                x: headX - headRadius,
                y: headY - headRadius,
                width: headRadius * 2,
                height: headRadius * 2
            )),
            with: .radialGradient(
                headGradient,
                center: CGPoint(x: headX, y: headY),
                startRadius: 0,
                endRadius: headRadius
            )
        )
    }
}