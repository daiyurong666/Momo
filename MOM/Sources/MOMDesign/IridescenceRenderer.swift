import SwiftUI

// MARK: - 虹彩流光画布
/// 0.11.4 的虹彩流光依赖运行时编译 MSL 的 Metal 视图；在部分设备上编译失败会退到静态底图，
/// 或 Metal 视图未进入 draw 回路导致画面不动。0.11.6 改为纯 SwiftUI Canvas 渲染，
/// 与保留的背景共用 BackgroundMotionView（系统 TimelineView(.animation) 直接驱动 Canvas），
/// 完全移除运行时 MSL 编译与手动暂停闸门，深浅模式分别配色并持续流动。
struct IridescenceBackgroundCanvas: View {
    let scheme: ColorScheme
    let animated: Bool
    var preview: Bool = false

    var body: some View {
        BackgroundMotionView(
            animated: animated,
            fps: preview ? 12 : 30
        ) { context, size, time in
            IridescenceCanvasRenderer.draw(
                context: &context,
                size: size,
                time: time,
                dark: scheme == .dark,
                preview: preview
            )
        }
    }
}

enum IridescenceCanvasRenderer {
    // 原 Iridescence 默认基础色为白，全屏背景使用淡紫—粉—青—蓝虹彩色带表现折射。
    private static let darkHues: [BackgroundRGB] = [
        BackgroundRGB(hex: 0xB39DFF),
        BackgroundRGB(hex: 0xFF9CF0),
        BackgroundRGB(hex: 0x7DEEFF),
        BackgroundRGB(hex: 0x7FBFFF),
        BackgroundRGB(hex: 0x9CFFE0),
        BackgroundRGB(hex: 0xFFE0A3)
    ]
    private static let lightHues: [BackgroundRGB] = [
        BackgroundRGB(hex: 0x9B7CFF),
        BackgroundRGB(hex: 0xF07BDD),
        BackgroundRGB(hex: 0x58D2F0),
        BackgroundRGB(hex: 0x6CA4F5),
        BackgroundRGB(hex: 0x6FE0C2),
        BackgroundRGB(hex: 0xF2C374)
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
        let hues = dark ? darkHues : lightHues
        let longest = max(width, height)

        // 1. 底材：深色为深紫—靛蓝—青蓝，浅色为珠光白—淡紫—淡青。
        // 渐变起止点缓慢旋转，形成整体底色流动。
        let baseAngle = time * 0.11
        let dx = cos(baseAngle) * width * 0.62
        let dy = sin(baseAngle) * height * 0.62
        let baseColors: [Color] = dark
            ? [Color(hex: 0x120B2E), Color(hex: 0x342078), Color(hex: 0x184A6A), Color(hex: 0x1B1038)]
            : [Color(hex: 0xFBF7FF), Color(hex: 0xDED0FF), Color(hex: 0xC0ECF7), Color(hex: 0xF3E8FF)]
        context.fill(
            Path(rect),
            with: .linearGradient(
                Gradient(colors: baseColors),
                startPoint: CGPoint(x: width * 0.5 - dx, y: height * 0.5 - dy),
                endPoint: CGPoint(x: width * 0.5 + dx, y: height * 0.5 + dy)
            )
        )

        // 2. 4 条大幅流动的珀彩波带：沿 x 采样正弦曲线，模糊成柔和折射带。
        let ribbonCount = 4
        let samples = preview ? 18 : 34
        for ribbon in 0..<ribbonCount {
            let index = Double(ribbon)
            let baseY = height * (0.16 + index * 0.215)
            let amplitude = height * (0.055 + 0.015 * sin(index * 1.7 + time * 0.33))
            let thickness = height * (0.13 + 0.02 * sin(time * 0.27 + index))
            let speed = 0.48 + 0.10 * index
            let phase = index * 1.63

            var topPoints: [CGPoint] = []
            var bottomPoints: [CGPoint] = []
            topPoints.reserveCapacity(samples + 1)
            bottomPoints.reserveCapacity(samples + 1)
            for step in 0...samples {
                let u = Double(step) / Double(samples)
                let x = u * width
                let wave = sin(u * 5.6 + time * speed + phase) * amplitude
                    + sin(u * 2.4 - time * speed * 0.61 + phase * 1.4) * amplitude * 0.45
                let localThickness = thickness * (0.72 + 0.28 * sin(u * 3.4 + time * 0.39 + phase))
                let centerY = baseY + wave
                topPoints.append(CGPoint(x: x, y: centerY - localThickness * 0.5))
                bottomPoints.append(CGPoint(x: x, y: centerY + localThickness * 0.5))
            }

            var ribbonPath = Path()
            ribbonPath.move(to: topPoints[0])
            for point in topPoints.dropFirst() {
                ribbonPath.addLine(to: point)
            }
            for point in bottomPoints.reversed() {
                ribbonPath.addLine(to: point)
            }
            ribbonPath.closeSubpath()

            // 渐变沿 x 轴循环取色，色序随时间相位滚动。
            let shift = time * 0.12 + index * 0.17
            var stops: [Gradient.Stop] = []
            let stopCount = 6
            for step in 0..<stopCount {
                let position = Double(step) / Double(stopCount - 1)
                let colorIndex = Int(floor((position * Double(hues.count) + shift * Double(hues.count) * 0.5)))
                let hue = hues[((colorIndex % hues.count) + hues.count) % hues.count]
                let edgeFade = 1.0 - 0.34 * abs(position - 0.5) * 2.0
                stops.append(.init(
                    color: hue.opacity((dark ? 0.58 : 0.46) * edgeFade),
                    location: position
                ))
            }

            context.drawLayer { layer in
                layer.blendMode = dark ? .plusLighter : .normal
                layer.addFilter(.blur(radius: preview ? 5 : 16))
                layer.fill(
                    ribbonPath,
                    with: .linearGradient(
                        Gradient(stops: stops),
                        startPoint: CGPoint(x: 0, y: baseY),
                        endPoint: CGPoint(x: width, y: baseY)
                    )
                )
            }
        }

        // 3. 4 个漂移的珠光高光团。
        context.drawLayer { layer in
            layer.blendMode = dark ? .plusLighter : .normal
            for index in 0..<4 {
                let id = Double(index + 1)
                let t = time * (0.27 + 0.07 * id) + id * 1.9
                let center = CGPoint(
                    x: width * (0.5 + 0.34 * sin(t)),
                    y: height * (0.5 + 0.30 * cos(t * 1.17))
                )
                let radius = longest * (0.34 + 0.05 * sin(t * 0.8))
                let tint = hues[index % hues.count]
                let pearl = BackgroundRGB(hex: 0xFFFFFF)
                let blobGradient = Gradient(stops: [
                    .init(color: pearl.opacity(dark ? 0.30 : 0.42), location: 0.0),
                    .init(color: tint.opacity(dark ? 0.24 : 0.26), location: 0.42),
                    .init(color: tint.opacity(0.0), location: 1.0)
                ])
                layer.fill(
                    Path(ellipseIn: CGRect(
                        x: center.x - radius,
                        y: center.y - radius,
                        width: radius * 2,
                        height: radius * 2
                    )),
                    with: .radialGradient(
                        blobGradient,
                        center: center,
                        startRadius: 0,
                        endRadius: radius
                    )
                )
            }
        }

        // 4. 3 条纤细的白色折射高光线，强化“珀彩波纹”的轮廓。
        context.drawLayer { layer in
            layer.blendMode = dark ? .plusLighter : .normal
            for index in 0..<3 {
                let id = Double(index + 1)
                let baseY = height * (0.26 + id * 0.215)
                let amplitude = height * 0.045
                let phase = id * 2.2
                var line = Path()
                for step in 0...samples {
                    let u = Double(step) / Double(samples)
                    let x = u * width
                    let y = baseY
                        + sin(u * 6.1 + time * 0.72 + phase) * amplitude
                        + sin(u * 2.8 - time * 0.48 + phase) * amplitude * 0.5
                    if step == 0 {
                        line.move(to: CGPoint(x: x, y: y))
                    } else {
                        line.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                layer.drawLayer { glow in
                    glow.addFilter(.blur(radius: preview ? 1.5 : 3.5))
                    glow.stroke(
                        line,
                        with: .color(Color.white.opacity(dark ? 0.34 : 0.55)),
                        lineWidth: preview ? 1.2 : 2.0
                    )
                }
            }
        }

        // 5. 浅色模式轻压白柔光，深色模式轻压底部暗角，保证文字可读。
        if !dark {
            context.fill(Path(rect), with: .color(Color.white.opacity(0.08)))
        } else {
            let vignette = Gradient(stops: [
                .init(color: Color.black.opacity(0.0), location: 0.55),
                .init(color: Color.black.opacity(0.26), location: 1.0)
            ])
            context.fill(
                Path(rect),
                with: .radialGradient(
                    vignette,
                    center: CGPoint(x: width * 0.5, y: height * 0.5),
                    startRadius: 0,
                    endRadius: longest * 0.70
                )
            )
        }

        // 6. 极轻的固定噪点，减少大色带渐变在 OLED 上的色阶断层。
        let dotCount = preview ? 90 : 260
        for index in 0..<dotCount {
            let id = Double(index + 1)
            let x = BackgroundMath.hash(id, 41.0) * width
            let y = BackgroundMath.hash(id, 67.0) * height
            let alpha = (dark ? 0.075 : 0.045) * BackgroundMath.hash(id, 89.0)
            context.fill(
                Path(CGRect(x: x, y: y, width: 1.0, height: 1.0)),
                with: .color(Color.white.opacity(alpha))
            )
        }
    }
}