import SwiftUI
import MOMDesign
import MOMPlayer

/// 黄果播放器外壳。播放器本体由 `MOMPlayerView` 提供；
/// 这里只负责黄果的解析、回环网关租约、线路恢复与失败分类。
public struct HGPlayerView: View {
    let videoID: String
    let title: String
    let episode: Int
    let totalEpisodes: Int
    let autoNext: Bool
    let detailURL: String
    let preparedPlan: MOMPlayerPlan?
    var onClose: (() -> Void)?
    @AppStorage("mom.privacyMode") private var privacyMode = false

    public init(
        videoID: String,
        title: String,
        episode: Int,
        totalEpisodes: Int,
        autoNext: Bool = true,
        detailURL: String = "",
        preparedPlan: MOMPlayerPlan? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.videoID = videoID
        self.title = title
        self.episode = episode
        self.totalEpisodes = totalEpisodes
        self.autoNext = autoNext
        self.detailURL = detailURL
        self.preparedPlan = preparedPlan
        self.onClose = onClose
    }

    public var body: some View {
        MOMPlayerView(
            title: title,
            episode: episode,
            totalEpisodes: totalEpisodes,
            autoNext: autoNext,
            autoplay: true,
            showsCloseButton: true,
            closeSymbol: "chevron.left",
            resumeAt: ProgressStore.read(videoID: videoID, episode: episode),
            privacyMode: privacyMode,
            load: { targetEpisode in
                if let preparedPlan, targetEpisode == preparedPlan.episode {
                    return preparedPlan
                }
                return try await HGPlaybackPlanBuilder.make(
                    videoID: videoID,
                    title: title,
                    episode: targetEpisode,
                    totalEpisodes: totalEpisodes
                )
            },
            recover: { targetEpisode in
                let recovery = await HGService.shared.recoverLineNow()
                guard recovery.reachable else { return nil }
                return try? await HGPlaybackPlanBuilder.make(
                    videoID: videoID,
                    title: title,
                    episode: targetEpisode,
                    totalEpisodes: totalEpisodes
                )
            },
            failureMapper: { error, status in
                let classified = HGPlaybackFailure.classify(error, httpStatus: status)
                let refined = await HGNetworkCondition.refine(classified)
                return MOMPlayerFailure(
                    title: refined.title,
                    message: refined.message,
                    canRetry: true,
                    canSwitchLine: refined.canSwitchLine
                )
            },
            onProgress: { targetEpisode, seconds in
                ProgressStore.write(videoID: videoID, episode: targetEpisode, seconds: seconds)
            },
            onFinished: nil,
            onClose: onClose
        )
    }

}

// MARK: - 播放计划

enum HGPlaybackPlanBuilder {
    static func make(
        videoID: String,
        title: String,
        episode: Int,
        totalEpisodes: Int
    ) async throws -> MOMPlayerPlan {
        let remote = try await HGService.shared.resolvePlayback(videoID: videoID, episode: episode)
        let headers = HGService.shared.mediaHeaders(for: remote)
        var sources: [MOMPlayerSource] = []

        // 5.1 `PeachHuangguoPlayerViewController` 主链路：回环网关优先。
        // 网关 URLSession 固定 TLS 1.2 回源；分片域 TLS -1200 时走 5.1 2.72 R5 的
        // CFNetwork HTTP 明文回源（绕开 SNI 阻断与 ATS），并可透传 206/Content-Range。
        let lease = await Task.detached(priority: .userInitiated) {
            HGHLSGateway.shared.lease(for: remote)
        }.value
        if let lease {
            sources.append(
                MOMPlayerSource(
                    id: "huangguo-gateway-\(videoID)-\(episode)",
                    url: lease.url,
                    subtitleCode: videoID,
                    subtitleTitle: title,
                    label: "黄果 HLS 网关"
                )
            )
            HGLog.write("黄果播放计划：网关 lease=\(lease.token.prefix(8)) remote=\(remote.host ?? "-")")
        } else {
            HGLog.write("黄果播放计划：网关未就绪，跳过网关 remote=\(remote.host ?? "-")")
        }

        // 5.1 网关 TLS 失败后的回退链路：`PeachHuangguoResourceLoader` 同实现。
        // 播放列表由本机 URLSession 改写为 momhg://；分片/密钥 302 带防盗链头交还
        // AVFoundation 原生 HLS 栈；播放列表 URLSession TLS 失败时同样走 CFNetwork HTTP。
        let loader = HuangguoHLSResourceLoader(remoteURL: remote)
        sources.append(
            MOMPlayerSource(
                id: "huangguo-loader-\(videoID)-\(episode)",
                url: loader.playbackURL,
                subtitleCode: videoID,
                subtitleTitle: title,
                label: "黄果直连资源加载器",
                assetBuilder: { loader.asset }
            )
        )
        HGLog.write("黄果播放计划：资源加载器远程 host=\(remote.host ?? "-")")

        // 最后兜底：远端原地址直连。
        sources.append(
            MOMPlayerSource(
                id: "huangguo-direct-\(videoID)-\(episode)",
                url: remote,
                headers: headers,
                subtitleCode: videoID,
                subtitleTitle: title,
                label: "黄果直连"
            )
        )
        return MOMPlayerPlan(
            episode: episode,
            totalEpisodes: totalEpisodes,
            title: title,
            subtitle: "黄果短剧",
            sources: sources
        )
    }

}

// MARK: - 续播

enum ProgressStore {
    private static func key(videoID: String, episode: Int) -> String {
        "MOMHuangguo.progress.\(videoID).\(episode)"
    }

    static func read(videoID: String, episode: Int) -> Double {
        UserDefaults.standard.double(forKey: key(videoID: videoID, episode: episode))
    }

    static func write(videoID: String, episode: Int, seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        UserDefaults.standard.set(seconds, forKey: key(videoID: videoID, episode: episode))
    }
}