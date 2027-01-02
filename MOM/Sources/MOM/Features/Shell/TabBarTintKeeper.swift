import UIKit
import MOMDesign

/// 底栏选中项冷启动随机色强制器。
///
/// SwiftUI `TabView` 在以下时机都会重建/刷新底栏的项外观，仅设置实例 `UITabBar.tintColor`
/// 在 iOS 26 下滚最小化（`tabBarMinimizeBehavior(.onScrollDown)`）后会被系统重新解析为默认蓝：
/// 1. 创建任何底栏前先写入 `UITabBar.appearance().tintColor`，新底栏天然继承冷启动色；
/// 2. 同时把 `tintColor` 写入 `UITabBarAppearance` 的 stacked / inline / compactInline 三种布局
///    的选中图标色与标题色，并分别落到 `standardAppearance` 与 `scrollEdgeAppearance`，
///    这样底栏从完整形态收缩成胶囊形态时，系统读取的仍是冷启动红 / 绿；
/// 3. 启动后每 0.05s 检查当前场景所有 `UITabBar`，发现 `tintColor` 或任一布局外观偏离立即写回；
/// 4. `RootShell` 切换标签 / 回到前台 / 明暗模式变化时触发 burst，在 SwiftUI 更新后立即补写。
///
/// 只改选中态颜色，不覆盖底栏材质、Liquid Glass 背景或布局；颜色只来自 `Brand.tabBarTint`
/// （冷启动红 `#FA114F` / 绿 `#A6FF00`，浅色模式对应深红 `#C70A3C` / 深绿 `#0E6B3D`）。
final class TabBarTintKeeper: NSObject {
    static let shared = TabBarTintKeeper()

    private let tintColor: UIColor = Brand.tabBarTint
    private var timer: Timer?
    private var installed = false

    private override init() {
        super.init()
    }

    func install() {
        if installed {
            enforceNow()
            return
        }
        installed = true
        UITabBar.appearance().tintColor = tintColor
        let timer = Timer(
            timeInterval: 0.05,
            target: self,
            selector: #selector(timerTick(_:)),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(didBecomeActive(_:)),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        DispatchQueue.main.async { [weak self] in
            self?.enforceNow()
        }
    }

    /// SwiftUI 更新可能晚于当前 runloop，因此在切换标签 / 主题 / 回前台后补写多次。
    func scheduleBurst() {
        enforceNow()
        for delay in [0.02, 0.08, 0.20, 0.45] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.enforceNow()
            }
        }
    }

    @objc private func timerTick(_ timer: Timer) {
        enforceNow()
    }

    @objc private func didBecomeActive(_ notification: Notification) {
        enforceNow()
    }

    func enforceNow() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                enforce(in: window)
            }
        }
    }

    private func enforce(in window: UIWindow) {
        guard let root = window.rootViewController else { return }
        var bars = tabBars(in: root)
        if bars.isEmpty {
            bars = findTabBarViews(in: window)
        }
        for bar in bars {
            applyTint(to: bar)
        }
    }

    private func applyTint(to bar: UITabBar) {
        let traits = bar.traitCollection
        if !Self.matches(bar.tintColor, tint: tintColor, traits: traits) {
            bar.tintColor = tintColor
        }
        let standard = bar.standardAppearance
        if needsAppearanceUpdate(standard, traits: traits) {
            bar.standardAppearance = configuredAppearance(from: standard)
        }
        if let scrollEdge = bar.scrollEdgeAppearance,
           needsAppearanceUpdate(scrollEdge, traits: traits) {
            bar.scrollEdgeAppearance = configuredAppearance(from: scrollEdge)
        }
    }

    private func needsAppearanceUpdate(_ appearance: UITabBarAppearance, traits: UITraitCollection) -> Bool {
        let layouts = [
            appearance.stackedLayoutAppearance,
            appearance.inlineLayoutAppearance,
            appearance.compactInlineLayoutAppearance,
        ]
        for layout in layouts {
            if !Self.matches(layout.selected.iconColor, tint: tintColor, traits: traits) { return true }
            let titleColor = layout.selected.titleTextAttributes[.foregroundColor] as? UIColor
            if !Self.matches(titleColor, tint: tintColor, traits: traits) { return true }
        }
        return false
    }

    private func configuredAppearance(from existing: UITabBarAppearance) -> UITabBarAppearance {
        let appearance = existing.copy()
        let layouts = [
            appearance.stackedLayoutAppearance,
            appearance.inlineLayoutAppearance,
            appearance.compactInlineLayoutAppearance,
        ]
        for layout in layouts {
            layout.selected.iconColor = tintColor
            var attributes = layout.selected.titleTextAttributes
            attributes[.foregroundColor] = tintColor
            layout.selected.titleTextAttributes = attributes
        }
        return appearance
    }

    private static func matches(_ color: UIColor?, tint: UIColor, traits: UITraitCollection) -> Bool {
        guard let color else { return false }
        let resolvedColor = color.resolvedColor(with: traits)
        let resolvedTint = tint.resolvedColor(with: traits)
        return resolvedColor.isEqual(resolvedTint)
    }

    private func tabBars(in controller: UIViewController) -> [UITabBar] {
        var bars: [UITabBar] = []
        if let tab = controller as? UITabBarController {
            bars.append(tab.tabBar)
        }
        if let presented = controller.presentedViewController {
            bars.append(contentsOf: tabBars(in: presented))
        }
        for child in controller.children {
            bars.append(contentsOf: tabBars(in: child))
        }
        return bars
    }

    private func findTabBarViews(in view: UIView) -> [UITabBar] {
        var bars: [UITabBar] = []
        if let tabBar = view as? UITabBar {
            bars.append(tabBar)
        }
        for subview in view.subviews {
            bars.append(contentsOf: findTabBarViews(in: subview))
        }
        return bars
    }
}