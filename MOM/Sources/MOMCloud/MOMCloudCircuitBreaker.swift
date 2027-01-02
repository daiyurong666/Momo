import Foundation

/// 云端功能熔断器：按模块/域名记录失败，短时间内直接走本机路径，
/// 避免每次请求都先等一次云端超时再回退。
public enum MOMCloudCircuitBreaker {
    private struct State {
        var failures: Int
        var openUntil: TimeInterval
    }

    private static let lock = NSLock()
    private static var states: [String: State] = [:]

    public static func shouldSkip(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let state = states[key] else { return false }
        let now = Date().timeIntervalSince1970
        if state.openUntil > now { return true }
        if state.openUntil > 0 {
            states.removeValue(forKey: key)
        }
        return false
    }

    public static func recordFailure(_ key: String, cooldown: TimeInterval = 90, threshold: Int = 2) {
        lock.lock()
        defer { lock.unlock() }
        var state = states[key] ?? State(failures: 0, openUntil: 0)
        state.failures += 1
        if state.failures >= max(1, threshold) {
            state.openUntil = Date().timeIntervalSince1970 + max(1, cooldown)
            state.failures = 0
        }
        states[key] = state
    }

    public static func recordSuccess(_ key: String) {
        lock.lock()
        states.removeValue(forKey: key)
        lock.unlock()
    }

    public static func resetAll() {
        lock.lock()
        states.removeAll()
        lock.unlock()
    }
}