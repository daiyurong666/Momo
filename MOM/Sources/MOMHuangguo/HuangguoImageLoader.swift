import Foundation
import MOMCloud
import UIKit
import CryptoKit
import ImageIO
import MOMDesign

/// 黄果封面：远端字节可能是 AES-128-CBC 密文；读取后解密、内存 + 版本化磁盘缓存。
/// 与 5.1 `PeachPosterImageView` / `PeachHuangguoService.decodedCoverForProxyURL` 对齐。
final class HGImageLoader: @unchecked Sendable {
    static let shared = HGImageLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let folder: URL
    private let lock = NSLock()
    private var inflight: [String: Task<UIImage?, Never>] = [:]

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.urlCache = URLCache(
            memoryCapacity: 16 * 1024 * 1024,
            diskCapacity: 120 * 1024 * 1024,
            directory: MOMCacheNamespace.cacheDirectory("HuangguoURLCache")
        )
        session = URLSession(configuration: configuration)
        cache.countLimit = 240
        cache.totalCostLimit = 64 * 1024 * 1024

        // 版本化 Application Support 目录：覆盖安装自动换新目录，不再迁移旧版 Caches 封面。
        folder = MOMCacheNamespace.supportDirectory("HuangguoCovers")
    }

    /// 同步命中内存/持久盘，供图片视图初始化时直接拿到首帧，避免进入页面先闪占位。
    func cachedImage(for remote: String) -> UIImage? {
        let text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let cached = cache.object(forKey: text as NSString) { return cached }
        let file = folder.appendingPathComponent(Self.hash(text) + ".img")
        guard let data = try? Data(contentsOf: file), let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: text as NSString, cost: data.count)
        return image
    }

    func image(for remote: String) async -> UIImage? {
        let text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let cached = cache.object(forKey: text as NSString) { return cached }
        return await task(for: text).value
    }

    private func task(for text: String) -> Task<UIImage?, Never> {
        lock.lock()
        if let existing = inflight[text] {
            lock.unlock()
            return existing
        }
        let job: Task<UIImage?, Never> = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return nil }
            return await self.loadImage(text)
        }
        inflight[text] = job
        lock.unlock()
        Task { [weak self] in
            _ = await job.value
            self?.removeInflight(text)
        }
        return job
    }

    private func removeInflight(_ text: String) {
        lock.lock()
        inflight.removeValue(forKey: text)
        lock.unlock()
    }

    private func loadImage(_ text: String) async -> UIImage? {
        if let cached = cache.object(forKey: text as NSString) { return cached }
        let file = folder.appendingPathComponent(Self.hash(text) + ".img")
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
            cache.setObject(image, forKey: text as NSString, cost: data.count)
            return image
        }
        guard let url = HGService.shared.coverURL(text) else { return nil }
        var request = HGService.shared.coverRequest(for: url)
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

        if let decoded = await fetch(request: request) {
            cache.setObject(decoded.image, forKey: text as NSString, cost: decoded.data.count)
            try? decoded.data.write(to: file, options: .atomic)
            return decoded.image
        }
        // 主封面域 TLS/空缓存时，按 5.1 实测同路径镜像重试一次。
        if let host = url.host, let mirror = HGService.coverMirrorHost(host),
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.host = mirror
            if let mirrorURL = components.url {
                var mirrorRequest = HGService.shared.coverRequest(for: mirrorURL)
                mirrorRequest.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                if let decoded = await fetch(request: mirrorRequest) {
                    cache.setObject(decoded.image, forKey: text as NSString, cost: decoded.data.count)
                    try? decoded.data.write(to: file, options: .atomic)
                    return decoded.image
                }
            }
        }
        HGLog.write("封面不可用 \(url.host ?? "")\(url.path)")
        return nil
    }

    /// 并发预热封面并解密落盘：默认覆盖列表前 100 张，深浅模式切换/再次进入都直接命中磁盘缓存。
    func warm(_ remotes: [String], limit: Int = 100, concurrency: Int = 6) {
        var seen = Set<String>()
        let values = remotes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(limit)
        guard !values.isEmpty else { return }
        let list = Array(values)
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let limit = max(1, min(concurrency, 8))
            await withTaskGroup(of: Void.self) { group in
                var iterator = list.makeIterator()
                var active = 0
                while active < limit, let next = iterator.next() {
                    active += 1
                    group.addTask { _ = await self.image(for: next) }
                }
                while await group.next() != nil {
                    if let next = iterator.next() {
                        group.addTask { _ = await self.image(for: next) }
                    }
                }
            }
        }
    }

    private func fetch(request: URLRequest) async -> (image: UIImage, data: Data)? {
        var effectiveRequest = request
        if MOMCloudFeatureFlags.isEnabled(.images),
           let raw = request.url?.absoluteString,
           let proxied = MOMCloudImage.proxyURL(
                for: raw,
                maxPixel: nil,
                rawData: true,
                referer: request.value(forHTTPHeaderField: "Referer")
           ) {
            effectiveRequest.url = proxied
            effectiveRequest.timeoutInterval = 25
        }
        guard let (raw, response) = try? await session.data(for: effectiveRequest),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              !raw.isEmpty else { return nil }
        guard let plain = HGService.decryptedCoverData(raw),
              let decoded = Self.downsample(plain) else { return nil }
        return decoded
    }

    /// 3.5MB 的 1086×1448 PNG 直接进 UIImage 会占约 6MB 解码内存，
    /// 列表里十几张就会明显卡顿；统一压到 900px 的 JPEG 再进内存/磁盘缓存。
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

    private static func hash(_ text: String) -> String {
        // 忽略签名 query，保留 host + path 防止跨站同路径碰撞；版本目录负责升级隔离。
        let key: String
        if let url = URL(string: text), !url.path.isEmpty {
            key = (url.host?.lowercased() ?? "") + url.path
        } else {
            key = text
        }
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}