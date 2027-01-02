import SwiftUI
import UIKit

/// 记录列表页的滚动偏移，供「详情返回」时恢复到原来的位置。
/// 进程内按 key 保存，不写磁盘；切换筛选时由调用方把对应 key 归零。
public final class MOMScrollOffsetMemory {
    public static let shared = MOMScrollOffsetMemory()

    private var storage: [String: CGFloat] = [:]

    private init() {}

    public func offset(for key: String) -> CGFloat {
        max(0, storage[key] ?? 0)
    }

    public func set(_ offset: CGFloat, for key: String) {
        guard offset.isFinite else { return }
        storage[key] = max(0, offset)
    }
}

/// 挂在 ScrollView 内容上的桥接器：
/// - 页面可见且用户滚动时，把当前偏移写入 MOMScrollOffsetMemory；
/// - 页面重新出现（例如从详情页返回）时，先读取已保存偏移并恢复到 ScrollView；
/// - 恢复期间暂停回写，避免 SwiftUI 重建时的瞬时 0 偏移覆盖真实位置。
public struct MOMScrollOffsetBridge: UIViewControllerRepresentable {
    public typealias UIViewControllerType = UIViewController

    private let currentOffset: () -> CGFloat
    private let onOffsetChange: (CGFloat) -> Void

    public init(
        currentOffset: @escaping () -> CGFloat,
        onOffsetChange: @escaping (CGFloat) -> Void
    ) {
        self.currentOffset = currentOffset
        self.onOffsetChange = onOffsetChange
    }

    public func makeUIViewController(context: Context) -> UIViewController {
        let controller = MOMScrollOffsetBridgeController()
        controller.currentOffset = currentOffset
        controller.onOffsetChange = onOffsetChange
        return controller
    }

    public func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        guard let controller = uiViewController as? MOMScrollOffsetBridgeController else { return }
        controller.currentOffset = currentOffset
        controller.onOffsetChange = onOffsetChange
    }
}

final class MOMScrollOffsetBridgeController: UIViewController {
    var currentOffset: (() -> CGFloat)?
    var onOffsetChange: ((CGFloat) -> Void)?

    private weak var scrollView: UIScrollView?
    private var offsetObservation: NSKeyValueObservation?
    private var isVisible = false
    private var restoreTarget: CGFloat?
    private var restoreAttempts = 0
    private var restoreWorkItem: DispatchWorkItem?
    private var lastReportedOffset: CGFloat = -1
    private var receivedAppearanceCallback = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        receivedAppearanceCallback = true
        isVisible = true
        attachScrollViewIfNeeded()
        beginRestoreIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        receivedAppearanceCallback = true
        isVisible = true
        attachScrollViewIfNeeded()
        beginRestoreIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if restoreTarget == nil {
            captureOffset()
        }
        isVisible = false
        cancelRestore()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 某些系统版本在父页面已出现后才插入 representable，不会补发 appearance 回调；
        // 这时以已上屏的窗口为准启动记录，避免滚动位置永远写不进去。
        if view.window != nil, !receivedAppearanceCallback {
            isVisible = true
            attachScrollViewIfNeeded()
            beginRestoreIfNeeded()
        }
        attachScrollViewIfNeeded()
        if isVisible, restoreTarget != nil, restoreWorkItem == nil {
            applyRestoreAttempt()
        }
    }

    deinit {
        offsetObservation?.invalidate()
        restoreWorkItem?.cancel()
    }

    // MARK: ScrollView 绑定

    private func attachScrollViewIfNeeded() {
        if let scrollView, scrollView.superview != nil { return }
        guard let found = findEnclosingScrollView() else { return }
        scrollView = found
        offsetObservation?.invalidate()
        offsetObservation = found.observe(\.contentOffset, options: [.new]) { [weak self] scroll, _ in
            self?.handleScrollOffsetChange(scroll)
        }
        lastReportedOffset = normalizedOffset(found)
    }

    private func findEnclosingScrollView() -> UIScrollView? {
        var candidate: UIView? = view
        while let current = candidate {
            if let scroll = current as? UIScrollView { return scroll }
            candidate = current.superview
        }
        return nil
    }

    private func normalizedOffset(_ scroll: UIScrollView) -> CGFloat {
        max(0, scroll.contentOffset.y + scroll.adjustedContentInset.top)
    }

    private func handleScrollOffsetChange(_ scroll: UIScrollView) {
        guard isVisible, restoreTarget == nil else { return }
        let value = normalizedOffset(scroll)
        guard abs(value - lastReportedOffset) > 0.5 else { return }
        lastReportedOffset = value
        onOffsetChange?(value)
    }

    private func captureOffset() {
        guard let scrollView else { return }
        let value = normalizedOffset(scrollView)
        lastReportedOffset = value
        onOffsetChange?(value)
    }

    // MARK: 恢复

    private func beginRestoreIfNeeded() {
        guard restoreTarget == nil else { return }
        let target = max(0, currentOffset?() ?? 0)
        guard target > 0.5 else { return }
        restoreTarget = target
        restoreAttempts = 0
        applyRestoreAttempt()
    }

    private func applyRestoreAttempt() {
        guard let target = restoreTarget, isVisible else { return }
        guard let scrollView = scrollView ?? findEnclosingScrollView() else {
            restoreAttempts += 1
            if restoreAttempts < 30 {
                scheduleRestoreAttempt()
            } else {
                abandonRestore()
            }
            return
        }
        self.scrollView = scrollView
        if offsetObservation == nil {
            attachScrollViewIfNeeded()
        }

        let current = normalizedOffset(scrollView)
        if abs(current - target) <= 1.5 {
            finishRestore(actual: current)
            return
        }
        guard restoreAttempts < 30 else {
            finishRestore(actual: current)
            return
        }

        restoreAttempts += 1
        let inset = scrollView.adjustedContentInset
        let rawTarget = target - inset.top
        let minY = -inset.top
        let maxY = max(minY, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        let clampedY = min(max(rawTarget, minY), maxY)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: clampedY), animated: false)
        scrollView.layoutIfNeeded()
        scheduleRestoreAttempt()
    }

    private func scheduleRestoreAttempt() {
        restoreWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.restoreWorkItem = nil
            self?.applyRestoreAttempt()
        }
        restoreWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: item)
    }

    private func finishRestore(actual: CGFloat) {
        restoreWorkItem?.cancel()
        restoreWorkItem = nil
        let target = restoreTarget
        restoreTarget = nil
        restoreAttempts = 0
        lastReportedOffset = actual
        if let target, abs(actual - target) > 0.5 {
            onOffsetChange?(actual)
        }
    }

    private func cancelRestore() {
        restoreWorkItem?.cancel()
        restoreWorkItem = nil
        restoreTarget = nil
        restoreAttempts = 0
    }

    /// 没找到底层 ScrollView 时停止重试，但保留记忆中保存的目标偏移，
    /// 不用 0 覆盖它，等下一次布局或重新进入时再尝试。
    private func abandonRestore() {
        restoreWorkItem?.cancel()
        restoreWorkItem = nil
        restoreTarget = nil
        restoreAttempts = 0
    }
}