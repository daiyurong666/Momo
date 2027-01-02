import Foundation

/// 快闪播放恢复策略（纯值逻辑，不依赖 AVFoundation，便于主机端门禁夹具直接编译验证）。
enum FlashPlaybackPolicy {
    /// 单条视频预读缓冲秒数。
    static let forwardBufferSeconds: TimeInterval = 4.0
    /// 同时缓存的播放器数量：当前条 + 前后各一条。
    static let maxCachedPlaybacks = 3
    /// 4Hz 进度轮询下的等待上限：16 次 ≈ 4 秒。
    static let stallTickLimit = 16
    /// 两次重建播放器之间的冷却时间，避免弱网时高频重建。
    static let recoveryCooldown: TimeInterval = 4.0

    enum Status: Equatable {
        case playing
        case waiting
        case paused
    }

    enum Decision: Equatable {
        case none
        case resume
        case recover
    }

    static func decision(
        status: Status,
        isUserPaused: Bool,
        stallTicks: Int,
        sinceLastRecovery: TimeInterval?
    ) -> Decision {
        if isUserPaused { return .none }
        if status == .paused { return .resume }
        guard status == .waiting, stallTicks >= stallTickLimit else { return .none }
        if let last = sinceLastRecovery, last < recoveryCooldown { return .none }
        return .recover
    }
}
