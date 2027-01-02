import SwiftUI
import UIKit
import MOMDesign

// MARK: - 5.1 翻牌全屏覆盖层（OverFullScreen + 交叉淡化 + UIVisualEffectView 暗色模糊底，无 sheet / 无彩色渐变）

/// 金光揭晓阶段：把封面卡片的全局中心传回全屏画布，让光束从卡片中心出发并铺满整屏。
private struct PeachRevealCenterPreferenceKey: PreferenceKey {
    static var defaultValue: CGPoint = .zero

    static func reduce(value: inout CGPoint, nextValue: () -> CGPoint) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// 全屏揭晓画布的绘制中心（使用画布局部坐标）。不通过环境传入时退回画布中心。
private struct PeachRevealCenterEnvironmentKey: EnvironmentKey {
    static let defaultValue: CGPoint? = nil
}

private extension EnvironmentValues {
    var peachRevealCenter: CGPoint? {
        get { self[PeachRevealCenterEnvironmentKey.self] }
        set { self[PeachRevealCenterEnvironmentKey.self] = newValue }
    }
}

struct PeachLuckyDrawView: View {
    private enum DrawStage {
        case idle
        case spinning
        case goldReveal
        case result
    }

    var onClose: (() -> Void)? = nil
    var onSelect: ((PeachLibraryItem) -> Void)? = nil
    /// 翻牌来源为 JAV 时注入 JavRanking 合成池；nil 时沿用媒体库已刮削池。
    var customPool: [PeachLibraryItem]? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var library = PeachLibraryStore.shared
    @StateObject private var history = PeachLuckyDrawStore.shared

    @State private var stage: DrawStage = .idle
    @State private var displayItem: PeachLibraryItem?
    @State private var finalItem: PeachLibraryItem?
    @State private var scalePulse: CGFloat = 1.0
    @State private var revealCenter: CGPoint = .zero
    @State private var spinTask: Task<Void, Never>?
    @State private var goldTask: Task<Void, Never>?

    private let gold = Color(hex: 0xF5B33F)
    private let spinDuration: Double = 6.0
    private let goldHoldDuration: Double = 4.0
    /// 待揭晓 / 抽取中 / 金光揭晓 / 最终展示四个阶段共用同一张卡片尺寸与位置。
    private let posterWidth: CGFloat = 240
    private let posterHeight: CGFloat = 354

    private var pool: [PeachLibraryItem] {
        if let customPool { return customPool }
        return PeachMediaRandom.eligibleItems(library.items)
    }

    private var busy: Bool {
        stage == .spinning || stage == .goldReveal
    }

    var body: some View {
        ZStack {
            // 5.1 blurBackdrop = UIVisualEffectView(dark blur) 覆盖底层页面（含 TabBar），根视图透明。
            PeachBlurBackdrop(style: .systemUltraThinMaterialDark)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { backdropTapped() }
            Color.black.opacity(0.34)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            if stage == .result, !busy, let item = finalItem {
                // 庆祝层位于最终结果页面最底层：从画面中心向四周爆开，
                // 在最大封面与文字、按钮之外露出于卡片四周，不裁剪进封面内部。
                // 内层 ZStack 显式铺满全屏并固定 zIndex，确保庆祝画布位于结果内容之下但可见。
                ZStack {
                    PeachCelebrationOverlay(isActive: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .zIndex(0)

                    resultLayout(item)
                        .transition(.opacity)
                        .zIndex(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 金光揭晓阶段的结果显示页：发散光效独立铺满全屏 Canvas，
                // 不再被卡片舞台的 320×380 光效框截断；中心仍精确锚定封面卡片。
                GeometryReader { proxy in
                    let globalFrame = proxy.frame(in: .global)
                    let targetCenter = revealCenter == .zero
                        ? CGPoint(x: globalFrame.midX, y: globalFrame.midY)
                        : revealCenter
                    let localCenter = CGPoint(
                        x: targetCenter.x - globalFrame.minX,
                        y: targetCenter.y - globalFrame.minY
                    )
                    PeachRevealRadiantAura(isActive: stage == .goldReveal)
                        .environment(\.peachRevealCenter, localCenter)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .zIndex(0)

                // 待揭晓、抽取中、金光揭晓共用同一张卡片舞台。
                posterStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 104)
                    .zIndex(1)

                if !busy {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        bottomButtons
                            .padding(.horizontal, 18)
                            .padding(.bottom, 16)
                    }
                    .zIndex(2)
                }
            }
        }
        .background(Color.clear)
        .preferredColorScheme(.dark)
        .onPreferenceChange(PeachRevealCenterPreferenceKey.self) { point in
            guard point != .zero, point != revealCenter else { return }
            revealCenter = point
        }
        .onDisappear {
            spinTask?.cancel()
            goldTask?.cancel()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                spinTask?.cancel()
                goldTask?.cancel()
                if busy { resetToIdle() }
            }
        }
    }

    // MARK: 最终结果布局（封面在文字与按钮之外占满可用空间）

    private func resultLayout(_ item: PeachLibraryItem) -> some View {
        let ratio = posterWidth / posterHeight
        return VStack(spacing: 0) {
            HStack {
                Spacer()
                Button {
                    onClose?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .modifier(PeachGlassPillModifier())
                }
                .buttonStyle(.momRowPress)
                .accessibilityLabel("关闭翻牌")
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)

            GeometryReader { proxy in
                let maxW = max(proxy.size.width - 32, 1)
                let maxH = max(proxy.size.height - 8, 1)
                let width = min(maxW, maxH * ratio)
                let height = min(maxH, width / ratio)
                realPoster(
                    item,
                    width: width,
                    height: height,
                    highlighted: false,
                    glow: true,
                    scale: 1
                )
                .frame(width: width, height: height)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)

            resultDetails(item)
                .frame(maxWidth: 420)
                .padding(.horizontal, 18)
                .padding(.top, 6)

            bottomButtons
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 卡片舞台（待揭晓上下浮动；其余阶段位置不变）

    private var posterStage: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: stage != .idle || reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            // 待揭晓金色问号卡上下浮动 ±7pt；点击开始后停在舞台中心位置，不再跳位。
            let floatY: CGFloat = (stage == .idle && !reduceMotion) ? CGFloat(sin(t * 2.4)) * 7 : 0
            ZStack {
                Circle()
                    .fill(gold.opacity(stage == .goldReveal ? 0.18 : 0.10))
                    .frame(width: 340, height: 340)
                    .blur(radius: 46)
                    .allowsHitTesting(false)
                Group {
                    if stage == .idle || displayItem == nil {
                        mysteryCover(width: posterWidth, height: posterHeight)
                            .transition(.opacity)
                    } else if let item = displayItem {
                        realPoster(
                            item,
                            width: posterWidth,
                            height: posterHeight,
                            highlighted: stage == .goldReveal,
                            glow: stage == .goldReveal,
                            scale: scalePulse
                        )
                        .id(item.id)
                        .transition(.opacity)
                    }
                }
            }
            .frame(width: posterWidth, height: posterHeight)
            .offset(y: floatY)
        }
        .frame(width: posterWidth, height: posterHeight)
        .background(
            GeometryReader { geometry in
                Color.clear.preference(
                    key: PeachRevealCenterPreferenceKey.self,
                    value: CGPoint(
                        x: geometry.frame(in: .global).midX,
                        y: geometry.frame(in: .global).midY
                    )
                )
            }
            .allowsHitTesting(false)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(stage == .idle ? "金色问号神秘封面，点击空白处可退出" : "正在抽取，焦点封面轮播中")
    }

    private func realPoster(_ item: PeachLibraryItem, width: CGFloat, height: CGFloat, highlighted: Bool, glow: Bool, scale: CGFloat) -> some View {
        PeachPosterImage(
            localPath: item.effectivePosterPath,
            remoteURL: item.effectiveRemotePosterURLString,
            cornerRadius: 18,
            autoCrop: item.autoCropEnabled,
            aspectRatio: width / height
        )
        .frame(width: width, height: height)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(gold.opacity(highlighted ? 0.95 : 0.55), lineWidth: highlighted ? 3 : 1)
        )
        .shadow(color: gold.opacity(glow ? 0.65 : (highlighted ? 0.5 : 0.25)), radius: glow ? 28 : 12)
        .scaleEffect(scale)
    }

    private func mysteryCover(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: 0x331A04), Color(hex: 0xC26E0E), Color(hex: 0xFFD14D), Color(hex: 0x7A3D06)],
                startPoint: .bottomLeading,
                endPoint: .topTrailing
            )
            RadialGradient(
                colors: [Color(hex: 0xFFF0A8).opacity(0.46), Color.clear],
                center: UnitPoint(x: 0.5, y: 0.43),
                startRadius: 8,
                endRadius: 200
            )
            VStack(spacing: 8) {
                Text("?")
                    .momScaledFont(132, weight: .bold, maxScale: 1.15)
                    .foregroundStyle(Color(hex: 0x301A04).opacity(0.88))
                Text("等待揭晓")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Color(hex: 0x3B1C04).opacity(0.78))
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(gold.opacity(0.85), lineWidth: 1.2)
        )
        .shadow(color: Color(hex: 0xFFB43A).opacity(0.32), radius: 18, y: 8)
        .accessibilityLabel("金色问号神秘封面，抽取后揭晓")
    }

    private func resultDetails(_ item: PeachLibraryItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(code(for: item))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(gold)
                if !item.metadata.rating.isEmpty {
                    Text("\(item.metadata.rating) 分")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.72))
                }
            }
            Text(metadataLine(item))
                .font(.caption2)
                .foregroundStyle(Color.white.opacity(0.68))
                .lineLimit(1)
            Text(item.metadata.actorNames.isEmpty ? "演员信息未收录" : item.metadata.actorNames.joined(separator: " · "))
                .font(.caption.weight(.medium))
                .foregroundStyle(Color(hex: 0xFAACC6))
                .lineLimit(1)
            Text(item.metadata.title.isEmpty ? code(for: item) : item.metadata.title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            let tags = item.metadata.genreList
            if !tags.isEmpty {
                Text(tags.prefix(5).joined(separator: "  "))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.66))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 420, alignment: .leading)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    @ViewBuilder
    private var bottomButtons: some View {
        if stage == .result, let item = finalItem {
            HStack(spacing: 12) {
                Button {
                    onSelect?(item)
                    onClose?()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                        Text("起飞！")
                    }
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Color(hex: 0x241703))
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 50)
                    .background(Capsule().fill(gold))
                    .contentShape(Capsule())
                }
                .buttonStyle(.momRowPress)

                Button {
                    startDraw()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                        Text("再抽一次")
                    }
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .modifier(PeachGlassPillModifier())
                    .contentShape(Capsule())
                }
                .buttonStyle(.momRowPress)
            }
        } else {
            Button {
                startDraw()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                    Text("开始")
                }
                .font(.headline.weight(.semibold))
                .foregroundStyle(Color(hex: 0xFFF1CF))
                .frame(width: pool.isEmpty ? 340 : 200, height: 50)
                .modifier(PeachLuckyStartGlass(enabled: !pool.isEmpty))
                .contentShape(Capsule())
            }
            .buttonStyle(.momRowPress)
            .disabled(pool.isEmpty)
            .opacity(pool.isEmpty ? 0.42 : 1)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("开始抽奖")
        }
    }

    private func backdropTapped() {
        guard stage == .idle || stage == .result else { return }
        onClose?()
    }

    // MARK: 四阶段动效（保留原时长/曲线；数据来源与历史相同）

    private func startDraw() {
        guard stage == .idle || stage == .result, !pool.isEmpty else { return }
        spinTask?.cancel()
        goldTask?.cancel()
        let candidates = pool
        let previousIDs = Set(history.previousIdentifiers)
        let previous = candidates.filter { previousIDs.contains($0.id) }
        guard let picked = PeachMediaRandom.select(from: candidates, count: 1, excluding: previous).first
            ?? PeachMediaRandom.select(from: candidates, count: 1, excluding: []).first else { return }
        finalItem = picked
        displayItem = picked
        scalePulse = 1.0
        if reduceMotion {
            stage = .goldReveal
            finishRevealSoon()
            return
        }
        stage = .spinning
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        spinTask = Task { @MainActor in
            let started = Date()
            var step = 0
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(started)
                if elapsed >= spinDuration { break }
                let progress = min(1, max(0, elapsed / spinDuration))
                // 5.1 二次 ease-in 递减：起步 0.294s → 末段 0.063s。
                let interval = 0.294 + (0.063 - 0.294) * progress * progress
                let candidate = candidates[(step * 5 + 2) % candidates.count]
                step += 1
                if candidate.id != displayItem?.id {
                    withAnimation(Motion.control) { displayItem = candidate }
                }
                let nanos = UInt64(max(0.03, interval) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
            }
            guard !Task.isCancelled else { return }
            beginGoldReveal()
        }
    }

    private func beginGoldReveal() {
        stage = .goldReveal
        withAnimation(.spring(response: 0.46, dampingFraction: 0.70)) {
            displayItem = finalItem
            scalePulse = 1.045
        }
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        finishRevealSoon()
    }

    private func finishRevealSoon() {
        goldTask?.cancel()
        let hold = reduceMotion ? 0.4 : goldHoldDuration
        goldTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.draw) {
                stage = .result
                scalePulse = 1.0
            }
            if let finalItem { history.record(identifiers: [finalItem.id]) }
        }
    }

    private func resetToIdle() {
        spinTask?.cancel()
        goldTask?.cancel()
        withAnimation(Motion.standard) {
            stage = .idle
            displayItem = nil
            finalItem = nil
            scalePulse = 1.0
        }
    }

    private func code(for item: PeachLibraryItem) -> String {
        if !item.metadata.normalizedNumber.isEmpty { return item.metadata.normalizedNumber }
        let parsed = PeachFilenameCodeRules.code(fromFileName: item.record.name)
        return parsed.isEmpty ? "番号未识别" : parsed
    }

    private func metadataLine(_ item: PeachLibraryItem) -> String {
        let date = item.metadata.releaseDate.isEmpty ? "日期未知" : item.metadata.releaseDate
        let minutes = item.metadata.duration > 0 ? Int((item.metadata.duration / 60.0).rounded()) : 0
        return minutes > 0 ? "\(date)  ·  \(minutes) 分钟" : date
    }
}

// MARK: - 金光揭晓阶段持续向外发散的光效（全屏无边界，取代明暗呼吸）

private struct PeachRevealRadiantAura: View {
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.peachRevealCenter) private var revealCenter: CGPoint?
    @State private var startedAt: Date = Date()

    private let colors: [Color] = [
        Color(hex: 0xFFE76B),
        Color(hex: 0xFFB23E),
        Color(hex: 0xFF4FA3),
        Color(hex: 0x58E6FF),
        Color(hex: 0xC77DFF)
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isActive || reduceMotion)) { timeline in
            let elapsed = radiantElapsed(at: timeline.date)
            Canvas { context, size in
                guard isActive, elapsed >= 0 else { return }
                draw(in: &context, size: size, elapsed: elapsed)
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

    /// 时间计算放在普通方法里，避免 ViewBuilder 内多分支赋值影响 TimelineView 泛型推断。
    private func radiantElapsed(at date: Date) -> Double {
        if reduceMotion { return 0.62 }
        guard isActive else { return -1 }
        return max(0, date.timeIntervalSince(startedAt))
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, elapsed: Double) {
        guard size.width > 1, size.height > 1 else { return }
        let center = revealCenter ?? CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let screenSpan = max(size.width, size.height)
        // 光束与光环按整屏对角线量级扩散，只受屏幕边缘自然裁切，不再有卡片四周的矩形边界。
        let rayReach = max(screenSpan * 0.9, 320)
        // 柔和底色仍聚焦在封面附近，渐变末端完全透明，不会产生硬边。
        let haloRadius = min(max(screenSpan * 0.42, 220), 360)

        // 恒定暖色柔光底，不做明暗呼吸。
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
                    colors[0].opacity(0.22),
                    colors[1].opacity(0.10),
                    Color.clear
                ]),
                center: center,
                startRadius: 10,
                endRadius: haloRadius
            )
        )

        // 持续向外扩散的细光束：沿半径方向连续传播到整屏。
        let rayCount = 24
        let period = 1.45
        for index in 0..<rayCount {
            let angle = Double(index) / Double(rayCount) * Double.pi * 2
                + (unit(index, 601) - 0.5) * 0.18
            let phase = fract(elapsed / period + unit(index, 603))
            let startR = rayReach * CGFloat(0.05 + 0.92 * phase)
            let length = rayReach * CGFloat(0.12 + 0.18 * unit(index, 605))
            let endR = startR + length
            let alpha = sin(phase * Double.pi) * (0.36 + 0.36 * unit(index, 607))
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
                style: StrokeStyle(lineWidth: 6.5, lineCap: .round)
            )
            context.stroke(
                path,
                with: .color(color.opacity(alpha)),
                style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
            )
        }

        // 向外扩张的光环。
        for ring in 0..<2 {
            let phase = fract(elapsed / 1.95 + Double(ring) / 2.0)
            let radius = rayReach * CGFloat(0.10 + 0.92 * phase)
            let alpha = (1.0 - phase) * 0.42
            guard alpha > 0.01, radius > 1 else { continue }
            let color = ring == 0 ? colors[1] : colors[3]
            let rect = CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            )
            context.stroke(
                Path(ellipseIn: rect),
                with: .color(color.opacity(alpha)),
                lineWidth: 1.5 + 1.4 * CGFloat(1 - phase)
            )
        }
    }

    private func fract(_ value: Double) -> Double {
        value - floor(value)
    }

    private func unit(_ index: Int, _ salt: Int) -> Double {
        var value = UInt64(truncatingIfNeeded: index &* 374761393 &+ salt &* 668265263)
        value = (value ^ (value >> 13)) &* 1274126177
        value = value ^ (value >> 16)
        return Double(value % 10000) / 10000
    }
}

private struct PeachLuckyStartGlass: ViewModifier {
    let enabled: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    private let gold = Color(hex: 0xF5B33F)

    func body(content: Content) -> some View {
        let shape = Capsule()
        if reduceTransparency {
            content
                .background(shape.fill(scheme == .dark ? Color(hex: 0x302415) : Color(hex: 0xFFF4DA)))
                .overlay(shape.stroke(gold.opacity(0.78), lineWidth: 1))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(gold.opacity(enabled ? 0.52 : 0.22)).interactive(), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(shape.fill(gold.opacity(0.20)))
                .overlay(shape.stroke(gold.opacity(0.82), lineWidth: 1))
        }
    }
}

private extension View {
    @ViewBuilder
    func scrollDisabledCompat(_ disabled: Bool) -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDisabled(disabled)
        } else {
            self
        }
    }
}

// MARK: - UIKit OverFullScreen 宿主（透明根视图 + 交叉淡化 + 覆盖 TabBar，起飞回调打开详情）

public struct PeachLuckyDrawPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let customPool: [PeachLibraryItem]?
    let onSelect: (PeachLibraryItem) -> Void

    public init(
        isPresented: Binding<Bool>,
        customPool: [PeachLibraryItem]? = nil,
        onSelect: @escaping (PeachLibraryItem) -> Void
    ) {
        self._isPresented = isPresented
        self.customPool = customPool
        self.onSelect = onSelect
    }

    public func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    public func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        return controller
    }

    public func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        context.coordinator.parent = self
        context.coordinator.sync(presenter: uiViewController)
    }

    public final class Coordinator {
        var parent: PeachLuckyDrawPresenter
        weak var presenter: UIViewController?
        weak var presentedController: UIViewController?
        private var isPresenting = false
        private var retryCount = 0

        init(parent: PeachLuckyDrawPresenter) {
            self.parent = parent
        }

        func sync(presenter: UIViewController) {
            self.presenter = presenter
            if parent.isPresented {
                if presentedController == nil && !isPresenting {
                    present()
                }
            } else if let controller = presentedController {
                isPresenting = false
                controller.dismiss(animated: true) { [weak self] in
                    self?.presentedController = nil
                }
            }
        }

        private func present() {
            guard let presenter, presenter.view.window != nil else {
                guard retryCount < 10 else { return }
                retryCount += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    guard let self, let presenter = self.presenter else { return }
                    self.sync(presenter: presenter)
                }
                return
            }
            retryCount = 0
            isPresenting = true
            var top = presenter
            while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
            let host = UIHostingController(rootView: PeachLuckyDrawView(
                onClose: { [weak self] in self?.dismiss(completion: nil) },
                onSelect: { [weak self] item in
                    let callback = self?.parent.onSelect
                    self?.selectedCallback = { callback?(item) }
                },
                customPool: parent.customPool
            ))
            host.view.backgroundColor = .clear
            host.modalPresentationStyle = .overFullScreen
            host.modalTransitionStyle = .crossDissolve
            top.present(host, animated: true) { [weak self] in
                self?.isPresenting = false
                self?.presentedController = host
            }
        }

        private var selectedCallback: (() -> Void)?

        private func dismiss(completion: (() -> Void)?) {
            guard let controller = presentedController ?? presenter?.presentedViewController else {
                isPresenting = false
                if parent.isPresented { parent.isPresented = false }
                completion?()
                return
            }
            isPresenting = false
            controller.dismiss(animated: true) { [weak self] in
                self?.presentedController = nil
                if self?.parent.isPresented == true { self?.parent.isPresented = false }
                self?.selectedCallback?()
                self?.selectedCallback = nil
                completion?()
            }
        }
    }
}