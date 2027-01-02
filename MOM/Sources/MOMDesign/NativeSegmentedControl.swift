import SwiftUI
import UIKit

/// 液态玻璃分段控件：发现页「订阅 / 模块」使用。
///
/// - 轨道：iOS 26+ 用系统 `glassEffect(.regular, in: Capsule())`；
///   iOS 15–25 退回 `.ultraThinMaterial` 胶囊 + 系统描边与阴影；
/// - 选中滑块：`matchedGeometryEffect` 负责滑动动画；iOS 26+ 使用
///   `glassEffect(.regular.tint(...).interactive(), in: Capsule())`；
/// - 按压反馈：显式 `isPressing` / `pressedIndex` 驱动跟手缩放、压暗与轻触反馈；
/// - 按住横向拖动：按触点所在分段实时切换，与 5.1 `UISegmentedControl` 一致。
public struct MOMNativeSegmentedControl: View {
    public let items: [String]
    /// 与 items 等长的可选图标；缺省或 nil 表示该段只显示文字。
    public let images: [UIImage?]
    @Binding public var selectedIndex: Int
    public let accentColor: UIColor?
    public let selectedTextColor: UIColor
    public let onChange: ((Int) -> Void)?
    public let compact: Bool
    public let fontPointSize: CGFloat

    @Namespace private var selectionNamespace
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    /// 是否处于按住状态（整轨抬起/压下反馈）。
    @State private var isPressing = false
    /// 当前手指压住的分段。
    @State private var pressedIndex: Int?
    @State private var lastDragIndex: Int?

    public init(
        items: [String],
        selectedIndex: Binding<Int>,
        accentColor: UIColor? = nil,
        selectedTextColor: UIColor = .black,
        images: [UIImage?] = [],
        compact: Bool = false,
        fontPointSize: CGFloat = 15,
        onChange: ((Int) -> Void)? = nil
    ) {
        self.items = items
        self.images = images
        self._selectedIndex = selectedIndex
        self.accentColor = accentColor
        self.selectedTextColor = selectedTextColor
        self.compact = compact
        self.fontPointSize = fontPointSize
        self.onChange = onChange
    }

    public var body: some View {
        GeometryReader { geo in
            let totalWidth = max(geo.size.width, 1)
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, title in
                    segment(title: title, index: index)
                }
            }
            .padding(compact ? 3 : 4)
            .background(trackBackground)
            .overlay {
                // 按住时整条轨道轻微内收，给出明确可感知的触觉前反馈。
                trackShape
                    .stroke(Color.white.opacity(isPressing ? 0.24 : 0), lineWidth: 0.8)
            }
            .scaleEffect(reduceMotion ? 1 : (isPressing ? 0.992 : 1))
            .contentShape(trackShape)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        guard items.count > 1, totalWidth > 1 else { return }
                        let index = segmentIndex(atX: value.location.x, totalWidth: totalWidth)
                        if !isPressing {
                            beginPress(at: index)
                            lastDragIndex = index
                            return
                        }
                        guard index != lastDragIndex else { return }
                        lastDragIndex = index
                        withAnimation(reduceMotion ? nil : Motion.press) {
                            pressedIndex = index
                        }
                        if index != clampedSelection {
                            select(index)
                        }
                    }
                    .onEnded { value in
                        let finalIndex: Int? = totalWidth > 1
                            ? segmentIndex(atX: value.location.x, totalWidth: totalWidth)
                            : pressedIndex
                        let target = finalIndex ?? pressedIndex
                        if let target, target != clampedSelection {
                            select(target)
                        }
                        endPress()
                    }
            )
            .animation(reduceMotion ? nil : Motion.press, value: isPressing)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("分段选择")
        }
    }

    // MARK: - 轨道

    private var trackShape: Capsule {
        Capsule(style: .continuous)
    }

    @ViewBuilder
    private var trackBackground: some View {
        if reduceTransparency {
            trackShape
                .fill(scheme == .dark ? Color(hex: 0x1E1E24) : Color(hex: 0xFFFFFF))
                .overlay(trackShape.stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            // iOS 26+：系统液态玻璃轨道（折射、高光、自适应明暗全部由系统渲染）。
            Color.clear.glassEffect(.regular, in: trackShape)
        } else {
            trackShape
                .fill(.ultraThinMaterial)
                .overlay(
                    trackShape.stroke(
                        Color.white.opacity(scheme == .dark ? 0.16 : 0.46),
                        lineWidth: 0.8
                    )
                )
                .shadow(color: Color.black.opacity(0.10), radius: 10, y: 4)
        }
    }

    // MARK: - 分段按钮

    private func segment(title: String, index: Int) -> some View {
        let selected = clampedSelection == index
        let pressed = pressedIndex == index
        return HStack(spacing: compact ? 4 : 6) {
            if let image = image(at: index) {
                Image(uiImage: image.withRenderingMode(.alwaysTemplate))
                    .momScaledFont(fontPointSize - (compact ? 2 : 0), weight: .semibold)
                    .imageScale(.medium)
            }
            Text(title)
                .momScaledFont(fontPointSize, weight: selected ? .semibold : .medium)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .foregroundStyle(selected ? Color(uiColor: selectedTextColor) : Color.primary.opacity(0.86))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if selected {
                selectionIndicator
                    .matchedGeometryEffect(id: "mom.segmented.selection", in: selectionNamespace)
                    .scaleEffect(reduceMotion ? 1 : (pressed ? 0.95 : 1))
            }
        }
        .scaleEffect(reduceMotion ? 1 : (pressed ? 0.93 : 1))
        .opacity(pressed ? 0.72 : 1)
        .contentShape(trackShape)
        .zIndex(pressed ? 1 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            select(index)
        }
    }

    @ViewBuilder
    private var selectionIndicator: some View {
        if reduceTransparency {
            trackShape.fill(accent)
        } else if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(.regular.tint(accent.opacity(0.92)).interactive(), in: trackShape)
        } else {
            ZStack {
                trackShape.fill(.ultraThinMaterial)
                trackShape.fill(accent.opacity(0.92))
                trackShape.stroke(Color.white.opacity(0.34), lineWidth: 0.8)
            }
            .shadow(color: Color.black.opacity(0.18), radius: 6, y: 2)
        }
    }

    // MARK: - 数据与交互

    private var clampedSelection: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(selectedIndex, 0), items.count - 1)
    }

    private var accent: Color {
        accentColor.map { Color(uiColor: $0) } ?? Brand.accent
    }

    private func image(at index: Int) -> UIImage? {
        guard index >= 0, index < images.count else { return nil }
        return images[index]
    }

    private func segmentIndex(atX x: CGFloat, totalWidth: CGFloat) -> Int {
        let inset: CGFloat = compact ? 3 : 4
        let innerWidth = max(totalWidth - inset * 2, 1)
        let relativeX = x - inset
        let raw = Int(floor((relativeX / innerWidth) * CGFloat(items.count)))
        return min(max(raw, 0), max(items.count - 1, 0))
    }

    private func beginPress(at index: Int) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.55)
        lastDragIndex = nil
        withAnimation(reduceMotion ? nil : Motion.press) {
            pressedIndex = index
            isPressing = true
        }
    }

    private func endPress() {
        lastDragIndex = nil
        withAnimation(reduceMotion ? nil : Motion.press) {
            pressedIndex = nil
            isPressing = false
        }
    }

    private func select(_ index: Int) {
        guard index >= 0, index < items.count, index != clampedSelection else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(reduceMotion ? nil : Motion.tab) {
            selectedIndex = index
        }
        onChange?(index)
    }
}
