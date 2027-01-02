import SwiftUI
import UIKit
import MOMCloud
import MOMDesign
import MOMGoSpeed
import MOMPeach
import MOMJav
import MOMHub
import MOMBox
import MOMSecurity
import ImmortalizerJailed

/// 启动阶段探针：仅在首次到达关键节点时写一行 app.log，用于定位 iOS 模拟器冷启动卡点。
enum StartupTrace {
    private static let lock = NSLock()
    private static var seen = Set<String>()

    static func mark(_ name: String) {
        lock.lock()
        let first = seen.insert(name).inserted
        lock.unlock()
        guard first else { return }
        MOMRuntimeLog.log("[启动阶段] \(name)")
    }
}

/// UIKit + UIScene 生命周期入口：
/// 使用自定义 SceneDelegate 直接接管 `scene(_:openURLContexts:)`，
/// 确保系统文件管理器“分享 / 用其他应用打开”的订阅文件一定能送达导入中心。
@main
final class MOMAppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        IMStart()
        MOMRuntimeGuard.shared.start()
        Diagnostics.log("[启动阶段] MOMApp.init 开始")
        // 底栏冷启动随机色必须先于任何 UITabBar 创建写入：只设置 tintColor，保留系统 Liquid Glass 材质。
        TabBarTintKeeper.shared.install()
        // 上下栏透明化必须在任何 UINavigationController / UITabBarController 创建前生效
        BarAppearance.configure()
        Diagnostics.install()
        // GoSpeed 统一下载目录：初始化 Documents/Downloads 并迁移旧 Downloads 目录。
        GoSpeedDownloadCenter.prepareStorage()
        Diagnostics.log("[启动阶段] GoSpeed 下载目录=\(GoSpeedDownloadCenter.downloadsDirectory().path)")
        // 覆盖安装首次启动：按构建号 + 源码哈希清理旧派生缓存，保留订阅、偏好与 Keychain。
        let didCleanupCaches = MOMCacheUpgradeCoordinator.prepareIfNeeded()
        Diagnostics.log("[启动阶段] TabBarTintKeeper + BarAppearance + Diagnostics 完成；缓存命名空间=\(MOMCacheNamespace.token) 升级清理=\(didCleanupCaches ? "yes" : "no")")
        SystemShareMonitor.install()
        Diagnostics.log("[启动阶段] SystemShareMonitor 完成")
        MOMMainThreadWatchdog.start()
        Diagnostics.log("[启动阶段] MOMApp.init 结束（看门狗已启动）")

        // 启动即注册 BOX 外部导入桥，保证从系统文件管理器分享进来时也能按内容自动识别 BOX。
        Task { @MainActor in
            HubExternalImportRegistry.shared.importer = BOXSubscriptionBridge.shared
            await MOMRemoteConfigStore.shared.refreshIfNeeded()
        }

        if let url = launchOptions?[.url] as? URL {
            Self.routeIncoming(url)
        }

        // 冷启动后后台静默下载 JavRanking 全站搜索索引，并持久化到版本化缓存目录。
        Task.detached(priority: .utility) {
            await JavRankingSearchStore.shared.prefetch()
        }
        return true
    }

    func application(_ application: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any]) -> Bool {
        Self.routeIncoming(url)
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = MOMSceneDelegate.self
        return configuration
    }

    static func routeIncoming(_ url: URL) {
        let accepted = SharedSubscriptionImportCenter.accepts(url)
        MOMRuntimeLog.log("[分享导入] 收到外部打开 url=\(url.absoluteString) ext=\(url.pathExtension) accepts=\(accepted)")
        if accepted {
            Task { @MainActor in
                _ = SharedSubscriptionImportCenter.shared.accept(url)
            }
            return
        }
        if url.pathExtension.lowercased() == "peachck" {
            Peach115CredentialURLHandler.handle(url)
        }
    }
}

/// 自定义场景代理：创建 SwiftUI 根界面并接收系统文件打开回调。
final class MOMSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        StartupTrace.mark("MOMSceneDelegate.willConnectTo")
        let hosting = UIHostingController(rootView: MOMIntegrityGate { RootShell() })
        hosting.view.backgroundColor = .clear
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = hosting
        self.window = window
        window.makeKeyAndVisible()
        for context in connectionOptions.urlContexts {
            MOMAppDelegate.routeIncoming(context.url)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for context in URLContexts {
            MOMAppDelegate.routeIncoming(context.url)
        }
    }
}