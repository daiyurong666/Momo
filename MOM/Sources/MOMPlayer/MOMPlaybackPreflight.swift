import Foundation
import AVFoundation
import CoreVideo

/// 播放前进门：等播放器真正解出第一帧再让业务方弹出播放器页面，
/// 避免用户先看到一个黑屏 / 加载控制的播放器。
public enum MOMPlaybackPreflight {
    /// 静音预播放并轮询 `AVPlayerItemVideoOutput`，拿到第一帧返回 true。
    /// 失败或超时返回 false；调用方应留在详情页提示重试，而不是进入播放器。
    @MainActor
    public static func firstFrame(
        url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 8
    ) async -> Bool {
        let asset: AVURLAsset
        if headers.isEmpty {
            asset = AVURLAsset(url: url)
        } else {
            asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 2
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)

        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = true
        player.play()

        let deadline = Date().addingTimeInterval(max(1, timeout))
        defer {
            player.pause()
            player.replaceCurrentItem(with: nil)
            item.remove(output)
        }

        while Date() < deadline {
            if Task.isCancelled { return false }
            if item.status == .failed { return false }
            let time = item.currentTime()
            if output.hasNewPixelBuffer(forItemTime: time),
               output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil {
                return true
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        return false
    }
}