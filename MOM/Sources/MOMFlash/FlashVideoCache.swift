import AVFoundation
import UIKit
import MOMDesign

/// 快闪播放器预加载缓存。
///
/// 每一条使用独立 AVQueuePlayer + AVPlayerLooper，最多缓存当前条与前后各一条，
/// 进入前用 `preroll(atRate: 1)` 预读起播缓冲；滑走只暂停不销毁，回转直接继续。
/// 播放统一走 `automaticallyWaitsToMinimizeStalling = true` + `play()`，
/// 网络稍慢时由 AVPlayer 等待缓冲后自动起播，禁止强制跳过缓冲立即播放，
/// 否则首帧到达后播放器会直接卡死在 0 帧。
final class FlashVideoAssetCache: @unchecked Sendable {
    struct Playback {
        let asset: AVURLAsset
        let player: AVQueuePlayer
        let looper: AVPlayerLooper
    }

    static let shared = FlashVideoAssetCache()

    private let lock = NSLock()
    private var assets: [URL: AVURLAsset] = [:]
    private var playbacks: [URL: Playback] = [:]
    private var order: [URL] = []
    private var sizes: [URL: CGSize] = [:]
    private var prerolling: Set<URL> = []
    private var prerolled: Set<URL> = []
    private var prewarmMetadata: Set<URL> = []
    /// 当前条 + 前后各一条，避免四条同时抢带宽把正在播放的条目拖到卡首帧。
    private let maxPlaybacks = FlashPlaybackPolicy.maxCachedPlaybacks
    /// 短循环视频预读 4 秒缓冲，足够覆盖首段起播与网络抖动。
    private let forwardBufferSeconds = FlashPlaybackPolicy.forwardBufferSeconds

    private init() {}

    func asset(for url: URL) -> AVURLAsset {
        lock.lock()
        defer { lock.unlock() }
        if let cached = assets[url] { return cached }
        let asset = makeAsset(url)
        assets[url] = asset
        return asset
    }

    /// 取一条已预热的播放器；没有则当场创建并立即启动后台 preroll。
    /// 如果缓存实例已经 failed，会自动丢弃并重建，调用方拿到的永远是可播放的新实例。
    func playback(for url: URL) -> Playback {
        lock.lock()
        if let existing = playbacks[url] {
            if !isBroken(existing) {
                touchLocked(url)
                lock.unlock()
                startPrewarmIfNeeded(url)
                return existing
            }
            let old = removeLocked(url)
            lock.unlock()
            if let old { destroy(old) }
            MOMRuntimeLog.log("[Flash] 丢弃失败播放器 host=\(url.host ?? "-")")
            return createPlayback(for: url)
        }
        lock.unlock()
        return createPlayback(for: url)
    }

    /// 播放卡死或失败时强制重建一条全新播放器，旧实例立即停掉并释放。
    func reload(for url: URL) -> Playback {
        lock.lock()
        let old = removeLocked(url)
        lock.unlock()
        if let old { destroy(old) }
        return createPlayback(for: url)
    }

    func isPrewarmed(_ url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return prerolled.contains(url)
    }

    private func createPlayback(for url: URL) -> Playback {
        lock.lock()
        if let existing = playbacks[url] {
            touchLocked(url)
            lock.unlock()
            startPrewarmIfNeeded(url)
            return existing
        }
        let asset = assets[url] ?? makeAsset(url)
        assets[url] = asset
        let queue = AVQueuePlayer()
        // 必须等待缓冲：跳过缓冲检查的立即播放会让弱网下首帧出现后直接卡住。
        queue.automaticallyWaitsToMinimizeStalling = true
        queue.isMuted = true
        let template = AVPlayerItem(asset: asset)
        template.preferredForwardBufferDuration = forwardBufferSeconds
        template.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        let looper = AVPlayerLooper(player: queue, templateItem: template)
        let playback = Playback(asset: asset, player: queue, looper: looper)
        playbacks[url] = playback
        prerolled.remove(url)
        order.append(url)
        let evicted = trimLocked()
        lock.unlock()
        for old in evicted { destroy(old) }
        startPrewarmIfNeeded(url)
        return playback
    }

    private func isBroken(_ playback: Playback) -> Bool {
        if playback.player.status == .failed { return true }
        if let item = playback.player.currentItem, item.status == .failed { return true }
        if playback.player.currentItem == nil { return true }
        return false
    }

    private func touchLocked(_ url: URL) {
        if let index = order.firstIndex(of: url) {
            order.remove(at: index)
            order.append(url)
        } else {
            order.append(url)
        }
    }

    private func removeLocked(_ url: URL) -> Playback? {
        order.removeAll { $0 == url }
        prerolling.remove(url)
        prerolled.remove(url)
        return playbacks.removeValue(forKey: url)
    }

    private func destroy(_ playback: Playback) {
        playback.player.pause()
        playback.looper.disableLooping()
        playback.player.removeAllItems()
    }

    private func trimLocked() -> [Playback] {
        var removed: [Playback] = []
        while order.count > maxPlaybacks {
            let oldURL = order.removeFirst()
            if let old = playbacks.removeValue(forKey: oldURL) {
                prerolling.remove(oldURL)
                prerolled.remove(oldURL)
                removed.append(old)
            }
        }
        return removed
    }

    /// 预热当前条并提前准备上下相邻条目；不阻塞调用方。
    func prewarmNeighbors(in items: [FlashItem], around index: Int) {
        guard items.indices.contains(index) else { return }
        for offset in [-1, 0, 1] {
            let target = index + offset
            guard items.indices.contains(target) else { continue }
            let url = items[target].videoURL
            _ = playback(for: url)
            loadNaturalSizeIfNeeded(for: url)
        }
    }

    func pause(_ url: URL) {
        lock.lock()
        let playback = playbacks[url]
        lock.unlock()
        playback?.player.pause()
    }

    func storedSize(for url: URL) -> CGSize? {
        lock.lock()
        defer { lock.unlock() }
        return sizes[url]
    }

    /// 异步读取素材真实尺寸并写入缓存；同一 URL 只探测一次。
    @discardableResult
    func naturalSize(for url: URL, asset: AVURLAsset? = nil) async -> CGSize? {
        if let stored = storedSize(for: url) { return stored }
        let targetAsset = asset ?? self.asset(for: url)
        guard let track = try? await targetAsset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize) else { return nil }
        let transform = (try? await track.load(.preferredTransform)) ?? .identity
        let rotated = abs(transform.a) < 0.01 && abs(transform.d) < 0.01
        let w = rotated ? size.height : size.width
        let h = rotated ? size.width : size.height
        guard w > 0, h > 0 else { return nil }
        let result = CGSize(width: w, height: h)
        storeSize(result, for: url)
        return result
    }

    /// 同步临界区：避免在 async 上下文直接调用 NSLock.lock（Swift 6 视为错误）。
    private func storeSize(_ size: CGSize, for url: URL) {
        lock.lock()
        sizes[url] = size
        lock.unlock()
    }

    private func startPrewarmIfNeeded(_ url: URL) {
        lock.lock()
        guard !prerolling.contains(url), !prerolled.contains(url), let playback = playbacks[url] else {
            lock.unlock()
            return
        }
        prerolling.insert(url)
        lock.unlock()

        self.loadNaturalSizeIfNeeded(for: url)
        Task { @MainActor [weak self] in
            guard let self else { return }
            // AVPlayer 的 status / preroll 统一在主线程轮询，避免跨线程访问播放器；
            // 等 readyToPlay 后 prerollAtRate(1.0) 真正读首段，4 秒看门狗防失败条目堵队列。
            let deadline = Date().addingTimeInterval(4.0)
            var didPreroll = false
            var failed = false
            while Date() < deadline {
                let status = playback.player.status
                if status == .failed {
                    failed = true
                    break
                }
                if status == .readyToPlay {
                    playback.player.preroll(atRate: 1.0) { finished in
                        if !finished {
                            MOMRuntimeLog.log("[Flash] 预热预读未完成 host=\(url.host ?? "-")")
                        }
                    }
                    didPreroll = true
                    break
                }
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            self.finishPrewarm(url, success: didPreroll, playback: playback)
            if didPreroll {
                MOMRuntimeLog.log("[Flash] 预热完成 host=\(url.host ?? "-")")
            } else if failed {
                let reason = playback.player.error?.localizedDescription ?? "unknown"
                MOMRuntimeLog.log("[Flash] 预热失败 host=\(url.host ?? "-") error=\(reason)")
            } else {
                MOMRuntimeLog.log("[Flash] 预热等待超时 host=\(url.host ?? "-")")
            }
        }
    }

    private func finishPrewarm(_ url: URL, success: Bool, playback: Playback) {
        lock.lock()
        prerolling.remove(url)
        // 旧播放器被淘汰/同 URL 重建后，旧预热任务的回调不能把新实例误标成已预热。
        if success, let current = playbacks[url], current.player === playback.player {
            prerolled.insert(url)
        }
        lock.unlock()
    }

    private func loadNaturalSizeIfNeeded(for url: URL) {
        lock.lock()
        if prewarmMetadata.contains(url) || sizes[url] != nil {
            lock.unlock()
            return
        }
        prewarmMetadata.insert(url)
        let asset = assets[url] ?? makeAsset(url)
        assets[url] = asset
        lock.unlock()
        Task(priority: .utility) { [weak self] in
            _ = await self?.naturalSize(for: url, asset: asset)
        }
    }

    private func makeAsset(_ url: URL) -> AVURLAsset {
        AVURLAsset(
            url: url,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: false]
        )
    }
}

// MARK: - 缩略图首帧缓存
/// 列表刷新后缩略图常需等网络；这里提前把当前及相邻 3 条缩略图读入内存，
/// cell 还没成为 active 时也能直接展示封面，避免黑屏等待首帧。
final class FlashThumbnailCache: @unchecked Sendable {
    static let shared = FlashThumbnailCache()

    private let cache = NSCache<NSURL, UIImage>()
    private let lock = NSLock()
    private var inflight: Set<URL> = []
    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 18
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.urlCache = URLCache(
            memoryCapacity: 16 * 1024 * 1024,
            diskCapacity: 80 * 1024 * 1024,
            directory: MOMCacheNamespace.cacheDirectory("FlashThumbURLCache")
        )
        cfg.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: cfg)
        cache.countLimit = 120
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    func image(for url: URL?) -> UIImage? {
        guard let url else { return nil }
        return cache.object(forKey: url as NSURL)
    }

    @discardableResult
    func load(_ url: URL?) async -> UIImage? {
        guard let url else { return nil }
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        guard beginLoad(url) else {
            // 已在下载时短暂等待后读缓存，避免重复请求。
            try? await Task.sleep(nanoseconds: 80_000_000)
            return cache.object(forKey: url as NSURL)
        }
        defer { finishLoad(url) }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            let decoded = await Task.detached(priority: .utility) { UIImage(data: data) }.value
            if let decoded {
                cache.setObject(decoded, forKey: url as NSURL, cost: data.count)
            }
            return decoded
        } catch {
            return nil
        }
    }

    /// 同步临界区：async 方法内不能直接 NSLock.lock/unlock。
    private func beginLoad(_ url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !inflight.contains(url) else { return false }
        inflight.insert(url)
        return true
    }

    private func finishLoad(_ url: URL) {
        lock.lock()
        inflight.remove(url)
        lock.unlock()
    }

    func prefetchNeighbors(in items: [FlashItem], around index: Int) {
        guard items.indices.contains(index) else { return }
        for offset in [-1, 0, 1, 2] {
            let target = index + offset
            guard items.indices.contains(target), let url = items[target].thumbURL else { continue }
            if cache.object(forKey: url as NSURL) != nil { continue }
            Task.detached(priority: .utility) { [weak self] in
                _ = await self?.load(url)
            }
        }
    }
}
