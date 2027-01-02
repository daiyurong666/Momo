import Foundation

/// 账号页“起播速度”三项设置。默认值对齐上游 One：
/// HLS 播放开启、起播耗时关闭、快速起播实验关闭。
enum OnePlaybackSettings {
    static let hlsEnabledKey = "mom.one.hlsPlayback"
    static let showStartupDurationKey = "mom.one.showStartupDuration"
    static let fastStartKey = "mom.one.fastStart"

    static var hlsEnabled: Bool {
        if UserDefaults.standard.object(forKey: hlsEnabledKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: hlsEnabledKey)
    }

    static var showStartupDuration: Bool {
        UserDefaults.standard.bool(forKey: showStartupDurationKey)
    }

    static var fastStart: Bool {
        UserDefaults.standard.bool(forKey: fastStartKey)
    }
}