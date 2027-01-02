import SwiftUI
import UIKit

/// 进入模块 / 详情页时隐藏系统底栏（由系统转场统一驱动）。
///
/// 设计原则：
/// 1. 只声明 SwiftUI 原生 `toolbar` 可见性，由 NavigationStack 的 push / pop
///    转场自行同步底栏的隐藏与恢复，不在转场中途修改 `UITabBar.isHidden`；
/// 2. iOS 16+ 不再同时写入 UIKit `hidesBottomBarWhenPushed`，避免 SwiftUI 与 UIKit
///    两套底栏显隐动画叠加造成推入/返回闪烁；iOS 15 才回退到原生配置器；
/// 3. 不缓存 token、不主动触发布局，因此返回时不会触发页面重排或闪烁。
public struct HidesTabBar: ViewModifier {
    public init() {}

    @ViewBuilder
    public func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            // 只用 SwiftUI 原生 toolbar visibility，交由 NavigationStack / zoom 转场统一动画，
            // 避免同时改写 UIKit hidesBottomBarWhenPushed 造成底栏二次布局与页面闪烁。
            content
                .toolbarVisibility(.hidden, for: .tabBar)
        } else if #available(iOS 16.0, *) {
            content
                .toolbar(.hidden, for: .tabBar)
        } else {
            content
                .background(
                    TabBarPushedHostConfigurator()
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                )
        }
    }
}

/// 根页面显式声明底栏可见，避免从沉浸页返回时继承隐藏状态。
/// 仅声明 SwiftUI 原生可见性，不参与布局，也不直接改 UIKit 的 tabBar 状态。
public struct ShowsTabBar: ViewModifier {
    public init() {}

    @ViewBuilder
    public func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.toolbarVisibility(.visible, for: .tabBar)
        } else if #available(iOS 16.0, *) {
            content.toolbar(.visible, for: .tabBar)
        } else {
            content
        }
    }
}

public extension View {
    func hidesTabBar() -> some View { modifier(HidesTabBar()) }
    func showsTabBar() -> some View { modifier(ShowsTabBar()) }
}

// MARK: - 原生 hidesBottomBarWhenPushed 配置

/// 纯配置控制器：把承载当前 SwiftUI 页面的宿主控制器标记为
/// `hidesBottomBarWhenPushed = true`，底栏的显隐动画完全交给系统导航控制器。
private struct TabBarPushedHostConfigurator: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> TabBarPushedHostController {
        TabBarPushedHostController()
    }

    func updateUIViewController(_ uiViewController: TabBarPushedHostController, context: Context) {}
}

private final class TabBarPushedHostController: UIViewController {
    init() {
        super.init(nibName: nil, bundle: nil)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func willMove(toParent parent: UIViewController?) {
        super.willMove(toParent: parent)
        applyHidesBottomBarWhenPushed()
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        applyHidesBottomBarWhenPushed()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyHidesBottomBarWhenPushed()
    }

    /// iOS 15 回退路径：交给系统导航控制器按 hidesBottomBarWhenPushed 原生恢复底栏。
    private func applyHidesBottomBarWhenPushed() {
        var current: UIViewController = self
        while let parent = current.parent,
              !(parent is UINavigationController),
              !(parent is UITabBarController) {
            current = parent
        }
        guard current.parent is UINavigationController else { return }
        if !current.hidesBottomBarWhenPushed {
            current.hidesBottomBarWhenPushed = true
        }
    }
}
