import Foundation
#if canImport(UIKit) && !SCRAPE_SIM
import UIKit
#endif

/// 刮削活跃时钟：只累计 App 处于活跃前台的时间，切后台/被系统挂起的时间不计入软/硬预算。
///
/// 真机日志里 20 条“30 秒硬预算”在 17:49:57 同时打出、elapsed 为 53.7–71.3 秒，根因是
/// 17:49:07 切后台后 iOS 暂停了进程与 Task 计时器，50 秒后回前台所有挂起的 sleep 同时到期。
/// 预算改为按本时钟的活跃秒数轮询判断，回前台后只扣真实前台消耗的预算，不再瞬间整批超时。
final class PeachScrapeActiveClock: @unchecked Sendable {
    static let shared = PeachScrapeActiveClock()

    private let lock = NSLock()
    private var accumulated: TimeInterval = 0
    private var resumedAt: Date?
    private var observers: [NSObjectProtocol] = []
#if SCRAPE_SIM
    private var simNow: Date?
#endif

    private init() {
        resumedAt = Date()
        installLifecycleObservers()
    }

    private func installLifecycleObservers() {
#if canImport(UIKit) && !SCRAPE_SIM
        let center = NotificationCenter.default
        let pauseNames: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification
        ]
        let resumeNames: [Notification.Name] = [
            UIApplication.willEnterForegroundNotification,
            UIApplication.didBecomeActiveNotification
        ]
        for name in pauseNames {
            let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.pause()
            }
            observers.append(token)
        }
        for name in resumeNames {
            let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.resume()
            }
            observers.append(token)
        }
#endif
    }

    private func nowLocked() -> Date {
#if SCRAPE_SIM
        if let simNow { return simNow }
#endif
        return Date()
    }

    private func currentLocked() -> TimeInterval {
        let now = nowLocked()
        var total = accumulated
        if let resumedAt {
            total += max(0, now.timeIntervalSince(resumedAt))
        }
        return total
    }

    private func pauseLocked() {
        let now = nowLocked()
        if let resumedAt {
            accumulated += max(0, now.timeIntervalSince(resumedAt))
            self.resumedAt = nil
        }
    }

    private func resumeLocked() {
        if resumedAt == nil {
            resumedAt = nowLocked()
        }
    }

    func pause() {
        lock.lock()
        defer { lock.unlock() }
        pauseLocked()
    }

    func resume() {
        lock.lock()
        defer { lock.unlock() }
        resumeLocked()
    }

    /// 当前累计活跃秒数，用于给单次刮削记录基线。
    func now() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return currentLocked()
    }

    /// 自 baseline 起的活跃秒数；切后台期间保持不变，回前台后继续累计。
    func activeSeconds(since baseline: TimeInterval) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return max(0, currentLocked() - baseline)
    }

#if SCRAPE_SIM
    /// 模拟器用虚拟时钟验证“后台停留 50 秒不消耗活跃预算”。
    func simReset(at date: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        simNow = date
        accumulated = 0
        resumedAt = date
    }

    func simAdvance(seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        let base = simNow ?? nowLocked()
        simNow = base.addingTimeInterval(max(0, seconds))
    }

    func simPause() {
        lock.lock()
        defer { lock.unlock() }
        pauseLocked()
    }

    func simResume() {
        lock.lock()
        defer { lock.unlock() }
        resumeLocked()
    }

    func simClear() {
        lock.lock()
        defer { lock.unlock() }
        simNow = nil
        accumulated = 0
        resumedAt = Date()
    }
#endif
}