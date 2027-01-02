import Foundation
import MOMCloud
import UIKit
import CryptoKit
import ImageIO
import MOMDesign

/// 图片加载不依赖 SwiftUI AsyncImage：显式 UA/Referer、内存 + 版本化持久磁盘缓存、多域名并发竞速。
/// 封面写入 `Application Support/MOMCache/<build+sourceHash>/OneCovers`，覆盖安装自动隔离。
///
/// 速度优化：
/// - 每个候选地址同时竞速「MOM-Cloud 图片代理（3 秒超时）」与「原图直连（9 秒超时）」，
///   任一成功即返回并取消另一条，云端代理慢/冷启动时不会拖住整个列表封面；
/// - 同一张图只并发 2 个候选镜像，避免弱网下把多张 1MB 原图同时拉满；
/// - 解码/缩图/JPEG 重编码全部在后台线程完成，内存与磁盘缓存供二次进入直接命中。
final class OneImageLoader: @unchecked Sendable {
    static let shared = OneImageLoader()

    private let cache = NSCache<NSURL, UIImage>()
    private let lock = NSLock()
    private var inflight: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession
    private let trustDelegate = OneMediaTrustDelegate()
    private let folder: URL

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 16
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 180 * 1024 * 1024,
            directory: MOMCacheNamespace.cacheDirectory("OneURLCache")
        )
        configuration.httpAdditionalHeaders = [
            "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
            "User-Agent": OneEffectiveConfig.builtinUserAgent,
            "Referer": "https://api.em1oifd0.com/",
        ]
        session = URLSession(
            configuration: configuration,
            delegate: trustDelegate,
            delegateQueue: nil
        )
        cache.countLimit = 240
        cache.totalCostLimit = 72 * 1024 * 1024
        folder = MOMCacheNamespace.supportDirectory("OneCovers")
    }

    /// 同步命中内存/持久盘，供图片视图初始化时直接拿到首帧。
    func cachedImage(for urls: [URL]) -> UIImage? {
        for url in urls {
            if let cached = cache.object(forKey: url as NSURL) { return cached }
            if let cached = loadDisk(url) {
                cache.setObject(cached.image, forKey: url as NSURL, cost: cached.data.count)
                return cached.image
            }
        }
        return nil
    }

    func image(for urls: [URL]) async -> UIImage? {
        guard !urls.isEmpty else { return nil }

        // 同一张封面会同时带 HTTP 镜像和 HTTPS 自签域名。HTTP 镜像能直出时
        // 优先走它，避免 iOS 对 Volcengine 自签 CA 直接报 -1200。
        let ordered = urls.sorted { lhs, rhs in
            let left = lhs.scheme?.lowercased() == "http" ? 0 : 1
            let right = rhs.scheme?.lowercased() == "http" ? 0 : 1
            return left < right
        }

        for url in ordered {
            if let cached = cache.object(forKey: url as NSURL) {
                return cached
            }
            if let cached = loadDisk(url) {
                cache.setObject(cached.image, forKey: url as NSURL, cost: cached.data.count)
                return cached.image
            }
        }

        let candidates = Array(ordered.prefix(8))
        var cursor = 0
        while cursor < candidates.count {
            if Task.isCancelled { return nil }
            let batch = Array(candidates[cursor..<min(cursor + 2, candidates.count)])
            if let image = await firstAvailable(batch) {
                return image
            }
            cursor += batch.count
        }
        return nil
    }

    private func firstAvailable(_ urls: [URL]) async -> UIImage? {
        guard !urls.isEmpty else { return nil }
        return await withTaskGroup(of: UIImage?.self) { group in
            for url in urls {
                let job = task(for: url)
                group.addTask { await job.value }
            }
            for await image in group {
                guard let image else { continue }
                group.cancelAll()
                return image
            }
            return nil
        }
    }

    private func task(for url: URL) -> Task<UIImage?, Never> {
        lock.lock()
        if let existing = inflight[url] {
            lock.unlock()
            return existing
        }
        let job: Task<UIImage?, Never> = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return nil }
            return await self.loadOne(url)
        }
        inflight[url] = job
        lock.unlock()

        Task { [weak self] in
            _ = await job.value
            self?.removeInflight(url)
        }
        return job
    }

    private func removeInflight(_ url: URL) {
        lock.lock()
        inflight.removeValue(forKey: url)
        lock.unlock()
    }

    private func loadOne(_ url: URL) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) {
            return cached
        }
        if let cached = loadDisk(url) {
            cache.setObject(cached.image, forKey: url as NSURL, cost: cached.data.count)
            return cached.image
        }
        guard let data = await fetchData(url),
              let decoded = Self.downsample(data) else { return nil }
        cache.setObject(decoded.image, forKey: url as NSURL, cost: decoded.data.count)
        saveDisk(decoded.data, for: url)
        return decoded.image
    }

    /// 云端图片代理与原图直连并行走：任一成功立即返回，代理慢时由直连兜底。
    private func fetchData(_ url: URL) async -> Data? {
        let referer = url.scheme != nil && url.host != nil
            ? "\(url.scheme ?? "https")://\(url.host ?? "")/"
            : nil
        let proxied = MOMCloudImage.proxyURL(
            for: url.absoluteString,
            maxPixel: 720,
            referer: referer
        )
        var targets: [(URL, TimeInterval)] = []
        if let proxied, proxied != url {
            targets.append((proxied, 3.0))
        }
        targets.append((url, 9.0))
        return await withTaskGroup(of: Data?.self) { group in
            for (target, timeout) in targets {
                group.addTask { [session] in
                    await Self.fetchOnce(session: session, url: target, timeout: timeout)
                }
            }
            for await data in group {
                guard let data, !data.isEmpty else { continue }
                group.cancelAll()
                return data
            }
            return nil
        }
    }

    private nonisolated static func fetchOnce(session: URLSession, url: URL, timeout: TimeInterval) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .returnCacheDataElseLoad
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  !data.isEmpty else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                OneRuntimeLog.write("封面失败 HTTP \(code) \(url.absoluteString)")
                return nil
            }
            return data
        } catch {
            if (error as? URLError)?.code == .cancelled { return nil }
            let ns = error as NSError
            let underlying = (ns.userInfo[NSUnderlyingErrorKey] as? NSError)
                .map { "\($0.domain)/\($0.code)" } ?? "-"
            OneRuntimeLog.write("封面失败 \(url.absoluteString)：\(error.localizedDescription) code=\(ns.code) underlying=\(underlying)")
            return nil
        }
    }

    /// 静默预热：按有限并发批量拉取多候选 URL 列表，结果写入内存 + 持久盘缓存。
    /// 进入 One 模块 / 专区返回首页前先调用，卡片出现时 `cachedImage(for:)` 可直接命中首帧。
    func prefetch(_ urlLists: [[URL]], concurrency: Int = 10) async {
        let targets = urlLists.filter { !$0.isEmpty }
        guard !targets.isEmpty else { return }
        let limit = max(1, min(concurrency, 12))
        await withTaskGroup(of: Void.self) { group in
            var iterator = targets.makeIterator()
            var active = 0
            while active < limit, let next = iterator.next() {
                active += 1
                group.addTask { [weak self] in
                    _ = await self?.image(for: next)
                }
            }
            while await group.next() != nil {
                if let next = iterator.next() {
                    group.addTask { [weak self] in
                        _ = await self?.image(for: next)
                    }
                }
            }
        }
    }

    // MARK: - 持久封面

    private func diskURL(for url: URL) -> URL {
        // 忽略签名 query，保留 host + path 防止不同站点同路径碰撞；版本命名空间负责升级隔离。
        let canonical = url.path.isEmpty ? url.absoluteString : ((url.host?.lowercased() ?? "") + url.path)
        let digest = SHA256.hash(data: Data(canonical.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".img")
    }

    private func loadDisk(_ url: URL) -> (image: UIImage, data: Data)? {
        let file = diskURL(for: url)
        guard let data = try? Data(contentsOf: file), let image = UIImage(data: data) else { return nil }
        return (image, data)
    }

    private func saveDisk(_ data: Data, for url: URL) {
        try? data.write(to: diskURL(for: url), options: .atomic)
    }

    /// 列表封面只需要屏幕尺寸；原图 1MB+ webp 直接解码会占大量内存，
    /// 统一压到 900px JPEG，磁盘缓存也随之变小。
    private static func downsample(_ data: Data, maxPixel: CGFloat = 900) -> (image: UIImage, data: Data)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            guard let image = UIImage(data: data) else { return nil }
            return (image, data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            guard let image = UIImage(data: data) else { return nil }
            return (image, data)
        }
        let image = UIImage(cgImage: cg)
        guard let encoded = image.jpegData(compressionQuality: 0.82) else {
            return (image, data)
        }
        return (image, encoded)
    }
}
