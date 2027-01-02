import SwiftUI
import UIKit
import MOMDesign

// MARK: - 设置 · 外观 · 动态背景风格弹层
/// 以两列网格展示全部 3 个实时动态缩略图（流动渐变、虹彩流光、北极光）；
/// 选中项使用冷启动随机色（Brand.accent）描边，点击立即切换全局动态背景风格，
/// 不修改「动态背景」总开关，也不影响 App 深浅模式。
struct DynamicBackgroundPickerSheet: View {
    @AppStorage("mom.dynamicBackgroundStyle") private var styleRaw: String = DynamicBackgroundStyle.flowingGradient.rawValue

    private let columns: [GridItem] = [
        GridItem(.flexible(), spacing: Space.md),
        GridItem(.flexible(), spacing: Space.md)
    ]

    private var selectedStyle: DynamicBackgroundStyle {
        DynamicBackgroundStyle(rawValue: styleRaw) ?? .flowingGradient
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: Space.md) {
                Text("共 \(DynamicBackgroundStyle.allCases.count) 种实时动态背景，点击即可切换")
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, Space.md)

                LazyVGrid(columns: columns, alignment: .center, spacing: Space.lg) {
                    ForEach(DynamicBackgroundStyle.allCases) { style in
                        Button {
                            select(style)
                        } label: {
                            styleCard(style)
                        }
                        .buttonStyle(.momRowPress)
                        .accessibilityLabel(style.title)
                        .accessibilityValue(selectedStyle == style ? "已选中" : "")
                    }
                }
                .padding(.bottom, Space.xl)
            }
            .padding(.horizontal, Space.md)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Motion.control, value: styleRaw)
    }

    private func select(_ style: DynamicBackgroundStyle) {
        guard selectedStyle != style else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        styleRaw = style.rawValue
    }

    private func styleCard(_ style: DynamicBackgroundStyle) -> some View {
        let isSelected = selectedStyle == style
        return VStack(spacing: Space.xs) {
            ZStack {
                // 选中边框向外留 6pt，避免压住缩略图本体；颜色取冷启动随机强调色。
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(isSelected ? Brand.accent : Color.clear, lineWidth: 3.5)
                    .frame(width: 116, height: 152)

                DynamicBackgroundPreview(style: style)
                    .frame(width: 104, height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                    .overlay(alignment: .topTrailing) {
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .momScaledFont(18, weight: .semibold, maxScale: 1.3)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Color.white, Brand.accent)
                                .padding(6)
                                .accessibilityHidden(true)
                        }
                    }
            }
            Text(style.title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(style.subtitle)
                .font(.caption2)
                .foregroundStyle(TextColor.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// 动态背景选项使用大尺寸 sheet 并允许滚动；旧系统回退系统默认 sheet。
struct DynamicBackgroundSheetPresentation: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}