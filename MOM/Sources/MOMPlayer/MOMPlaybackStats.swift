import Foundation
import AVFoundation
import Combine

public struct MOMPlaybackStatRow: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let value: String

    public init(title: String, value: String) {
        self.id = title
        self.title = title
        self.value = value
    }
}

/// 1Hz 播放信息与网速采样。网速口径来自 5.1 `WMPlayer+Playback`：
/// 用 `AVPlayerItemAccessLogEvent.numberOfBytesTransferred` 差分，空闲两次归零。
@MainActor
public final class MOMPlaybackStatsModel: ObservableObject {
    @Published public private(set) var speedText = "—"
    @Published public private(set) var rows: [MOMPlaybackStatRow] = []

    private var lastBytes: Int64 = 0
    private var lastSampleAt = Date()
    private var idleSamples = 0
    private var hasBaseline = false

    public init() {}

    public func reset() {
        lastBytes = 0
        lastSampleAt = Date()
        idleSamples = 0
        hasBaseline = false
        speedText = "—"
        rows = []
    }

    public func update(player: AVPlayer, title: String) {
        let item = player.currentItem
        let event = item?.accessLog()?.events.last
        updateSpeed(event: event)
        rows = makeRows(player: player, item: item, event: event, title: title)
    }

    private func updateSpeed(event: AVPlayerItemAccessLogEvent?) {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastSampleAt)
        guard elapsed >= 0.2 else { return }

        let total = Int64(event?.numberOfBytesTransferred ?? 0)
        if !hasBaseline || total < lastBytes {
            lastBytes = total
            lastSampleAt = now
            hasBaseline = true
            return
        }

        let delta = total - lastBytes
        lastBytes = total
        lastSampleAt = now

        if delta <= 0 {
            idleSamples += 1
            if idleSamples >= 2 {
                speedText = "—"
            }
            return
        }
        idleSamples = 0
        let bytesPerSecond = Double(delta) / max(elapsed, 0.2)
        if bytesPerSecond >= 1024 * 1024 {
            speedText = String(format: "%.2fmb/s", bytesPerSecond / 1024 / 1024)
        } else {
            speedText = String(format: "%.2fkb/s", bytesPerSecond / 1024)
        }
    }

    private func makeRows(
        player: AVPlayer,
        item: AVPlayerItem?,
        event: AVPlayerItemAccessLogEvent?,
        title: String
    ) -> [MOMPlaybackStatRow] {
        guard let item else {
            return [MOMPlaybackStatRow(title: "状态", value: "等待播放器")]
        }

        let duration = item.duration.seconds
        let position = player.currentTime().seconds
        let status: String
        switch player.timeControlStatus {
        case .playing:
            status = String(format: "播放中 · %.2fx", player.rate)
        case .waitingToPlayAtSpecifiedRate:
            status = "缓冲中"
        case .paused:
            status = "已暂停"
        @unknown default:
            status = "未知"
        }

        let size = item.presentationSize
        let resolution = size.width > 0 && size.height > 0
            ? "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
            : "--"
        let videoTrack = item.tracks.first(where: { $0.assetTrack?.mediaType == .video })?.assetTrack
        let fps = videoTrack?.nominalFrameRate ?? 0
        let estimatedDataRate = videoTrack?.estimatedDataRate ?? 0

        let loadedEnd = item.loadedTimeRanges
            .map { $0.timeRangeValue }
            .map { $0.start.seconds + $0.duration.seconds }
            .max() ?? 0
        let ahead = max(0, loadedEnd - (position.isFinite ? position : 0))
        let buffer = String(format: "前方 %.1f 秒 · %@", ahead, item.isPlaybackBufferEmpty ? "空" : "正常")

        let negotiated = (event?.indicatedBitrate ?? 0) / 1_000_000
        let actual = (event?.switchBitrate ?? 0) / 1_000_000
        let observed = (event?.observedBitrate ?? 0) / 1_000_000
        let transferred = event?.numberOfBytesTransferred ?? 0
        let requests = event?.numberOfMediaRequests ?? 0
        let stalls = event?.numberOfStalls ?? 0
        let dropped = event?.numberOfDroppedVideoFrames ?? 0

        return [
            MOMPlaybackStatRow(title: "片名", value: title),
            MOMPlaybackStatRow(title: "状态", value: status),
            MOMPlaybackStatRow(title: "位置 / 总时长", value: "\(timeText(position)) / \(timeText(duration))"),
            MOMPlaybackStatRow(title: "分辨率", value: resolution),
            MOMPlaybackStatRow(title: "帧率", value: fps > 0 ? String(format: "%.2f fps", fps) : "--"),
            MOMPlaybackStatRow(title: "文件码率", value: estimatedDataRate > 0 ? String(format: "%.0f kbps", estimatedDataRate / 1000) : "--"),
            MOMPlaybackStatRow(title: "缓冲健康", value: buffer),
            MOMPlaybackStatRow(title: "协商码率", value: negotiated > 0 ? String(format: "%.2f Mbps", negotiated) : "--"),
            MOMPlaybackStatRow(title: "实际播放码率", value: actual > 0 ? String(format: "%.2f Mbps", actual) : "--"),
            MOMPlaybackStatRow(title: "观测吞吐", value: observed > 0 ? String(format: "%.2f Mbps", observed) : "--"),
            MOMPlaybackStatRow(title: "已传输", value: ByteCountFormatter.string(fromByteCount: transferred, countStyle: .file)),
            MOMPlaybackStatRow(title: "分片请求", value: "\(requests)"),
            MOMPlaybackStatRow(title: "卡顿次数", value: "\(stalls)"),
            MOMPlaybackStatRow(title: "丢帧", value: "\(dropped)"),
            MOMPlaybackStatRow(title: "网速", value: speedText),
        ]
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}