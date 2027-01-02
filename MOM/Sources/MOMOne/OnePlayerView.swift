import SwiftUI
import AVFoundation
import MOMDesign
import MOMPlayer

/// One 播放器外壳。播放器本体由 `MOMPlayerView` 提供；
/// 这里只负责把 One 的 MP4/HLS 计划翻译成公共播放器的候选源列表。
struct OnePlayerView: View {
    let plan: OnePlaybackPlan
    var autoplay: Bool = false
    var showsCloseButton: Bool = false
    var preferHLS: Bool = false
    var prepared: OnePreparedPlayback? = nil
    var resumeAt: Double = 0
    var onProgress: ((Double) -> Void)? = nil
    var onFinished: (() -> Void)? = nil

    @AppStorage("mom.privacyMode") private var privacyMode = false

    var body: some View {
        MOMPlayerView(
            title: "One",
            episode: 1,
            totalEpisodes: 1,
            autoNext: false,
            autoplay: autoplay,
            showsCloseButton: showsCloseButton,
            closeSymbol: "xmark",
            resumeAt: resumeAt,
            privacyMode: privacyMode,
            load: { _ in
                try await makePlan()
            },
            failureMapper: { error, status in
                MOMPlayerFailure.generic(error, status: status)
            },
            onProgress: { _, seconds in
                onProgress?(seconds)
            },
            onFinished: onFinished,
            onClose: nil
        )
    }

    private func makePlan() async throws -> MOMPlayerPlan {
        let hlsEnabled = OnePlaybackSettings.hlsEnabled

        // 5.1 的详情页先测线路，再把选中的一条交给播放器；MOM 之前把
        // video / video_file 展开成二十多条镜像后按顺序硬试，第一条镜像
        // 半死不活就会一直等到 30 秒起播看门狗。这里只做轻量 HEAD 排序，
        // 不创建 AVPlayerItem、不等首帧，通常 200ms 内就能把可达地址提到最前。
        let orderedMP4 = await OneSourceProbe.ordered(
            plan.mp4URLs,
            headers: plan.headers,
            limit: 4,
            timeout: 1.4
        )
        var sources: [MOMPlayerSource] = []

        if preferHLS, hlsEnabled, !plan.hlsURLs.isEmpty {
            sources.append(contentsOf: directHLSSources())
            sources.append(contentsOf: mp4Sources(orderedMP4))
        } else {
            sources.append(contentsOf: mp4Sources(orderedMP4))
            if hlsEnabled {
                sources.append(contentsOf: directHLSSources())
            }
        }

        var seen = Set<String>()
        sources = sources.filter { seen.insert($0.url.absoluteString).inserted }

        guard !sources.isEmpty else {
            let message = plan.hlsURLs.isEmpty
                ? "这条内容没有视频地址"
                : "HLS 播放已关闭，且没有 MP4 地址"
            throw NSError(domain: "MOM.One", code: 422, userInfo: [
                NSLocalizedDescriptionKey: message
            ])
        }

        OneRuntimeLog.write("播放计划：mp4=\(orderedMP4.count) hls=\(plan.hlsURLs.count) sources=\(sources.count)")
        return MOMPlayerPlan(
            episode: 1,
            totalEpisodes: 1,
            title: "One",
            subtitle: preferHLS ? "HLS 优先" : "MP4 优先",
            sources: sources
        )
    }

    /// 远端 HLS 直连，不再经过本地回环网关。部分上游 HLS 有自定义 AES，
    /// AVPlayer 可能解不了；失败时播放器会继续尝试后续 MP4/线路。
    private func directHLSSources() -> [MOMPlayerSource] {
        plan.hlsURLs.enumerated().map { index, url in
            MOMPlayerSource(
                id: "one-hls-direct-\(index)",
                url: url,
                headers: plan.headers,
                label: "HLS 直连 \(index + 1)"
            )
        }
    }

    private func mp4Sources(_ urls: [URL]) -> [MOMPlayerSource] {
        urls.enumerated().map { index, url in
            // 5.1 PeachOneResourceLoader 的 Swift 版：自定义 scheme 截获 Range，
            // 带 UA/Referer、接受 One 媒体自签 CA，并预读首段降低 moov 等待。
            let loader = OneMediaResourceLoader(remoteURL: url, headers: plan.headers)
            return MOMPlayerSource(
                id: "one-mp4-\(index)",
                url: loader.playbackURL,
                headers: [:],
                label: "MP4 \(index + 1)",
                fastStart: true,
                assetBuilder: { loader.asset }
            )
        }
    }


}