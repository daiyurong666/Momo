import Foundation

/// 一次播放的候选地址。MP4 优先，失败后按顺序切 HLS。
struct OnePlaybackPlan: Equatable {
    var mp4URLs: [URL]
    var hlsURLs: [URL]
    var hlsKey: String?
    /// 5.1 `playbackHTTPHeaderFields`：UA / Accept / Referer。缺少这组头时
    /// 部分 CDN 会 403 或把请求拖到超时，表现为“点播放一直转圈”。
    var headers: [String: String] = [:]

    var hasSource: Bool {
        !mp4URLs.isEmpty || !hlsURLs.isEmpty
    }

    var preferredMP4: URL? { mp4URLs.first }
    var preferredHLS: URL? { hlsURLs.first }

    static let empty = OnePlaybackPlan(mp4URLs: [], hlsURLs: [], hlsKey: nil, headers: [:])
}