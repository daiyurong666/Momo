import SwiftUI
import UIKit

/// iOS 18+ 系统原生 zoom 缩放转场（`matchedTransitionSource` + `navigationTransition(.zoom)`）。
///
/// 约束：SDK 的 `MatchedTransitionSourceConfiguration.clipShape` 只接受
/// `RoundedRectangle`，传入 `Capsule` 或任意 Shape 都会编译失败。
/// - 列表卡片 / 设置条目：统一声明 `22pt`（`Radius.card`）continuous 圆角矩形；
/// - Hero 海报卡：统一声明 `18pt` continuous 圆角矩形；
/// - 胶囊入口：用 `height / 2` 的 continuous 圆角矩形表达，视觉与 Capsule 一致；
/// 系统据此在转场的每一帧按源圆角裁剪，返回时不再出现方形快照残留。
public enum ZoomCorner {
    public static let card: CGFloat = 22
    public static let hero: CGFloat = 18
}

/// 系统 zoom 转场策略开关。
/// iOS 18–26 原生 zoom 转场本来就会把来源页缩小为圆角卡片、目标页从源视图放大；
/// 黑边不是缩放本身，而是圆角/缩放后露出的窗口与导航容器是黑底。
/// 因此恢复原生 zoom，由窗口级动态背景底板 + 目标页转场宿主背景兜住露出的区域。
public enum MOMZoomTransitionPolicy {
    public static let isEnabled = true
}

public extension View {
    /// 列表 / 海报卡 / 设置条目作为 zoom 源。
    /// 只传 `RoundedRectangle(style: .continuous)`，角半径默认 22pt。
    @ViewBuilder
    func momZoomSource(
        id: String,
        in namespace: Namespace.ID,
        cornerRadius: CGFloat = ZoomCorner.card
    ) -> some View {
        if #available(iOS 18.0, *), MOMZoomTransitionPolicy.isEnabled {
            let radius = max(0, cornerRadius)
            self.matchedTransitionSource(id: id, in: namespace) { source in
                source.clipShape(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                )
            }
        } else {
            self
        }
    }

    /// 胶囊 / 圆形入口作为 zoom 源：rounded rect 圆角固定为 height / 2。
    @ViewBuilder
    func momZoomCapsuleSource(
        id: String,
        in namespace: Namespace.ID,
        height: CGFloat = 44
    ) -> some View {
        if #available(iOS 18.0, *), MOMZoomTransitionPolicy.isEnabled {
            let radius = max(0, height / 2)
            self.matchedTransitionSource(id: id, in: namespace) { source in
                source.clipShape(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                )
            }
        } else {
            self
        }
    }

    /// 详情页作为 zoom 目的地。
    /// 背景附零尺寸生命周期探针，在 push / pop 转场期间让全局动态背景与 Hero 浮层暂停刷新，
    /// 把帧预算让给系统 zoom 动画；转场结束后自动恢复。
    @ViewBuilder
    func momZoomDestination(
        id: String,
        in namespace: Namespace.ID
    ) -> some View {
        if #available(iOS 18.0, *) {
            if MOMZoomTransitionPolicy.isEnabled {
                self
                    // 先给转场宿主铺动态背景，再挂 zoom：
                    // 系统对目标页做圆角缩放时，快照里不会露出默认黑底。
                    .background(DynamicBackground().ignoresSafeArea())
                    .navigationTransition(.zoom(sourceID: id, in: namespace))
                    .background(
                        MOMNavigationTransitionProbe()
                            .frame(width: 0, height: 0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    )
            } else {
                self.background(
                    MOMNavigationTransitionProbe()
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                )
            }
        } else {
            self
        }
    }

    /// 把全屏二级页放进当前 NavigationStack：iOS 16+ 原生 push，iOS 15 回退 fullScreenCover。
    /// iOS 18+ 配合 `momZoomSource` / `momZoomDestination` 即自动获得系统 zoom 转场，
    /// 下滑退出或关闭按钮只需 `dismiss()`，系统会执行原生 zoom pop。
    @ViewBuilder
    func momZoomNavigation<Destination: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        if #available(iOS 16.0, *) {
            self.navigationDestination(isPresented: isPresented, destination: destination)
        } else {
            self.fullScreenCover(isPresented: isPresented, content: destination)
        }
    }

    /// 以可选项驱动的全屏 push：iOS 16+ 桥接 isPresented 推入，返回时自动把 item 置空；iOS 15 回退全屏。
    @ViewBuilder
    func momZoomNavigation<Item: Identifiable, Destination: View>(
        item: Binding<Item?>,
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        if #available(iOS 16.0, *) {
            let presented = Binding<Bool>(
                get: { item.wrappedValue != nil },
                set: { isPresented in
                    if !isPresented, item.wrappedValue != nil {
                        item.wrappedValue = nil
                    }
                }
            )
            self.navigationDestination(isPresented: presented) {
                if let value = item.wrappedValue {
                    destination(value)
                }
            }
        } else {
            self.fullScreenCover(item: item, content: destination)
        }
    }

    /// 全屏 push 页隐藏系统导航栏与底栏，保留系统原生左缘返回手势与 zoom pop。
    ///
    /// 底栏必须走 UIKit 原生路径兜底：根页面显式声明 `.showsTabBar()` 后，
    /// iOS 26 的 TabView 在 `navigationDestination(isPresented:)` / zoom push 场景下
    /// 仅靠 SwiftUI `toolbarVisibility(.hidden, for: .tabBar)` 会把系统底栏重新带回屏幕。
    /// 这里给全屏页的宿主控制器写入 `hidesBottomBarWhenPushed = true`，在 iOS 18+ 直接调用
    /// `UITabBarController.setTabBarHidden(true, animated: false)`，并 KVO 守住页面存活期间的
    /// 底栏隐藏状态；页面退出时只恢复“进入前”的状态，避免把根页面底栏永久留在隐藏态。
    /// 该兜底只挂播放器 / 图片查看器等全屏页，普通详情页仍保持单一 SwiftUI 驱动，避免返回闪烁。
    @ViewBuilder
    func momZoomFullScreenChrome() -> some View {
        if #available(iOS 16.0, *) {
            self
                .toolbar(.hidden, for: .navigationBar)
                .hidesTabBar()
                .background(
                    FullScreenTabBarHostConfigurator()
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                )
        } else {
            self
                .navigationBarHidden(true)
                .hidesTabBar()
        }
    }
}

// MARK: - 全屏页系统底栏兜底隐藏

/// 挂在全屏播放器 / 图片查看器的背景上：
/// 1. 找到导航栈直接承载的宿主 UIViewController，写入原生 `hidesBottomBarWhenPushed`；
/// 2. iOS 18+ 再直接调用 `UITabBarController.setTabBarHidden(true, animated: false)`，
///    覆盖 SwiftUI TabView 在 zoom push 中不执行 `toolbarVisibility(.hidden, for: .tabBar)` 的情况；
/// 3. 页面存活期间监听底栏 hidden 状态，SwiftUI 若再次把它写回可见会立即重新隐藏；
/// 4. 页面退出时仅恢复“进入前”的底栏状态，根页面由 `.showsTabBar()` 接管。
private struct FullScreenTabBarHostConfigurator: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> FullScreenTabBarHostController {
        FullScreenTabBarHostController()
    }

    func updateUIViewController(_ uiViewController: FullScreenTabBarHostController, context: Context) {
        uiViewController.applyFullScreenVisibility()
    }

    static func dismantleUIViewController(_ uiViewController: FullScreenTabBarHostController, coordinator: ()) {
        uiViewController.teardownFullScreenVisibility()
    }
}

private final class FullScreenTabBarHostController: UIViewController {
    private var capturedTabBarHidden: Bool?
    private var didForceTabBarHidden = false
    private weak var hiddenTabBarController: UITabBarController?
    private var tabBarObservation: NSKeyValueObservation?
    private var isFullScreenActive = false

    init() {
        super.init(nibName: nil, bundle: nil)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func willMove(toParent parent: UIViewController?) {
        super.willMove(toParent: parent)
        markHostingController()
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        markHostingController()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isFullScreenActive = true
        markHostingController()
        applyFullScreenVisibility()
        installTabBarObservationIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isFullScreenActive = true
        markHostingController()
        applyFullScreenVisibility()
        installTabBarObservationIfNeeded()
        // 转场结束后 SwiftUI 可能再刷新一次工具栏可见性，补一帧确保底栏处于隐藏态。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isFullScreenActive,
                  self.viewIfLoaded?.window != nil,
                  !self.isMovingFromParent, !self.isBeingDismissed else { return }
            self.applyFullScreenVisibility()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let navigationDismissing = navigationController?.isBeingDismissed ?? false
        let leavingStack = isMovingFromParent || isBeingDismissed || navigationDismissing
        if leavingStack {
            teardownFullScreenVisibility()
        }
    }

    /// 只设置导航栈直接承载的宿主控制器，让 UINavigationController 原生管理底栏的推入 / 返回。
    private func markHostingController() {
        var current: UIViewController = self
        while let parent = current.parent {
            if parent is UINavigationController {
                if !current.hidesBottomBarWhenPushed {
                    current.hidesBottomBarWhenPushed = true
                }
                return
            }
            if parent is UITabBarController { return }
            current = parent
        }
        if current.navigationController != nil, !current.hidesBottomBarWhenPushed {
            current.hidesBottomBarWhenPushed = true
        }
    }

    func applyFullScreenVisibility() {
        guard isFullScreenActive else { return }
        markHostingController()
        guard let tab = tabBarController ?? hiddenTabBarController else { return }
        if #available(iOS 18.0, *) {
            if capturedTabBarHidden == nil {
                capturedTabBarHidden = tab.isTabBarHidden
            }
            if !tab.isTabBarHidden {
                hiddenTabBarController = tab
                tab.setTabBarHidden(true, animated: false)
                didForceTabBarHidden = true
            }
        } else {
            if capturedTabBarHidden == nil {
                capturedTabBarHidden = !tab.tabBar.isHidden
            }
            if !tab.tabBar.isHidden {
                hiddenTabBarController = tab
                tab.tabBar.isHidden = true
                didForceTabBarHidden = true
            }
        }
    }

    private func installTabBarObservationIfNeeded() {
        guard tabBarObservation == nil,
              let tab = tabBarController ?? hiddenTabBarController else { return }
        if #available(iOS 18.0, *) {
            tabBarObservation = tab.observe(\.isTabBarHidden, options: [.new]) { [weak self, weak tab] _, change in
                guard let self, let tab, change.newValue == false else { return }
                DispatchQueue.main.async { [weak self, weak tab] in
                    guard let self, let tab, self.isFullScreenActive, !tab.isTabBarHidden else { return }
                    self.hiddenTabBarController = tab
                    tab.setTabBarHidden(true, animated: false)
                    self.didForceTabBarHidden = true
                }
            }
        } else {
            tabBarObservation = tab.tabBar.observe(\.isHidden, options: [.new]) { [weak self, weak tab] _, change in
                guard let self, let tab, change.newValue == false else { return }
                DispatchQueue.main.async { [weak self, weak tab] in
                    guard let self, let tab, self.isFullScreenActive, !tab.tabBar.isHidden else { return }
                    self.hiddenTabBarController = tab
                    tab.tabBar.isHidden = true
                    self.didForceTabBarHidden = true
                }
            }
        }
    }

    func teardownFullScreenVisibility() {
        isFullScreenActive = false
        tabBarObservation?.invalidate()
        tabBarObservation = nil
        restoreTabBarVisibility()
    }

    private func restoreTabBarVisibility() {
        guard let previous = capturedTabBarHidden else { return }
        if didForceTabBarHidden, let tab = hiddenTabBarController ?? tabBarController {
            if #available(iOS 18.0, *) {
                tab.setTabBarHidden(previous, animated: false)
            } else {
                tab.tabBar.isHidden = previous
            }
        }
        capturedTabBarHidden = nil
        didForceTabBarHidden = false
        hiddenTabBarController = nil
    }
}