import Foundation
import SwiftUI
import UIKit
import CryptoKit
import ImageIO
import MOMDesign
import MOMCloud
import MOMGate

// MARK: - 封面加载（内存缓存 + 版本化持久磁盘缓存 + 来源 Referer/UA + 过门 Cookie）

@MainActor
public final class JavImageLoader {
    public static let shared = JavImageLoader()

    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession
    private let folder: URL

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 18
        configuration.timeoutIntervalForResource = 30
        configuration.httpMaximumConnectionsPerHost = 12
        configuration.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 180 * 1024 * 1024,
            directory: MOMCacheNamespace.cacheDirectory("JavURLCache")
        )
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: configuration)
        cache.countLimit = 240
        cache.totalCostLimit = 64 * 1024 * 1024

        // Application Support 版本命名空间：覆盖安装自动隔离旧封面，不会被旧缓存压住新封面。
        folder = MOMCacheNamespace.supportDirectory("JavCovers")
    }

    /// 稳定键：普通 CDN 封面的签名 query 轮换不影响命中；host + path 避免跨站同路径碰撞。
    /// MOM-Cloud 的 `/api/cover?url=...` 代理把真实图片放在 query 的 `url` 参数里，
    /// 如果仍按 host+path 建键，所有云端封面/剧照都会撞到同一条缓存；因此代理地址必须把目标 URL 纳入键。
    nonisolated public static func canonicalCacheKey(for urlString: String) -> String {
        guard let url = URL(string: urlString), !url.path.isEmpty else { return urlString }
        let host = url.host?.lowercased() ?? ""
        let path = url.path
        if path == "/api/cover" || path == "/api/image" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let target = items.first(where: { $0.name.lowercased() == "url" })?.value ?? url.absoluteString
            return host + path + "?" + target
        }
        return host + path
    }

    private func cacheKey(for urlString: String) -> String {
        Self.canonicalCacheKey(for: urlString)
    }

    /// 云端图片代理地址里携带了原图 URL：代理 7 秒未返回时并行走原图直连，避免封面被代理慢请求拖住。
    nonisolated private static func directImageSource(from proxyURL: URL) -> URL? {
        guard proxyURL.path == "/api/cover" || proxyURL.path == "/api/image" else { return nil }
        let items = URLComponents(url: proxyURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let target = items.first(where: { $0.name.lowercased() == "url" })?.value ?? ""
        guard let targetURL = URL(string: target),
              let scheme = targetURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return targetURL
    }

    /// 同步命中内存或持久磁盘：二次进入列表 / 详情背景时直接返回首帧，不触发网络。
    public func cachedImage(for urlString: String) -> UIImage? {
        let key = cacheKey(for: urlString) as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let disk = loadDisk(urlString) else { return nil }
        cache.setObject(disk.image, forKey: key, cost: disk.data.count)
        return disk.image
    }

    public func loadImage(urlString: String, headers: [String: String]) async -> UIImage? {
        if let cached = cachedImage(for: urlString) { return cached }
        let flightKey = cacheKey(for: urlString)
        if let running = inFlight[flightKey] {
            return await running.value
        }
        guard let url = URL(string: urlString) else { return nil }
        let disk = diskURL(for: urlString)
        let referer = headers["Referer"] ?? headers["referer"] ?? headers["referer"] ?? ""
        let proxiedString = MOMCloudImage.proxyURLString(
            for: urlString,
            maxPixel: 900,
            referer: referer.isEmpty ? nil : referer
        )
        let useCloudProxy = proxiedString != urlString
        let requestURL = URL(string: proxiedString) ?? url
        let directFallback = useCloudProxy ? url : Self.directImageSource(from: requestURL)
        // 主线程一次性取好过门 Cookie 直连头，再进入并发子任务，避免跨 actor 访问凭据库。
        let directHeaders = headersWithGateCookies(headers, url: url)
        let fallbackHeaders: [String: String] = {
            guard let directFallback else { return directHeaders }
            return headersWithGateCookies(headers, url: directFallback)
        }()
        let task = Task<UIImage?, Never> { [session] in
            // 云端图片代理（3 秒）与原图直连（9 秒）并行竞速，任一成功即返回；
            // 云代理冷/慢时直连直接兜底，避免封面逐个等代理超时后再串行重试。
            var attempts: [(url: URL, proxied: Bool, timeout: TimeInterval, headers: [String: String])] = []
            if useCloudProxy {
                attempts = [(requestURL, true, 3, [:]), (url, false, 9, directHeaders)]
            } else if let directFallback {
                attempts = [(requestURL, true, 3, [:]), (directFallback, false, 9, fallbackHeaders)]
            } else {
                attempts = [(url, false, 9, directHeaders)]
            }
            let result: (image: UIImage, data: Data)? = await withTaskGroup(of: (UIImage, Data)?.self) { group in
                for attempt in attempts {
                    group.addTask { [session] in
                        var request = URLRequest(url: attempt.url)
                        request.timeoutInterval = attempt.timeout
                        if !attempt.proxied {
                            for (key, value) in attempt.headers { request.setValue(value, forHTTPHeaderField: key) }
                        } else {
                            request.setValue("image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                        }
                        do {
                            let (data, response) = try await session.data(for: request)
                            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
                            // 解码 / 900px 重编码放在后台线程完成，避免多路预取阻塞主线程。
                            return await Task.detached(priority: .utility) {
                                Self.downsample(data, maxPixel: 900, destination: disk)
                            }.value
                        } catch {
                            return nil
                        }
                    }
                }
                for await candidate in group {
                    guard let candidate else { continue }
                    group.cancelAll()
                    return candidate
                }
                return nil
            }
            guard let result else { return nil }
            self.store(result.image, key: urlString, data: result.data, alreadyOnDisk: true)
            return result.image
        }
        inFlight[flightKey] = task
        let image = await task.value
        inFlight.removeValue(forKey: flightKey)
        return image
    }

    /// 封面 CDN 与主站共享同一批过门 Cookie；静态子域只拿到主站凭据时显式补一份。
    private func headersWithGateCookies(_ headers: [String: String], url: URL) -> [String: String] {
        var merged = headers
        let host = url.host?.lowercased() ?? ""
        if merged["Cookie"] == nil {
            var cookie = MOMGateCredentialVault.shared.cookieHeader(forHost: host)
            if (cookie?.isEmpty ?? true), host == "javranking.cc" || host.hasSuffix(".javranking.cc") {
                cookie = MOMGateCredentialVault.shared.cookieHeader(forHost: "javranking.cc")
            }
            if let cookie, !cookie.isEmpty {
                merged["Cookie"] = cookie
            }
        }
        if merged["User-Agent"] == nil || merged["User-Agent"]?.isEmpty == true {
            merged["User-Agent"] = MOMGateCredentialVault.shared.userAgent(forHost: "javranking.cc")
        }
        return merged
    }

    /// 预取列表前 100 张封面：并发 16 路（真网 100 张抽测首屏 20 张 2.0s、p50 0.98s），结果写内存 + 版本化 Application Support；
    /// 与当前可见 JavCoverImage 的 inflight 请求自动合并，不重复下载。
    public func prefetch(_ urlStrings: [String], source: JavSourceKind, concurrency: Int = 16) {
        var seen = Set<String>()
        let targets = urlStrings
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(100)
        let list = Array(targets)
        guard !list.isEmpty else { return }
        let headers = JavService.shared.coverHeaders(for: source)
        Task { [weak self] in
            guard let self else { return }
            let limit = max(1, min(concurrency, 16))
            await withTaskGroup(of: Void.self) { group in
                var iterator = list.makeIterator()
                var active = 0
                while active < limit, let next = iterator.next() {
                    active += 1
                    group.addTask { [weak self] in
                        _ = await self?.loadImage(urlString: next, headers: headers)
                    }
                }
                while await group.next() != nil {
                    if let next = iterator.next() {
                        group.addTask { [weak self] in
                            _ = await self?.loadImage(urlString: next, headers: headers)
                        }
                    }
                }
            }
        }
    }

    nonisolated private static func downsample(_ data: Data, maxPixel: CGFloat, destination: URL?) -> (image: UIImage, data: Data)? {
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
        let encoded = image.jpegData(compressionQuality: 0.82) ?? data
        if let destination {
            try? encoded.write(to: destination, options: .atomic)
        }
        return (image, encoded)
    }

    private func store(_ image: UIImage, key: String, data: Data, alreadyOnDisk: Bool = false) {
        cache.setObject(image, forKey: cacheKey(for: key) as NSString, cost: data.count)
        if !alreadyOnDisk { saveDisk(data, key: key) }
    }

    public func clearMemory() {
        cache.removeAllObjects()
    }

    // MARK: - 持久封面

    private func diskURL(for urlString: String) -> URL? {
        guard URL(string: urlString) != nil else { return nil }
        let canonical = cacheKey(for: urlString)
        let digest = SHA256.hash(data: Data(canonical.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".img")
    }

    private func loadDisk(_ urlString: String) -> (image: UIImage, data: Data)? {
        guard let file = diskURL(for: urlString),
              let data = try? Data(contentsOf: file),
              let image = UIImage(data: data) else { return nil }
        return (image, data)
    }

    private func saveDisk(_ data: Data, key: String) {
        guard let file = diskURL(for: key) else { return }
        try? data.write(to: file, options: .atomic)
    }
}

public struct JavCoverImage: View {
    public let urlString: String
    public let source: JavSourceKind
    public var contentMode: ContentMode = .fill
    /// true：按原图宽高比自适应（横版横版、竖版竖版），不裁切；高度由列宽 × 原图比例决定。
    public var adaptsToOriginalAspect: Bool = false
    /// 原图尚未解码时的占位比例，加载完成后自动切换为真实宽高比。
    public var fallbackAspectRatio: CGFloat = 4.0 / 3.0

    @AppStorage("mom.privacyMode") private var privacyMode = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var failed = false

    public init(
        urlString: String,
        source: JavSourceKind,
        contentMode: ContentMode = .fill,
        adaptsToOriginalAspect: Bool = false,
        fallbackAspectRatio: CGFloat = 4.0 / 3.0
    ) {
        self.urlString = urlString
        self.source = source
        self.contentMode = contentMode
        self.adaptsToOriginalAspect = adaptsToOriginalAspect
        self.fallbackAspectRatio = fallbackAspectRatio
        self._image = State(initialValue: JavImageLoader.shared.cachedImage(for: urlString))
    }

    private var resolvedAspectRatio: CGFloat {
        guard let image, image.size.width > 0, image.size.height > 0 else {
            return fallbackAspectRatio > 0 ? fallbackAspectRatio : 4.0 / 3.0
        }
        return image.size.width / image.size.height
    }

    private var coverStack: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: adaptsToOriginalAspect ? .fit : contentMode)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blur(radius: privacyMode ? 22 : 0)
                    .animation(Motion.control, value: privacyMode)
            } else if failed {
                Image(systemName: "photo")
                    .font(.title3)
                    .foregroundStyle(TextColor.secondary)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(TextColor.secondary)
            }
            if privacyMode, image != nil {
                PrivacyLockOverlay(maxSize: 40)
            }
        }
    }

    public var body: some View {
        Group {
            if adaptsToOriginalAspect {
                coverStack.aspectRatio(resolvedAspectRatio, contentMode: .fit)
            } else {
                coverStack
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : Motion.coverRatio, value: resolvedAspectRatio)
        .task(id: urlString) {
            if let cached = JavImageLoader.shared.cachedImage(for: urlString) {
                image = cached
                failed = false
                return
            }
            image = nil
            failed = false
            let headers = await MainActor.run { JavService.shared.coverHeaders(for: source) }
            let loaded = await JavImageLoader.shared.loadImage(urlString: urlString, headers: headers)
            guard !Task.isCancelled else { return }
            if let loaded {
                image = loaded
                failed = false
            } else {
                failed = true
            }
        }
    }
}