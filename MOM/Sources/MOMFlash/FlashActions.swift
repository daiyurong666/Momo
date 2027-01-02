import AVFoundation
import UIKit
import MOMDesign
import MOMGoSpeed

// MARK: - 原生振动反馈
/// 拖动进度条、滑动手势每跨过一档给一次 selection tick（棘轮感）
enum Haptics {
    private static let selection = UISelectionFeedbackGenerator()
    private static let impact = UIImpactFeedbackGenerator(style: .light)

    static func prepare() {
        selection.prepare()
        impact.prepare()
    }

    /// 棘轮：一格一响
    static func tick() {
        selection.selectionChanged()
        selection.prepare()
    }

    /// 按钮按下
    static func press() {
        impact.impactOccurred(intensity: 0.7)
        impact.prepare()
    }
}

// MARK: - 当前播放器定位
/// 快闪页面同一时间只有居中一条在播放，这里持有当前激活播放器的弱引用，
/// 识图时直接读取播放器的 currentTime，截取“用户按下识图时正在播放的那一帧”。
@MainActor
final class FlashPlaybackCenter {
    static let shared = FlashPlaybackCenter()

    private weak var activePlayer: AVPlayer?
    private var activeItemID: Int?

    private init() {}

    func activate(player: AVPlayer, itemID: Int) {
        activePlayer = player
        activeItemID = itemID
    }

    func deactivate(player: AVPlayer?, itemID: Int) {
        guard activeItemID == itemID else { return }
        if let player, activePlayer !== player { return }
        activePlayer = nil
        activeItemID = nil
    }

    func currentTime(for itemID: Int) -> Double? {
        guard activeItemID == itemID, let activePlayer else { return nil }
        let seconds = activePlayer.currentTime().seconds
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }
}

// MARK: - 下载与识图
enum FlashActionError: LocalizedError {
    case noFrame

    var errorDescription: String? {
        switch self {
        case .noFrame: return "取不到画面"
        }
    }
}

struct FlashRecognitionFrame {
    let image: UIImage
    let jpegData: Data
    let seconds: Double?
}

enum FlashActions {
    /// 所有快闪下载统一调用 GoSpeed，成片保存到本地 Documents/Downloads，不写入相册。
    @discardableResult
    static func downloadVideo(_ url: URL, preferredName: String? = nil, progress: (@MainActor @Sendable (Double) -> Void)? = nil) async throws -> URL {
        try await GoSpeedDownloadCenter.shared.download(
            url: url,
            headers: [
                "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1",
                "Accept": "*/*"
            ],
            fileName: preferredName,
            tag: "flash",
            progress: progress
        )
    }

    /// 识图：从本机播放的视频里截取指定时间点的真实画面（JPEG），
    /// 默认按当前播放器时间截帧，避免只截到视频第一帧。
    static func captureRecognitionFrame(_ url: URL, at seconds: Double? = nil) async -> FlashRecognitionFrame? {
        let target = max(0, seconds ?? 1.0)
        var frame = await generateFrame(url, at: target, tolerance: .zero)
        if frame == nil {
            frame = await generateFrame(
                url,
                at: target,
                tolerance: CMTime(seconds: 0.12, preferredTimescale: 600)
            )
        }
        guard let frame else { return nil }
        let image = UIImage(cgImage: frame)
        guard let data = image.jpegData(compressionQuality: 0.84), !data.isEmpty else { return nil }
        return FlashRecognitionFrame(image: image, jpegData: data, seconds: seconds)
    }

    /// 兼容旧入口：取当前时间帧（未提供时间时取 1 秒处）调用 avscan，返回识别出的番号列表。
    static func classify(_ url: URL, at seconds: Double? = nil) async -> [String] {
        guard let frame = await captureRecognitionFrame(url, at: seconds) else { return [] }
        let results = (try? await FlashAVScanClient.shared.search(imageData: frame.jpegData)) ?? []
        return results.map(\.videoCode)
    }

    /// 使用 AVAssetImageGenerator 精确抽帧：先按零误差定位当前播放时间，
    /// 个别远端资源在零误差下解码失败时再以 ±0.12 秒重试，仍然围绕当前播放位置而不是回退到首帧。
    private static func generateFrame(_ url: URL, at seconds: Double, tolerance: CMTime) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        if #available(iOS 16.0, *) {
            return try? await generator.image(at: time).image
        }

        return await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, image, _, _, _ in
                continuation.resume(returning: image)
            }
        }
    }
}
