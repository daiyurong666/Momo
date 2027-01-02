import SwiftUI
import UIKit
import MOMDesign

// MARK: - 设置 · 外观 · 图标半屏弹层
/// 显示深色 / 浅色桌面图标缩略图与模式名称；
/// 选中项使用冷启动随机色（Brand.accent）绘制外边框，点击后只切换桌面图标，不修改 App 深浅模式。
struct AppIconPickerSheet: View {
    @ObservedObject private var store = AppIconSelectionStore.shared

    var body: some View {
        VStack(spacing: Space.xl) {
            HStack(spacing: 34) {
                ForEach(AppIconOption.allCases) { option in
                    Button {
                        select(option)
                    } label: {
                        optionCard(option)
                    }
                    .buttonStyle(.momRowPress)
                    .accessibilityLabel(option.title)
                    .accessibilityValue(store.selected == option ? "已选中" : "")
                }
            }
            .padding(.top, Space.xl)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Motion.control, value: store.selected)
        .alert("图标切换失败", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private func select(_ option: AppIconOption) {
        guard store.selected != option else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        store.select(option)
    }

    private func optionCard(_ option: AppIconOption) -> some View {
        let isSelected = store.selected == option
        return VStack(spacing: Space.sm) {
            ZStack {
                // 选中边框向外留出 5pt，避免压住图标本体；颜色取冷启动随机强调色。
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(isSelected ? Brand.accent : Color.clear, lineWidth: 3.5)
                    .frame(width: 102, height: 102)

                Group {
                    if let image = option.previewImage {
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                    } else {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                            .overlay {
                                Image(systemName: "app.fill")
                                    .font(.title.weight(.semibold))
                                    .foregroundStyle(TextColor.secondary)
                            }
                    }
                }
                .frame(width: 86, height: 86)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            Text(option.title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// 图标选择弹层固定为半屏（iOS 16+；旧系统回退系统默认 sheet）。
struct AppIconSheetPresentation: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}