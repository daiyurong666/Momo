import Foundation
import MOMCloud
import MOMDesign

/// 快闪冷启动预加载中心（仅 MOM-Cloud 开启时工作）：
/// 应用启动即并行拉取首批云端随机池并预热当前条与相邻两条视频、缩略图；
/// 用户首次进入快闪页时直取已到位的批次，不再等待一次完整网络往返。
@MainActor
public final class FlashPreloadCenter {
    public static let shared = FlashPreloadCenter()

    /// 预热窗口与快闪首屏保持一致。
    private static let limit = 24

    private var preloadTask: Task<[FlashItem]?, Never>?

    private init() {}

    /// 应用启动时调用；重复调用只复用同一在途任务。
    public func start() {
        guard MOMCloudFeatureFlags.isEnabled(.flash) else { return }
        guard preloadTask == nil else { return }
        preloadTask = Task { @MainActor in
            await Self.fetchAndWarm()
        }
    }

    /// 快闪列表刷新时取走预加载结果；若冷启动尚未触发则立即开始并按同一路径等待。
    func takePreloaded() async -> [FlashItem]? {
        if preloadTask == nil {
            start()
        }
        guard let task = preloadTask else { return nil }
        let items = await task.value
        preloadTask = nil
        if let items, !items.isEmpty {
            FlashVideoAssetCache.shared.prewarmNeighbors(in: items, around: 0)
            FlashThumbnailCache.shared.prefetchNeighbors(in: items, around: 0)
            return items
        }
        return nil
    }

    private static func fetchAndWarm() async -> [FlashItem]? {
        do {
            let batch = try await FlashCloudRandomService.fetch(limit: limit)
            let items = batch.items
            guard !items.isEmpty else { return nil }
            // 批次一到就预热首屏 3 条视频与缩略图，不等 SwiftUI 首帧 onAppear。
            FlashVideoAssetCache.shared.prewarmNeighbors(in: items, around: 0)
            FlashThumbnailCache.shared.prefetchNeighbors(in: items, around: 0)
            return items
        } catch is CancellationError {
            return nil
        } catch {
            return nil
        }
    }
}
