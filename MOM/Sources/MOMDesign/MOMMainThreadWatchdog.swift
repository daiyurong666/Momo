import Foundation

/// 主线程卡死监控：主线程每 0.5s 打一次点；后台看门狗发现超过 2.5s 没打点就写 app.log。
/// 只做观测，不参与业务同步，本身不持有任何业务锁，避免影响主线程。
public enum MOMMainThreadWatchdog {
    private static let lock = NSLock()
    private static var lastPing = Date()
    private static var started = false
    private static var hangReported = false
    private static var hangStartedAt: Date?
    private static var lastHangLogAt = Date.distantPast
    private static var pinger: DispatchSourceTimer?
    private static var monitor: DispatchSourceTimer?

    public static func start() {
        lock.lock()
        if started { lock.unlock(); return }
        started = true
        lastPing = Date()
        lock.unlock()

        let pingSource = DispatchSource.makeTimerSource(queue: .main)
        pingSource.schedule(deadline: .now(), repeating: .milliseconds(500), leeway: .milliseconds(80))
        pingSource.setEventHandler {
            lock.lock()
            lastPing = Date()
            lock.unlock()
        }
        pingSource.resume()
        pinger = pingSource

        let queue = DispatchQueue(label: "com.hzs.mom.main-thread-watchdog", qos: .utility)
        let monitorSource = DispatchSource.makeTimerSource(queue: queue)
        monitorSource.schedule(deadline: .now() + 2.0, repeating: 1.0, leeway: .milliseconds(100))
        monitorSource.setEventHandler {
            let now = Date()
            lock.lock()
            let gap = now.timeIntervalSince(lastPing)
            var event: (kind: Int, gap: Double, total: Double) = (0, gap, 0)
            if gap > 2.5 {
                if !hangReported {
                    hangReported = true
                    hangStartedAt = now
                    lastHangLogAt = now
                    event = (1, gap, gap)
                } else if now.timeIntervalSince(lastHangLogAt) >= 3.0 {
                    lastHangLogAt = now
                    event = (2, gap, hangStartedAt.map { now.timeIntervalSince($0) } ?? gap)
                }
            } else if hangReported {
                let total = hangStartedAt.map { now.timeIntervalSince($0) } ?? 0
                hangReported = false
                hangStartedAt = nil
                event = (3, gap, total)
            }
            lock.unlock()
            switch event.kind {
            case 1: MOMRuntimeLog.log("[主线程看门狗] 主线程无响应，采样间隔 \(String(format: "%.1f", event.gap))s，界面已无法操作")
            case 2: MOMRuntimeLog.log("[主线程看门狗] 主线程仍无响应，已连续阻塞 \(Int(event.total))s")
            case 3: MOMRuntimeLog.log("[主线程看门狗] 主线程恢复响应，本次卡死约 \(Int(event.total))s")
            default: break
            }
        }
        monitorSource.resume()
        monitor = monitorSource
    }
}
