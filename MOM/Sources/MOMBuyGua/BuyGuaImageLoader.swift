import UIKit
import CryptoKit
import Foundation
import MOMDesign

/// 买瓜封面 / 正文图片加载器：
/// - 站点图片为 AES-128-CBC 加密 JPEG，经 `BuyGuaCrypto.decryptedImageData` 解密后再解码；
/// - 内存 NSCache + 版本化 Application Support 持久化磁盘缓存，忽略签名 query 但保留 host + path 与下采样尺寸；
/// - 同一封面并发请求合并；
/// - 列表加载后按 8 路并发预热全部当前页封面，正文长图按 1600px、封面按 720px 下采样。
public final class BuyGuaImageLoader: @unchecked Sendable {
    public static let shared = BuyGuaImageLoader()

    public static let coverPixel: CGFloat = 720
    public static let contentPixel: CGFloat = 1600

    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let diskFolder: URL

    private init() {
        cache.countLimit = 360
        cache.totalCostLimit = 128 * 1024 * 1024
        diskFolder = MOMCacheNamespace.supportDirectory("BuyGuaImages")
    }

    // MARK: 缓存键

    /// 同一封面的签名参数轮换时仍命中同一条目；保留 host + path，避免不同站点同路径串图。
    /// MOM-Cloud `/api/cover?url=...` 代理必须把目标 URL 纳入缓存键，否则所有云端图片会撞成同一张。
    private func canonicalKey(_ urlString: String) -> String {
        guard let url = URL(string: urlString), !url.path.isEmpty else { return urlString }
        let hostPath = (url.host?.lowercased() ?? "") + url.path
        if url.path == "/api/cover" || url.path == "/api/image" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let target = items.first(where: { $0.name.lowercased() == "url" })?.value ?? url.absoluteString
            return hostPath + "?" + target
        }
        return hostPath
    }

    private func memoryKey(_ urlString: String, _ maxPixel: CGFloat) -> String {
        "\(Int(maxPixel))|\(canonicalKey(urlString))"
    }

    private func diskURL(_ urlString: String, maxPixel: CGFloat) -> URL {
        let joined = "\(Int(maxPixel))|\(canonicalKey(urlString))"
        let digest = SHA256.hash(data: Data(joined.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return diskFolder.appendingPathComponent(name + ".jpg")
    }

    private func runningTask(_ key: String) -> Task<UIImage?, Never>? {
        lock.lock()
        defer { lock.unlock() }
        return inFlight[key]
    }

    private func setTask(_ task: Task<UIImage?, Never>?, for key: String) {
        lock.lock()
        if let task {
            inFlight[key] = task
        } else {
            inFlight.removeValue(forKey: key)
        }
        lock.unlock()
    }

    // MARK: 读取

    /// 同步读取：内存命中 immediate，磁盘命中按请求尺寸下采样后回填内存。
    public func cachedImage(for urlString: String, maxPixel: CGFloat = BuyGuaImageLoader.contentPixel) -> UIImage? {
        guard !urlString.isEmpty else { return nil }
        let key = memoryKey(urlString, maxPixel)
        if let hit = cache.object(forKey: key as NSString) { return hit }
        guard let data = try? Data(contentsOf: diskURL(urlString, maxPixel: maxPixel)), !data.isEmpty else { return nil }
        guard let image = Self.decode(data: data, maxPixel: maxPixel) else { return nil }
        cache.setObject(image, forKey: key as NSString, cost: data.count)
        return image
    }

    public func loadImage(urlString: String, maxPixel: CGFloat = BuyGuaImageLoader.contentPixel) async -> UIImage? {
        guard !urlString.isEmpty else { return nil }
        if let hit = cachedImage(for: urlString, maxPixel: maxPixel) { return hit }
        let key = memoryKey(urlString, maxPixel)
        if let running = runningTask(key) { return await running.value }

        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            do {
                let raw = try await BuyGuaService.shared.imageData(remoteURL: urlString)
                guard let plain = BuyGuaCrypto.decryptedImageData(raw), !plain.isEmpty else { return nil }
                guard let image = Self.decode(data: plain, maxPixel: maxPixel) else { return nil }
                let target = self.diskURL(urlString, maxPixel: maxPixel)
                try? plain.write(to: target, options: .atomic)
                self.cache.setObject(image, forKey: key as NSString, cost: plain.count)
                return image
            } catch {
                return nil
            }
        }
        setTask(task, for: key)
        let image = await task.value
        setTask(nil, for: key)
        return image
    }

    /// 并发预热一整页封面：上限 8 路，先完成先入内存，SwiftUI 卡片首帧即同步命中。
    public func prefetchCovers(_ urls: [String], maxPixel: CGFloat = BuyGuaImageLoader.coverPixel, concurrency: Int = 8) async {
        let unique = Array(NSOrderedSet(array: urls.filter { !$0.isEmpty })) as? [String] ?? urls
        guard !unique.isEmpty else { return }
        let limit = max(1, min(concurrency, 12))
        await withTaskGroup(of: Void.self) { group in
            var iterator = unique.makeIterator()
            for _ in 0..<limit {
                guard let next = iterator.next() else { break }
                group.addTask { _ = await self.loadImage(urlString: next, maxPixel: maxPixel) }
            }
            while await group.next() != nil {
                guard let next = iterator.next() else { continue }
                group.addTask { _ = await self.loadImage(urlString: next, maxPixel: maxPixel) }
            }
        }
    }

    public func clearMemory() {
        cache.removeAllObjects()
    }

    // MARK: 解码

    /// 对长图保比例下采样，返回可完整显示的整图（不裁切）。
    private static func decode(data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        return UIImage(data: data)
    }
}