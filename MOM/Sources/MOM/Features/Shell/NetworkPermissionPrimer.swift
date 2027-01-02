import Foundation
import Network

/// 首启本地网络权限弹窗：首次安装启动后立即触发一次系统“查找本地网络中的设备”授权。
/// 不展示任何自定义弹窗或引导页，只让系统在首启时立即弹出联网授权；
/// 授权结果由系统记忆，后续启动不再重复触发。
/// 授权状态稳定（`.ready`）或兜底超时后回调 `onReady`，供冷启动自动过门使用。
enum NetworkPermissionPrimer {
    private static let promptedKey = "mom.network.permissionPrompted.v1"
    private static let bonjourType = "_mom._tcp"

    private static var browser: NWBrowser?
    private static var cleanupWork: DispatchWorkItem?
    private static var fallbackWork: DispatchWorkItem?
    private static var pendingReadyCallbacks: [() -> Void] = []
    private static var didFireReady = false

    static func primeIfNeeded(onReady: (() -> Void)? = nil) {
        if let onReady {
            if didFireReady || UserDefaults.standard.bool(forKey: promptedKey) {
                DispatchQueue.main.async {
                    onReady()
                }
            } else {
                pendingReadyCallbacks.append(onReady)
            }
        }

        guard !UserDefaults.standard.bool(forKey: promptedKey) else {
            fireReadyIfNeeded()
            return
        }
        guard browser == nil else { return }

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        let probe = NWBrowser(
            for: .bonjour(type: bonjourType, domain: nil),
            using: parameters
        )
        probe.stateUpdateHandler = { state in
            switch state {
            case .ready:
                fireReadyIfNeeded()
            case .failed:
                fireReadyIfNeeded()
                cleanup()
            default:
                break
            }
        }
        probe.browseResultsChangedHandler = { _, _ in }
        probe.start(queue: .main)

        browser = probe
        UserDefaults.standard.set(true, forKey: promptedKey)

        // 用户可能停留在系统弹窗上：最多等 3 秒后兜底回调，保证不会阻塞自动过门。
        let fallback = DispatchWorkItem { fireReadyIfNeeded() }
        fallbackWork = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: fallback)

        // 保持浏览 30 秒，覆盖用户在系统弹窗上停留的时间；之后释放浏览器资源。
        let work = DispatchWorkItem { cleanup() }
        cleanupWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    private static func fireReadyIfNeeded() {
        guard !didFireReady else { return }
        didFireReady = true
        fallbackWork?.cancel()
        fallbackWork = nil
        let callbacks = pendingReadyCallbacks
        pendingReadyCallbacks.removeAll()
        guard !callbacks.isEmpty else { return }
        DispatchQueue.main.async {
            callbacks.forEach { $0() }
        }
    }

    private static func cleanup() {
        cleanupWork?.cancel()
        cleanupWork = nil
        fallbackWork?.cancel()
        fallbackWork = nil
        browser?.cancel()
        browser = nil
    }
}
