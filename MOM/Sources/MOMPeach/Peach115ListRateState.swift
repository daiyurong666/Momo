import Foundation

/// 115 列目录自适应限速的纯状态机。
///
/// 设计口径（2026-12-26 用户确认）：
/// - 按“请求发起时间”算间隔，不再在请求完成后额外硬等，避免实际速率只有配置的约 2/3；
/// - 默认 90 次/分钟、单路起步；连续 20 次成功后升到 120 次/分钟、最多 2 路在途；
/// - 再连续 100 次成功且无异常后升到 150 次/分钟、最多 2 路在途；150 次/分钟为自动硬上限；
/// - 每次发起加 ±10% 抖动，禁止同毫秒齐发；
/// - 405/429/403 立即回到 90 次/分钟单路并进入 120 秒全局冷却；
/// - 传输失败/超时立即退回 90 次/分钟单路并做 5→10→20 秒有界退避；
/// - 用户把 QPS/QPM 配到超过自动上限时，完全尊重用户配置、不再自动上调，且单路运行。
public struct Peach115ListRateConfig: Equatable, Sendable {
    public var baseQPS: Double
    public var baseQPM: Double
    public var adaptiveQPSCap: Double = 2.5
    public var adaptiveQPMCap: Double = 150
    public var adaptiveMaxInFlight: Int = 2
    public var firstRampSuccesses: Int = 20
    public var secondRampSuccesses: Int = 100
    public var rateLimitCooldown: TimeInterval = 120
    public var transportFailureBaseBackoff: TimeInterval = 5
    public var transportFailureMaxBackoff: TimeInterval = 20
    public var watchdogTimeout: TimeInterval = 45
    public var minimumInterval: TimeInterval = 0.25
    public var jitterMin: Double = 0.9
    public var jitterMax: Double = 1.1
}

public struct Peach115ListRateSnapshot: Equatable, Sendable {
    public var stage: Int
    public var qps: Double
    public var qpm: Double
    public var intervalSeconds: TimeInterval
    public var maxInFlight: Int
    public var activeCount: Int
    public var successesAtStage: Int
    public var consecutiveTransportFailures: Int
    public var totalSuccesses: Int
    public var totalRateLimits: Int
    public var cooldownRemaining: TimeInterval
    public var adaptiveEnabled: Bool
}

public struct Peach115ListFinishOutcome: Equatable, Sendable {
    public var wasActive: Bool
    public var stageBefore: Int
    public var stageAfter: Int
    public var promoted: Bool
    public var rateLimited: Bool
    public var cooldownUntil: TimeInterval
    public var transportBackoff: TimeInterval

    public var stageChanged: Bool { stageBefore != stageAfter }
}

public struct Peach115ListRateState: Sendable {
    public private(set) var config: Peach115ListRateConfig
    public private(set) var stage: Int = 0
    public private(set) var activeTickets: Set<UInt64> = []
    public private(set) var listNextTicket: UInt64 = 1
    public private(set) var listServingTicket: UInt64 = 1
    private var cancelledWaiting: Set<UInt64> = []
    public private(set) var nextAllowed: TimeInterval = 0
    public private(set) var cooldownUntil: TimeInterval = 0
    public private(set) var successesAtStage: Int = 0
    public private(set) var consecutiveTransportFailures: Int = 0
    public private(set) var totalSuccesses: Int = 0
    public private(set) var totalRateLimits: Int = 0
    public private(set) var adaptiveEnabled: Bool = true
    public private(set) var lastStartAt: TimeInterval = 0

    public init(qps: Double = 1.5, qpm: Double = 90) {
        let safeQPS = min(10.0, max(0.1, qps))
        let safeQPM = min(600.0, max(1.0, qpm))
        self.config = Peach115ListRateConfig(baseQPS: safeQPS, baseQPM: safeQPM)
        self.adaptiveEnabled = safeQPS <= 2.5 + 0.0001 && safeQPM <= 150.0 + 0.0001
    }

    /// 应用用户配置；保留已有全局冷却，避免上一轮风控冷却被新一轮扫描绕过。
    public mutating func configure(qps: Double, qpm: Double) {
        let safeQPS = min(10.0, max(0.1, qps))
        let safeQPM = min(600.0, max(1.0, qpm))
        config.baseQPS = safeQPS
        config.baseQPM = safeQPM
        adaptiveEnabled = safeQPS <= config.adaptiveQPSCap + 0.0001 && safeQPM <= config.adaptiveQPMCap + 0.0001
        stage = 0
        successesAtStage = 0
        consecutiveTransportFailures = 0
        nextAllowed = 0
    }

    public var currentQPS: Double {
        guard adaptiveEnabled else { return config.baseQPS }
        return min(config.adaptiveQPSCap, config.baseQPS * Self.multiplier(for: stage))
    }

    public var currentQPM: Double {
        guard adaptiveEnabled else { return config.baseQPM }
        return min(config.adaptiveQPMCap, config.baseQPM * Self.multiplier(for: stage))
    }

    public var currentMaxInFlight: Int {
        guard adaptiveEnabled else { return 1 }
        switch stage {
        case 0: return 1
        default: return max(1, config.adaptiveMaxInFlight)
        }
    }

    public var currentInterval: TimeInterval {
        guard adaptiveEnabled else {
            return max(config.minimumInterval, 1.0 / max(0.1, config.baseQPS), 60.0 / max(1.0, config.baseQPM))
        }
        let qpsInterval = 1.0 / max(0.1, currentQPS)
        let qpmInterval = 60.0 / max(1.0, currentQPM)
        return max(config.minimumInterval, qpsInterval, qpmInterval)
    }

    public var watchdogTimeout: TimeInterval { config.watchdogTimeout }
    public var rateLimitCooldown: TimeInterval { config.rateLimitCooldown }

    public func cooldownRemaining(now: TimeInterval) -> TimeInterval {
        max(0, cooldownUntil - now)
    }

    public func snapshot(now: TimeInterval) -> Peach115ListRateSnapshot {
        Peach115ListRateSnapshot(
            stage: stage,
            qps: currentQPS,
            qpm: currentQPM,
            intervalSeconds: currentInterval,
            maxInFlight: currentMaxInFlight,
            activeCount: activeTickets.count,
            successesAtStage: successesAtStage,
            consecutiveTransportFailures: consecutiveTransportFailures,
            totalSuccesses: totalSuccesses,
            totalRateLimits: totalRateLimits,
            cooldownRemaining: cooldownRemaining(now: now),
            adaptiveEnabled: adaptiveEnabled
        )
    }

    public mutating func nextTicket() -> UInt64 {
        let ticket = listNextTicket
        listNextTicket += 1
        return ticket
    }

    /// 在闸门锁内调用；返回 true 表示已占住本次在途与发起节奏。
    public mutating func acquire(ticket: UInt64, now: TimeInterval, jitterFactor: Double) -> Bool {
        guard !cancelledWaiting.contains(ticket) else { return false }
        guard ticket == listServingTicket else { return false }
        guard activeTickets.count < currentMaxInFlight else { return false }
        let earliest = max(nextAllowed, cooldownUntil)
        guard now >= earliest else { return false }
        activeTickets.insert(ticket)
        listServingTicket += 1
        skipCancelledServing()
        let clampedJitter = min(config.jitterMax, max(config.jitterMin, jitterFactor))
        nextAllowed = max(nextAllowed, now) + currentInterval * clampedJitter
        lastStartAt = now
        return true
    }

    /// 当前建议的等待秒数，仅用于轮询睡眠，不做任何时间推进。
    public func suggestedWait(ticket: UInt64, now: TimeInterval) -> TimeInterval {
        if cancelledWaiting.contains(ticket) { return 0 }
        if activeTickets.count >= currentMaxInFlight { return 0.06 }
        let earliest = max(nextAllowed, cooldownUntil)
        if now < earliest { return min(0.5, max(0.02, earliest - now)) }
        return 0.02
    }

    /// 取消仍在排队的票号；已持票在途的请求必须由 Task 取消走到 listTaskDidFinish(cancelled:) 释放。
    @discardableResult
    public mutating func cancelWaiting(ticket: UInt64) -> Bool {
        guard !activeTickets.contains(ticket) else { return false }
        cancelledWaiting.insert(ticket)
        skipCancelledServing()
        return true
    }

    /// 45 秒看门狗：释放僵尸在途并降档退避，防止旧版占位永挂。
    @discardableResult
    public mutating func expire(ticket: UInt64, now: TimeInterval) -> Bool {
        guard activeTickets.remove(ticket) != nil else { return false }
        stage = 0
        successesAtStage = 0
        consecutiveTransportFailures += 1
        let backoff = max(config.transportFailureBaseBackoff, max(5.0, currentInterval))
        nextAllowed = max(nextAllowed, now + backoff)
        return true
    }

    public mutating func finish(
        ticket: UInt64,
        now: TimeInterval,
        status: Int,
        transportFailed: Bool,
        rateLimited: Bool = false,
        cancelled: Bool = false
    ) -> Peach115ListFinishOutcome {
        let before = stage
        let wasActive = activeTickets.remove(ticket) != nil
        guard wasActive else {
            return Peach115ListFinishOutcome(
                wasActive: false,
                stageBefore: before,
                stageAfter: stage,
                promoted: false,
                rateLimited: false,
                cooldownUntil: cooldownUntil,
                transportBackoff: 0
            )
        }
        let effectiveRateLimit = rateLimited || status == 405 || status == 429 || status == 403
        if effectiveRateLimit {
            totalRateLimits += 1
            stage = 0
            successesAtStage = 0
            consecutiveTransportFailures = 0
            cooldownUntil = max(cooldownUntil, now + config.rateLimitCooldown)
            nextAllowed = max(nextAllowed, now + max(5.0, config.transportFailureBaseBackoff))
            return Peach115ListFinishOutcome(
                wasActive: true,
                stageBefore: before,
                stageAfter: stage,
                promoted: false,
                rateLimited: true,
                cooldownUntil: cooldownUntil,
                transportBackoff: 0
            )
        }
        if cancelled {
            let pause = min(2.0, currentInterval)
            nextAllowed = max(nextAllowed, now + pause)
            return Peach115ListFinishOutcome(
                wasActive: true,
                stageBefore: before,
                stageAfter: stage,
                promoted: false,
                rateLimited: false,
                cooldownUntil: cooldownUntil,
                transportBackoff: 0
            )
        }
        if transportFailed {
            consecutiveTransportFailures += 1
            stage = 0
            successesAtStage = 0
            let exponent = Double(max(0, consecutiveTransportFailures - 1))
            let backoff = min(config.transportFailureMaxBackoff, config.transportFailureBaseBackoff * pow(2.0, exponent))
            nextAllowed = max(nextAllowed, now + backoff)
            return Peach115ListFinishOutcome(
                wasActive: true,
                stageBefore: before,
                stageAfter: stage,
                promoted: false,
                rateLimited: false,
                cooldownUntil: cooldownUntil,
                transportBackoff: backoff
            )
        }

        // 正常成功：累计当前档位成功数，达到阈值按 90→120→150 逐档晋升。
        consecutiveTransportFailures = 0
        totalSuccesses += 1
        var promoted = false
        if adaptiveEnabled {
            successesAtStage += 1
            if stage == 0 && successesAtStage >= config.firstRampSuccesses {
                stage = 1
                successesAtStage = 0
                promoted = true
            } else if stage == 1 && successesAtStage >= config.secondRampSuccesses {
                stage = 2
                successesAtStage = 0
                promoted = true
            } else if stage >= 2 {
                // 最高档只保留最近 100 次成功计数，不继续晋升。
                successesAtStage = min(successesAtStage, config.secondRampSuccesses)
            }
        }
        return Peach115ListFinishOutcome(
            wasActive: true,
            stageBefore: before,
            stageAfter: stage,
            promoted: promoted,
            rateLimited: false,
            cooldownUntil: cooldownUntil,
            transportBackoff: 0
        )
    }

    private static func multiplier(for stage: Int) -> Double {
        switch stage {
        case 0: return 1.0
        case 1: return 4.0 / 3.0
        default: return 5.0 / 3.0
        }
    }

    private mutating func skipCancelledServing() {
        while cancelledWaiting.remove(listServingTicket) != nil {
            listServingTicket += 1
        }
    }
}