import SwiftUI
import UIKit
import MOMDesign
import MOMFlash
import MOMGate
import MOMPeach

private struct SharedSubscriptionAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

// MARK: - 根容器：iPhone 系统 TabView / iPad 大屏侧边栏
/// 底栏不自绘：材质与收缩全部交给系统。
/// iPhone：
/// iOS 26+  → 系统 tab bar（原生 Liquid Glass）+ 下滚最小化
/// iOS 18–25 → 系统 tab bar（原生毛玻璃）
/// iOS 15–17 → 系统 tab bar（tabItem 旧 API）
/// iPad：
/// iPadOS 18+ → 系统 `.sidebarAdaptable`，大窗口侧边栏、窄窗口自动回退
/// iPadOS 15–17 → 固定侧边栏 + 同一组页面内容
/// 选中项图标与标题使用冷启动随机强调色（参考 0.6.0 的底栏着色行为），
/// 由 TabBarTintKeeper 强制写入 UITabBar.tintColor；不向内容区注入全局 tint。
struct RootShell: View {
    @State private var tab: BottomTab = .library
    @State private var sharedImportAlert: SharedSubscriptionAlert?
    @State private var handledSharedImportID: UUID?

    /// 主题唯一权威放在 View 里，UserDefaults 变化才能立刻重算。
    @AppStorage("mom.theme") private var themeRaw: String = ThemeMode.dark.rawValue
    @AppStorage("mom.dynamicBackgroundStyle") private var dynamicBackgroundStyleRaw: String = DynamicBackgroundStyle.flowingGradient.rawValue
    @StateObject private var appIconStore = AppIconSelectionStore.shared
    @StateObject private var sharedImportCenter = SharedSubscriptionImportCenter.shared
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var theme: ThemeMode {
        ThemeMode(rawValue: themeRaw) ?? .dark
    }

    private var effectiveScheme: ColorScheme {
        switch theme {
        case .dark: return .dark
        case .light: return .light
        case .system: return systemScheme
        }
    }

    /// iPadOS 18+ 的系统可适应侧边栏自行处理窄窗口；旧系统仅在 regular 宽度进入 Pad 壳层。
    private var usesPadShell: Bool {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return false }
        if #available(iOS 18.0, *) {
            return true
        }
        return horizontalSizeClass == .regular
    }

    var body: some View {
        let _ = StartupTrace.mark("RootShell.body 求值")
        Group {
            if usesPadShell {
                PadShell(selection: $tab)
            } else if #available(iOS 18.0, *) {
                ModernTabShell(selection: $tab)
            } else {
                LegacyTabShell(selection: $tab)
            }
        }
        .environment(\.colorScheme, effectiveScheme)
        .preferredColorScheme(theme.colorScheme)
        .background(MOMWindowBackdropInstaller(isDark: effectiveScheme == .dark, styleRaw: dynamicBackgroundStyleRaw))
        // 内容区不注入全局随机 tint：系统按钮、链接与文字沿用系统默认 tint / 语义前景。
        // 底栏选中项由 TabBarTintKeeper 单独强制系统 UITabBar.tintColor：冷启动红 / 绿二选一，
        // 切换标签、明暗模式与前后台切换后仍保持同一种冷启动色，不回落到默认蓝。
        // 隐私模式只在图片 / 视频画面组件内部做模糊遮罩；根视图不覆盖全屏遮罩、不阻止交互。
        .alert(item: $sharedImportAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("好"))
            )
        }
        .onAppear {
            StartupTrace.mark("RootShell.onAppear")
            // MOM-Cloud 默认开启：冷启动即预取快闪首批并预热首屏视频/缩略图。
            FlashPreloadCenter.shared.start()
            TabBarTintKeeper.shared.install()
            TabBarTintKeeper.shared.scheduleBurst()
            // 首次安装启动立即弹出系统本地网络权限框（不做自定义引导）。
            NetworkPermissionPrimer.primeIfNeeded {
                MOMGateAutoPass.shared.warmUpOnColdStart(reason: "联网权限就绪")
            }
            // 冷启动自动过门：有效凭据直接复用，不重复验证。
            MOMGateAutoPass.shared.warmUpOnColdStart(reason: "冷启动")
            // 桌面图标：默认深色；手动选择过则恢复手动选择；不随系统深浅模式变化。
            appIconStore.reconcileOnLaunch()
            handleSharedImportOutcomeIfNeeded()
        }
        .onChange(of: sharedImportCenter.outcome) { _ in
            handleSharedImportOutcomeIfNeeded()
        }
        .onChange(of: tab) { _ in
            // 切换标签时 SwiftUI 会刷新 TabView 的底栏项，立即按当前冷启动色补写 tintColor。
            TabBarTintKeeper.shared.scheduleBurst()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                TabBarTintKeeper.shared.scheduleBurst()
            }
        }
        .onChange(of: effectiveScheme) { _ in
            // 深浅模式切换后动态 UIColor 需要重新落到新创建的底栏上。
            TabBarTintKeeper.shared.scheduleBurst()
        }
        .onOpenURL { url in
            if SharedSubscriptionImportCenter.accepts(url) {
                _ = sharedImportCenter.accept(url)
                return
            }
            Peach115CredentialURLHandler.handle(url)
        }
    }

    private func handleSharedImportOutcomeIfNeeded() {
        guard let outcome = sharedImportCenter.outcome, outcome.id != handledSharedImportID else { return }
        handledSharedImportID = outcome.id
        tab = .subscriptions
        sharedImportAlert = SharedSubscriptionAlert(
            title: outcome.success ? "订阅已导入" : "导入失败",
            message: outcome.message
        )
    }
}

// MARK: - iPhone iOS 18+（Tab builder）

@available(iOS 18.0, *)
private struct ModernTabShell: View {
    @Binding var selection: BottomTab

    var body: some View {
        let _ = StartupTrace.mark("ModernTabShell.body 求值")
        TabView(selection: $selection) {
            Tab(BottomTab.library.title, systemImage: symbol(for: .library), value: BottomTab.library) {
                LibrarySection()
            }

            Tab(BottomTab.flash.title, systemImage: symbol(for: .flash), value: BottomTab.flash) {
                FlashSection()
                    .modifier(FlashChrome())
            }

            Tab(BottomTab.one.title, systemImage: symbol(for: .one), value: BottomTab.one) {
                DiscoverSection()
            }

            Tab(BottomTab.subscriptions.title, systemImage: symbol(for: .subscriptions), value: BottomTab.subscriptions) {
                SubscriptionSection()
            }

            Tab(BottomTab.settings.title, systemImage: symbol(for: .settings), value: BottomTab.settings) {
                TabPage(title: BottomTab.settings.title) { SettingsSection() }
            }
        }
        .modifier(TabBarMinimizeModifier())
    }

    private func symbol(for tab: BottomTab) -> String {
        selection == tab ? tab.selectedIcon : tab.icon
    }
}

// MARK: - iPhone/iPad 紧凑窗口 iOS 15–17（tabItem 旧 API）

private struct LegacyTabShell: View {
    @Binding var selection: BottomTab

    var body: some View {
        let _ = StartupTrace.mark("LegacyTabShell.body 求值")
        TabView(selection: $selection) {
            LibrarySection()
                .tabItem {
                    Label(BottomTab.library.title, systemImage: symbol(for: .library))
                }
                .tag(BottomTab.library)

            FlashSection()
                .modifier(FlashChrome())
                .tabItem {
                    Label(BottomTab.flash.title, systemImage: symbol(for: .flash))
                }
                .tag(BottomTab.flash)

            DiscoverSection()
                .tabItem {
                    Label(BottomTab.one.title, systemImage: symbol(for: .one))
                }
                .tag(BottomTab.one)

            SubscriptionSection()
                .tabItem {
                    Label(BottomTab.subscriptions.title, systemImage: symbol(for: .subscriptions))
                }
                .tag(BottomTab.subscriptions)

            TabPage(title: BottomTab.settings.title) { SettingsSection() }
                .tabItem {
                    Label(BottomTab.settings.title, systemImage: symbol(for: .settings))
                }
                .tag(BottomTab.settings)
        }
    }

    private func symbol(for tab: BottomTab) -> String {
        selection == tab ? tab.selectedIcon : tab.icon
    }
}

// MARK: - 原生下滚最小化（仅 iOS 26 提供该行为）

private struct TabBarMinimizeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}

// MARK: - 分页外壳（原生大标题 + 滚动收缩；iPhone 横屏 700，iPad 大屏 1040）

struct TabPage<Content: View>: View {
    let title: String
    let content: Content

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.momPadWideLayout) private var padWideLayout

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    private var maxContentWidth: CGFloat? {
        if padWideLayout && sizeClass == .regular {
            return 1040
        }
        return sizeClass == .regular ? 700 : nil
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack { page }
        } else {
            NavigationView { page }
        }
    }

    /// 动态背景放在 NavigationStack 根页面内、滚动容器的 background 中：
    /// 既不会放到导航栈外被不透明容器盖黑，也不会作为 ZStack 兄弟视图撑开根页、
    /// 吞掉导航栏安全区导致大标题与内容错位。缩放由 ZoomNavigation 的策略关闭系统 zoom 承担。
    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.lg) {
                content
            }
            .padding(.horizontal, Space.margin)
            .padding(.top, Space.sm)
            .padding(.bottom, Space.xxxl)
            .frame(maxWidth: maxContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .momScrollDismissKeyboard()
        .background {
            DynamicBackground().ignoresSafeArea()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .showsTabBar()
    }
}

// MARK: - 根窗口底板与画布基色对齐

/// iOS 18+ 的 zoom 转场会把前后页面放入独立的过渡容器，容器外/页面缩放后的留白默认取窗口黑底。
/// 这里把窗口、TabBarController 与 NavigationController 的底板统一刷成动态背景画布基色（深 #0F0E17 / 浅 #F8F7FC），
/// 与页面内 DynamicBackground 的基色一致，转场期间不再出现黑边。
private struct MOMWindowBackdropInstaller: UIViewControllerRepresentable {
    let isDark: Bool
    let styleRaw: String

    func makeUIViewController(context: Context) -> InstallerController {
        InstallerController()
    }

    func updateUIViewController(_ uiViewController: InstallerController, context: Context) {
        uiViewController.apply(isDark: isDark, styleRaw: styleRaw)
    }

    final class InstallerController: UIViewController {
        private var isDark = true
        private var styleRaw = DynamicBackgroundStyle.flowingGradient.rawValue
        private var lastAppliedDark: Bool?
        private var lastAppliedStyleRaw: String?
        private var backdropHost: UIHostingController<AnyView>?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            DispatchQueue.main.async { [weak self] in
                self?.paint(force: true)
            }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            DispatchQueue.main.async { [weak self] in
                self?.paint(force: true)
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            paint(force: true)
        }

        func apply(isDark: Bool, styleRaw: String) {
            guard self.isDark != isDark || self.styleRaw != styleRaw || lastAppliedDark != isDark || lastAppliedStyleRaw != styleRaw else { return }
            self.isDark = isDark
            self.styleRaw = styleRaw
            paint(force: true)
        }

        private func paint(force: Bool) {
            guard force || lastAppliedDark != isDark || lastAppliedStyleRaw != styleRaw else { return }
            lastAppliedDark = isDark
            lastAppliedStyleRaw = styleRaw
            let style = DynamicBackgroundStyle(rawValue: styleRaw) ?? .flowingGradient
            let hex: Int
            switch style {
            case .flowingGradient: hex = isDark ? 0x0F0E17 : 0xF8F7FC
            case .iridescence: hex = isDark ? 0x1B1038 : 0xF8F4FF
            case .northernLights: hex = isDark ? 0x040712 : 0xEFF8FF
            }
            let color = UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: 1
            )
            let apply: () -> Void = { [weak self] in
                guard let self else { return }
                let sceneWindows = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .flatMap(\.windows)
                let target = self.view.window ?? sceneWindows.first(where: { $0.isKeyWindow }) ?? sceneWindows.first
                guard let target else { return }
                // 窗口最底层铺一份同风格静态动态背景：iOS 原生 zoom 会把来源页缩成圆角卡片，
                // 卡片四周露出的窗口与导航容器不再是黑底，而是与页面同一张动态背景。
                self.installBackdrop(in: target, style: style, isDark: self.isDark, fallbackColor: color)
                target.backgroundColor = color
                target.rootViewController?.view.backgroundColor = .clear
                target.rootViewController?.view.isOpaque = false
                if let root = target.rootViewController {
                    Self.paintControllers(root, color: color)
                }
            }
            if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
        }

        /// 把同风格 DynamicBackground 作为窗口 index 0 的底层视图插入，位于 SwiftUI 根宿主视图之下。
        /// 这一层只负责 zoom 缩放/圆角时露出的窗口底板，和页面内背景一样常驻动画。
        private func installBackdrop(in window: UIWindow, style: DynamicBackgroundStyle, isDark: Bool, fallbackColor: UIColor) {
            let root = AnyView(
                DynamicBackground(styleOverride: style)
                    .environment(\.colorScheme, isDark ? .dark : .light)
                    .ignoresSafeArea()
            )
            let host: UIHostingController<AnyView>
            if let existing = backdropHost {
                host = existing
                host.rootView = root
            } else {
                host = UIHostingController(rootView: root)
                host.view.backgroundColor = .clear
                host.view.isOpaque = false
                host.view.isUserInteractionEnabled = false
                host.view.accessibilityElementsHidden = true
                host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                backdropHost = host
            }
            if host.view.superview !== window {
                host.view.removeFromSuperview()
                window.insertSubview(host.view, at: 0)
            } else {
                window.sendSubviewToBack(host.view)
            }
            host.view.frame = window.bounds
            host.view.backgroundColor = .clear
            host.view.isOpaque = false
            host.view.layer.zPosition = -1
        }

        private static func paintControllers(_ controller: UIViewController, color: UIColor) {
            if controller is UITabBarController || controller is UINavigationController {
                // Tab / 导航容器必须保持透明：zoom 缩放与圆角露出的是窗口最底层的
                // 动态背景底板；任何不透明纯色底板都会在返回时形成黑边或色块边。
                controller.view.backgroundColor = .clear
                controller.view.isOpaque = false
            }
            for child in controller.children {
                paintControllers(child, color: color)
            }
        }
    }
}
