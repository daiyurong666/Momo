import Foundation
import AVFoundation

/// 一路可播放地址。一个计划可以带多路候选，播放器只在同一播放源内按顺序自动回退。
public struct MOMPlayerSource: Identifiable, @unchecked Sendable {
    public let id: String
    public let url: URL
    public let headers: [String: String]
    /// 本地视频文件路径，用于同目录字幕发现；网络流传 nil。
    public let localVideoPath: String?
    /// 在线字幕搜索用的番号或标识。
    public let subtitleCode: String
    /// 在线字幕搜索用的标题兜底。
    public let subtitleTitle: String
    /// 画面内诊断标签，例如 `MP4 1` / `HLS 2`。
    public let label: String
    /// 直链快速起播：把前向缓冲门槛降到 0.5 秒。One 的 MP4 与 5.1 对齐。
    public let fastStart: Bool
    /// 起播前视频轨编码兼容性预检：对齐 Peach 的 ffprobe 思路，校验 AVPlayer 能否解码
    /// 该视频轨（H.264 profile / Dolby Vision / AV1 / VP9 等），并附带解码帧亮度采样。
    public let inspectVideoCompatibility: Bool
    /// 自定义 AVAsset（One 的带证书信任 / Range 预取的资源加载器）。
    /// 有值时播放器直接使用它，不再用 URL 创建普通 AVURLAsset。
    public let assetBuilder: (() -> AVAsset)?

    public init(
        id: String = UUID().uuidString,
        url: URL,
        headers: [String: String] = [:],
        localVideoPath: String? = nil,
        subtitleCode: String = "",
        subtitleTitle: String = "",
        label: String = "",
        fastStart: Bool = false,
        inspectVideoCompatibility: Bool = false,
        assetBuilder: (() -> AVAsset)? = nil
    ) {
        self.id = id
        self.url = url
        self.headers = headers
        self.localVideoPath = localVideoPath
        self.subtitleCode = subtitleCode
        self.subtitleTitle = subtitleTitle
        self.label = label
        self.fastStart = fastStart
        self.inspectVideoCompatibility = inspectVideoCompatibility
        self.assetBuilder = assetBuilder
    }
}

/// 一次播放的完整计划。`sources` 从优到劣，播放器只在同一播放源内按顺序尝试。
public struct MOMPlayerPlan: Sendable {
    public var episode: Int
    public var totalEpisodes: Int
    public var title: String
    public var subtitle: String
    public var sources: [MOMPlayerSource]

    public init(
        episode: Int = 1,
        totalEpisodes: Int = 1,
        title: String,
        subtitle: String = "",
        sources: [MOMPlayerSource]
    ) {
        self.episode = episode
        self.totalEpisodes = totalEpisodes
        self.title = title
        self.subtitle = subtitle
        self.sources = sources
    }

    public var primarySubtitleCode: String { sources.first?.subtitleCode ?? "" }
    public var primaryLocalVideoPath: String? { sources.first?.localVideoPath }
}

/// 播放器统一失败展示。业务模块只负责把底层错误翻译成这五个字段。
public struct MOMPlayerFailure: Equatable, Sendable {
    public var title: String
    public var message: String
    public var canRetry: Bool
    public var canSwitchLine: Bool

    public init(
        title: String = "播放失败",
        message: String,
        canRetry: Bool = true,
        canSwitchLine: Bool = false
    ) {
        self.title = title
        self.message = message
        self.canRetry = canRetry
        self.canSwitchLine = canSwitchLine
    }

    public static func generic(_ error: Error, status: Int = 0) -> MOMPlayerFailure {
        if status == 403 {
            return MOMPlayerFailure(message: "视频地址没有访问权限")
        }
        if status == 404 {
            return MOMPlayerFailure(message: "视频地址已失效")
        }
        if (500...599).contains(status) {
            return MOMPlayerFailure(message: "视频服务暂时不可用")
        }
        let raw = error.localizedDescription
        if raw.range(of: "\\p{Han}", options: .regularExpression) != nil {
            return MOMPlayerFailure(message: raw)
        }
        let lower = raw.lowercased()
        if lower.contains("timed out") || lower.contains("timeout") {
            return MOMPlayerFailure(message: "连接超时，请检查网络后重试")
        }
        if lower.contains("cancelled") || lower.contains("canceled") {
            return MOMPlayerFailure(message: "播放已取消")
        }
        if lower.contains("offline") || lower.contains("network") || lower.contains("internet") || lower.contains("not connected") {
            return MOMPlayerFailure(message: "网络连接失败，请重试")
        }
        if lower.contains("unsupported") || lower.contains("format") {
            return MOMPlayerFailure(message: "视频格式不支持")
        }
        return MOMPlayerFailure(message: "视频加载失败，请重试")
    }
}