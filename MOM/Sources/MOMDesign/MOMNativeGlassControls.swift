import SwiftUI
import UIKit

/// 播放器 / 浮层按钮使用的系统原生玻璃动作条目。
public struct MOMNativeGlassMenuAction: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let symbol: String

    public init(id: String, title: String, symbol: String) {
        self.id = id
        self.title = title
        self.symbol = symbol
    }
}

/// 原生玻璃按钮底座。
///
/// iOS 26 及以上直接使用 `UIButton.Configuration.glass()`；低于 iOS 26 没有 Liquid Glass API，
/// 使用 UIKit 原生 `UIVisualEffectView + UIBlurEffect(.systemUltraThinMaterial)` 作为系统材质底座，
/// 保证深浅模式下始终存在真实模糊玻璃面，而不是退化成 `.plain()` 无底色按钮。
/// 图标颜色始终使用动态 `UIColor.label`，由 `overrideUserInterfaceStyle` 与 App 主题同步：
/// 浅色模式为系统黑、深色模式为系统白。
private final class MOMGlassSurfaceButton: UIButton {
    private let fallbackBlur = UIVisualEffectView(effect: nil)
    private var fallbackActive = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureFallbackSurface()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureFallbackSurface()
    }

    private func configureFallbackSurface() {
        fallbackBlur.isUserInteractionEnabled = false
        fallbackBlur.isHidden = true
        fallbackBlur.clipsToBounds = true
        fallbackBlur.effect = nil
        insertSubview(fallbackBlur, at: 0)
    }

    /// `active == true` 表示当前系统没有原生 `.glass()`，改用系统材质模糊底。
    func setFallbackSurface(_ active: Bool) {
        fallbackActive = active
        if active {
            if fallbackBlur.superview == nil {
                insertSubview(fallbackBlur, at: 0)
            }
            fallbackBlur.effect = UIBlurEffect(style: .systemUltraThinMaterial)
            fallbackBlur.isHidden = false
            clipsToBounds = true
            layer.borderWidth = 0.8
            layer.borderColor = UIColor.label.withAlphaComponent(0.12).cgColor
            setNeedsLayout()
        } else {
            fallbackBlur.isHidden = true
            fallbackBlur.effect = nil
            clipsToBounds = false
            layer.borderWidth = 0
            layer.borderColor = nil
            layer.cornerRadius = 0
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard fallbackActive else { return }
        fallbackBlur.frame = bounds
        let radius = min(bounds.width, bounds.height) * 0.5
        fallbackBlur.layer.cornerRadius = radius
        fallbackBlur.layer.cornerCurve = .continuous
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
    }
}

private func momGlassAvailable() -> Bool {
    if #available(iOS 26.0, *) { return true }
    return false
}

/// iOS 26 原生 UIKit 液态玻璃按钮（`UIButton.Configuration.glass()`）。
///
/// 与 SwiftUI 自定义 `Button` / `glassEffect` 不同：这里使用的是系统原生玻璃按钮配置，
/// 玻璃的透镜折射、边缘高光、按压回弹、深浅模式材质与辅助功能响应全部由 UIKit 绘制，
/// 并且按钮真实 bounds 就是 SwiftUI 指定的尺寸，避免“玻璃只包住 20pt 图标”的缩水问题。
/// 图标与文字使用动态 `UIColor.label`：浅色模式原生黑、深色模式原生白。
public struct MOMNativeGlassButton: UIViewRepresentable {
    public let symbol: String
    public let title: String?
    public let accessibilityLabel: String
    public let size: CGSize
    public let iconPointSize: CGFloat
    public let iconWeight: UIImage.SymbolWeight
    public let isInteractive: Bool
    public let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    public init(
        symbol: String,
        title: String? = nil,
        accessibilityLabel: String,
        size: CGSize,
        iconPointSize: CGFloat = 18,
        iconWeight: UIImage.SymbolWeight = .semibold,
        isInteractive: Bool = true,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.title = title
        self.accessibilityLabel = accessibilityLabel
        self.size = size
        self.iconPointSize = iconPointSize
        self.iconWeight = iconWeight
        self.isInteractive = isInteractive
        self.action = action
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    public final class Coordinator {
        var action: () -> Void
        var lastSymbol: String?
        var lastTitle: String?
        var lastScheme: ColorScheme?

        init(action: @escaping () -> Void) {
            self.action = action
        }
    }

    public func makeUIView(context: Context) -> UIButton {
        let button = MOMGlassSurfaceButton(type: .system)
        button.clipsToBounds = false
        button.addAction(UIAction { [weak coordinator = context.coordinator] _ in
            coordinator?.action()
        }, for: .touchUpInside)
        context.coordinator.lastSymbol = symbol
        context.coordinator.lastTitle = title
        context.coordinator.lastScheme = colorScheme
        // 必须先同步主题，再挂原生玻璃配置，避免浅色模式下玻璃被按错误 trait 首次绘制。
        applyCommon(button)
        button.configuration = makeConfiguration()
        button.setFallbackSurface(!momGlassAvailable())
        return button
    }

    public func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = action
        let needsRebuild = context.coordinator.lastSymbol != symbol
            || context.coordinator.lastTitle != title
            || context.coordinator.lastScheme != colorScheme
        context.coordinator.lastSymbol = symbol
        context.coordinator.lastTitle = title
        context.coordinator.lastScheme = colorScheme
        // 先同步 overrideUserInterfaceStyle，再重建 configuration，保证系统玻璃与图标同步刷新。
        applyCommon(button)
        if needsRebuild {
            button.configuration = makeConfiguration()
            (button as? MOMGlassSurfaceButton)?.setFallbackSurface(!momGlassAvailable())
        } else {
            button.configuration?.baseForegroundColor = .label
        }
    }

    private func applyCommon(_ button: UIButton) {
        button.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        button.tintColor = .label
        button.isUserInteractionEnabled = isInteractive
        button.isAccessibilityElement = true
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityTraits = .button
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .vertical)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }

    private func makeConfiguration() -> UIButton.Configuration {
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) {
            config = .glass()
        } else {
            config = .plain()
        }
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: iconPointSize, weight: iconWeight)
        config.image = UIImage(systemName: symbol, withConfiguration: symbolConfig)
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        config.imagePadding = 0
        config.titleAlignment = .center
        if let title, !title.isEmpty {
            config.title = title
            config.imagePadding = 5
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
                return outgoing
            }
        }
        return config
    }
}

/// iOS 26 原生 UIKit 液态玻璃菜单按钮（`UIButton.Configuration.glass()` + `UIMenu`）。
/// 点击直接弹出系统原生上下文菜单，玻璃与选中态由 UIKit 负责，深浅模式图标自适应。
public struct MOMNativeGlassMenuButton: UIViewRepresentable {
    public let symbol: String
    public let accessibilityLabel: String
    public let size: CGSize
    public let iconPointSize: CGFloat
    public let items: [MOMNativeGlassMenuAction]
    public let selectedID: String
    public let onSelect: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    public init(
        symbol: String,
        accessibilityLabel: String,
        size: CGSize,
        iconPointSize: CGFloat = 18,
        items: [MOMNativeGlassMenuAction],
        selectedID: String,
        onSelect: @escaping (String) -> Void
    ) {
        self.symbol = symbol
        self.accessibilityLabel = accessibilityLabel
        self.size = size
        self.iconPointSize = iconPointSize
        self.items = items
        self.selectedID = selectedID
        self.onSelect = onSelect
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    public final class Coordinator {
        var onSelect: (String) -> Void
        var lastSignature: String?
        var lastSymbol: String?
        var lastScheme: ColorScheme?

        init(onSelect: @escaping (String) -> Void) {
            self.onSelect = onSelect
        }
    }

    public func makeUIView(context: Context) -> UIButton {
        let button = MOMGlassSurfaceButton(type: .system)
        button.clipsToBounds = false
        button.showsMenuAsPrimaryAction = true
        context.coordinator.lastSymbol = symbol
        context.coordinator.lastScheme = colorScheme
        applyCommon(button)
        button.configuration = makeConfiguration()
        button.setFallbackSurface(!momGlassAvailable())
        rebuildMenuIfNeeded(button, coordinator: context.coordinator)
        return button
    }

    public func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.onSelect = onSelect
        let needsRebuild = context.coordinator.lastSymbol != symbol
            || context.coordinator.lastScheme != colorScheme
        context.coordinator.lastSymbol = symbol
        context.coordinator.lastScheme = colorScheme
        applyCommon(button)
        if needsRebuild {
            button.configuration = makeConfiguration()
            (button as? MOMGlassSurfaceButton)?.setFallbackSurface(!momGlassAvailable())
        } else {
            button.configuration?.baseForegroundColor = .label
        }
        rebuildMenuIfNeeded(button, coordinator: context.coordinator)
    }

    private func applyCommon(_ button: UIButton) {
        button.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        button.tintColor = .label
        button.isUserInteractionEnabled = true
        button.isAccessibilityElement = true
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityTraits = .button
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .vertical)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }

    private func makeConfiguration() -> UIButton.Configuration {
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) {
            config = .glass()
        } else {
            config = .plain()
        }
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: iconPointSize, weight: .semibold)
        config.image = UIImage(systemName: symbol, withConfiguration: symbolConfig)
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        config.imagePadding = 0
        return config
    }

    private func rebuildMenuIfNeeded(_ button: UIButton, coordinator: Coordinator) {
        let signature = items.map { "\($0.id)|\($0.title)|\($0.symbol)" }.joined(separator: ";") + "#\(selectedID)"
        guard coordinator.lastSignature != signature else { return }
        coordinator.lastSignature = signature
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        let actions = items.map { item -> UIAction in
            let image = UIImage(systemName: item.symbol, withConfiguration: symbolConfig)
            return UIAction(
                title: item.title,
                image: image,
                state: item.id == selectedID ? .on : .off
            ) { [weak coordinator] _ in
                coordinator?.onSelect(item.id)
            }
        }
        button.menu = UIMenu(title: "", options: .displayInline, children: actions)
    }
}

/// 只有玻璃底座、不带可交互内容的原生玻璃圆片；用于把 `AVRoutePickerView` 叠在上层。
public struct MOMNativeGlassBackdrop: UIViewRepresentable {
    public let symbol: String
    public let iconPointSize: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    public init(symbol: String, iconPointSize: CGFloat = 18) {
        self.symbol = symbol
        self.iconPointSize = iconPointSize
    }

    public func makeUIView(context: Context) -> UIButton {
        let button = MOMGlassSurfaceButton(type: .system)
        button.clipsToBounds = false
        button.isUserInteractionEnabled = false
        button.isAccessibilityElement = false
        applyStyle(button)
        return button
    }

    public func updateUIView(_ button: UIButton, context: Context) {
        applyStyle(button)
    }

    private func applyStyle(_ button: UIButton) {
        button.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        button.configuration = makeConfiguration()
        button.configuration?.baseForegroundColor = .clear
        button.configuration?.image = button.configuration?.image?.withTintColor(.clear, renderingMode: .alwaysOriginal)
        button.tintColor = .clear
        (button as? MOMGlassSurfaceButton)?.setFallbackSurface(!momGlassAvailable())
    }

    private func makeConfiguration() -> UIButton.Configuration {
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) {
            config = .glass()
        } else {
            config = .plain()
        }
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: iconPointSize, weight: .semibold)
        config.image = UIImage(systemName: symbol, withConfiguration: symbolConfig)?
            .withTintColor(.clear, renderingMode: .alwaysOriginal)
        config.baseForegroundColor = .clear
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        config.imagePadding = 0
        return config
    }
}