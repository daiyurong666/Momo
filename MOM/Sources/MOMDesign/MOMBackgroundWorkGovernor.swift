import Foundation

/// 全 App 共享的重任务占位闸门：扫描/入库/刮削期间暂停后台隐藏 WebView 自动过门与动态背景动画，
/// 避免 115 扫描叠加多张隐藏 WKWebView、高帧率 MeshGradient 和液态玻璃重排，把主线程拖死。
public final class MOMBackgroundWorkGovernor: @unchecked Sendable {
    public static let shared = MOMBackgroundWorkGovernor()
    /// 刮削重任务内部的 Cloudflare 过门需要放行隐藏浏览器；仅在 fetchOne 的 task-local 作用域内置 true，
    /// 其它后台 WebView 仍遵守 isHeavyWorkActive 暂停规则，避免扫描/刮削叠加大量 WKWebView。
    @TaskLocal public static var allowsHeavyWorkBrowserSession = false
    /// 占用状态变化通知（userInfo["active"] = Bool）。统一在主线程投递，UI/过门模块可直接响应。
    public static let didChangeNotification = Notification.Name("com.hzs.mom.backgroundWorkDidChange")

    private let lock = NSLock()
    private var activeCount = 0

    private init() {}

    public var isHeavyWorkActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeCount > 0
    }

    public func beginHeavyWork(_ reason: String = "") {
        lock.lock()
        activeCount += 1
        let first = activeCount == 1
        lock.unlock()
        if first { post(active: true, reason: reason) }
    }

    public func endHeavyWork(_ reason: String = "") {
        lock.lock()
        activeCount = max(0, activeCount - 1)
        let finished = activeCount == 0
        lock.unlock()
        if finished { post(active: false, reason: reason) }
    }

    @discardableResult
    public func withHeavyWork<T>(_ reason: String = "", _ body: () throws -> T) rethrows -> T {
        beginHeavyWork(reason)
        defer { endHeavyWork(reason) }
        return try body()
    }

    private func post(active: Bool, reason: String) {
        let notify = {
            NotificationCenter.default.post(
                name: Self.didChangeNotification,
                object: self,
                userInfo: ["active": active, "reason": reason]
            )
        }
        if Thread.isMainThread { notify() } else { DispatchQueue.main.async(execute: notify) }
    }
}