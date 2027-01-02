import Foundation
import SwiftUI
import UIKit

// MARK: - 全局导航/缩放转场活动闸门
/// 系统 zoom 转场期间会同时显示源页面与目标页面。
/// 如果此时后台仍有多份 30fps MeshGradient / 60fps Hero 浮层持续刷新，会与系统转场的帧预算直接争抢，
/// 表现为 zoom 动画掉帧、卡顿。
///
/// 本闸门由挂载在 zoom 目标页面上的零尺寸探针（`MOMNavigationTransitionProbe`）驱动：
/// - push：目标 `viewWillAppear` 开启，`viewDidAppear` 结束；
/// - pop：目标 `viewWillDisappear` 开启，`viewDidDisappear` 结束；
/// - 交互式返回被取消：`viewDidAppear` 重新出现时结束；
/// - 另设兜底超时，避免异常情况下状态悬挂。
/// 动态背景与媒体库 Hero 动画监听通知后在转场期间暂停刷新，转场完成自动恢复。
public final class MOMTransitionActivity: @unchecked Sendable {
    public static let shared = MOMTransitionActivity()
    public static let didChangeNotification = Notification.Name("com.hzs.mom.transitionActivityDidChange")

    private let lock = NSLock()
    private var tokens: [UInt64: DispatchWorkItem] = [:]
    private var nextToken: UInt64 = 0
    private let timeout: TimeInterval = 4.0

    private init() {}

    public var isTransitioning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !tokens.isEmpty
    }

    /// 登记一次转场占用，返回 token；调用方必须在转场结束时 `end(token)`。
    @discardableResult
    public func begin() -> UInt64 {
        lock.lock()
        nextToken &+= 1
        let token = nextToken
        let work = DispatchWorkItem { [weak self] in self?.end(token) }
        tokens[token] = work
        let becameActive = tokens.count == 1
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
        if becameActive { post(active: true) }
        return token
    }

    public func end(_ token: UInt64) {
        lock.lock()
        guard tokens.removeValue(forKey: token) != nil else {
            lock.unlock()
            return
        }
        let becameIdle = tokens.isEmpty
        lock.unlock()
        if becameIdle { post(active: false) }
    }

    private func post(active: Bool) {
        // 异步投递，避免在 UIKit/SwiftUI 正在更新视图树时同步修改其他页面的 @State。
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: Self.didChangeNotification,
                object: self,
                userInfo: ["active": active]
            )
        }
    }
}

// MARK: - 零尺寸转场生命周期探针
/// 只附着在 zoom 目标页面背景上观察 UIViewController 生命周期，不参与布局、不修改导航栈、
/// 不接管系统手势；交互式返回完全交还系统原生 `interactivePopGestureRecognizer`。
public struct MOMNavigationTransitionProbe: UIViewControllerRepresentable {
    public init() {}

    public func makeUIViewController(context: Context) -> ProbeController {
        ProbeController()
    }

    public func updateUIViewController(_ uiViewController: ProbeController, context: Context) {}

    public final class ProbeController: UIViewController {
        private var token: UInt64?

        public override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        public override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            begin()
        }

        public override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            finish()
        }

        public override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            begin()
        }

        public override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            finish()
        }

        private func begin() {
            guard token == nil else { return }
            token = MOMTransitionActivity.shared.begin()
        }

        private func finish() {
            guard let token else { return }
            self.token = nil
            MOMTransitionActivity.shared.end(token)
        }
    }
}