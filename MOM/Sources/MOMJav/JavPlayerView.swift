import SwiftUI
import MOMDesign
import MOMPlayer
import MOMPeach

/// JAV 播放器外壳：播放器本身仍使用项目唯一的 MOMPlayerView；
/// 本层只负责把 JavRanking 影片当前播放源的线路转成本机可播地址：
/// - JavPlayPro / 123AV / JavDay / Jable 走 JavPlaybackGateway；
/// - 115 云播单独走 PeachPlaybackGateway（115 清单改写与分块回源专属链路，禁止混用）。
/// - 播放计划严格限定在用户点选的同一播放源内，禁止自动切换到其它内置线路。
struct JavPlayerView: View {
    let item: JavItem
    let streams: [JavStream]
    let preferredStream: JavStream?
    let onPullDownDismiss: (() -> Void)?

    @AppStorage("mom.privacyMode") private var privacyMode = false

    init(
        item: JavItem,
        streams: [JavStream],
        preferredStream: JavStream? = nil,
        onPullDownDismiss: (() -> Void)? = nil
    ) {
        self.item = item
        self.streams = streams
        self.preferredStream = preferredStream
        self.onPullDownDismiss = onPullDownDismiss
    }

    var body: some View {
        MOMPlayerView(
            title: item.displayTitle,
            episode: 1,
            totalEpisodes: 1,
            autoNext: false,
            autoplay: true,
            showsCloseButton: true,
            closeSymbol: "xmark",
            resumeAt: 0,
            privacyMode: privacyMode,
            load: { _ in
                try await makePlan()
            },
            failureMapper: { error, status in
                MOMPlayerFailure.generic(error, status: status)
            },
            onProgress: nil,
            onFinished: nil,
            onClose: nil,
            onPullDownClose: onPullDownDismiss
        )
    }

    private var activePlaybackSource: JavPlaybackSource {
        preferredStream?.playbackSource
            ?? streams.first?.playbackSource
            ?? .javPlayPro
    }

    private var playSourceLabel: String {
        let quality = orderedStreams.first?.displayQuality ?? "未知"
        if item.prefersLocalJavPlayback {
            return "javcosmos 源站 HLS · \(quality)"
        }
        return "播放源 \(activePlaybackSource.displayName) · \(quality)"
    }

    /// 只保留当前点选播放源自己的线路：115 云播永远不会混入 JavPlayPro/123AV/JavDay/Jable，
    /// 内置源之间也不会互相串线；同一播放源的多条清晰度线路仍可按顺序回退。
    private var orderedStreams: [JavStream] {
        let selected = activePlaybackSource
        var result: [JavStream] = []
        if let preferredStream,
           (preferredStream.playbackSource ?? selected) == selected,
           streams.contains(where: { $0.id == preferredStream.id }) {
            result.append(preferredStream)
        }
        for stream in streams where (stream.playbackSource ?? selected) == selected {
            if !result.contains(where: { $0.id == stream.id }) {
                result.append(stream)
            }
        }
        return result
    }

    private func makePlan() async throws -> MOMPlayerPlan {
        var sources: [MOMPlayerSource] = []
        let selectedSource = activePlaybackSource
        let sameSourceStreams = orderedStreams
        MOMRuntimeLog.log("[Jav] 准备播放器线路 code=\(item.code) playbackSource=\(selectedSource.displayName) candidates=\(sameSourceStreams.count) 同源限定=true")
        for stream in sameSourceStreams.prefix(8) {
            guard let remote = stream.url else { continue }
            let source = stream.playbackSource ?? selectedSource
            guard source == selectedSource else { continue }
            let headers = JavService.shared.gatewayHeaders(for: source, stream: stream)
            let isPlaylist = JavPlaybackRoute.isPlaylistKind(stream.kind)
            let leased: (token: String, url: URL)? = await Task.detached(priority: .userInitiated) {
                if source == .cloud115 {
                    // 115 云播专属回环：HLS 清单改写、Cookie/UA/Referer 隔离与分块回源全部走 Peach 网关。
                    guard let lease = PeachPlaybackGateway.shared.lease(for: remote, headers: headers) else { return nil }
                    return (lease.token, lease.url)
                }
                guard let lease = JavPlaybackGateway.shared.lease(for: remote, headers: headers, isPlaylist: isPlaylist) else { return nil }
                return (lease.token, lease.url)
            }.value
            guard let lease = leased else { continue }
            let quality = stream.displayQuality
            let label: String
            if item.prefersLocalJavPlayback {
                label = "javcosmos · \(quality) · 源站 HLS 回环"
            } else if !stream.container.isEmpty {
                label = "\(source.displayName) · \(quality) · 容器解包回环"
            } else if source == .av123 {
                label = "\(source.displayName) · \(quality) · HLS 回环"
            } else if source == .pikPak {
                label = "\(source.displayName) · \(quality) · 网盘直链"
            } else if source == .cloud115 {
                label = "\(source.displayName) · \(quality) · 115 网盘回环"
            } else if source == .javDay {
                label = "\(source.displayName) · \(quality) · 正片回环"
            } else {
                label = "\(source.displayName) · \(quality) · HLS 回环"
            }
            sources.append(MOMPlayerSource(
                id: lease.token,
                url: lease.url,
                subtitleCode: item.code,
                subtitleTitle: item.title,
                label: label,
                fastStart: stream.kind == "mp4" && stream.container.isEmpty,
                inspectVideoCompatibility: true
            ))
        }
        guard !sources.isEmpty else {
            MOMRuntimeLog.log("[Jav] 播放器线路为空 code=\(item.code) source=\(selectedSource.displayName)")
            throw NSError(domain: "MOM.Jav", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "当前播放源没有可用线路，请重试"
            ])
        }
        MOMRuntimeLog.log("[Jav] 播放器线路就绪 code=\(item.code) source=\(selectedSource.displayName) count=\(sources.count) first=\(sources[0].url.absoluteString)")
        return MOMPlayerPlan(
            episode: 1,
            totalEpisodes: 1,
            title: item.displayTitle,
            subtitle: item.prefersLocalJavPlayback ? "JAV · javcosmos LTX · \(playSourceLabel)" : "JAV · JavRanking · \(playSourceLabel)",
            sources: sources
        )
    }
}