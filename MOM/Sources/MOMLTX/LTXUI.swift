import SwiftUI
import UIKit
import ImageIO
import CryptoKit
import MOMCloud
import MOMDesign

// MARK: - 封面缓存（内存 + 持久盘 + 云端/直连竞速 + 后台缩图）

/// LTX 封面加载：
/// - MOM-Cloud 开启时把 MOM-Cloud 图片代理（3 秒）与原图直连（9 秒）并行竞速，
///   任一成功立即返回，云代理冷启动/超时不再拖住整页封面；
/// - 解码与 900px 缩图在后台线程完成，结果写内存 + Application Support 持久盘；
/// - 预取按有限并发批量执行并合并同 URL 在途请求。
@MainActor
final class LTXCoverCache {
    static let shared = LTXCoverCache()
    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let folder: URL
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    private init() {
        cache.countLimit = 500
        cache.totalCostLimit = 96 * 1024 * 1024
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 16
        config.httpMaximumConnectionsPerHost = 8
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache(
            memoryCapacity: 24 * 1024 * 1024,
            diskCapacity: 160 * 1024 * 1024,
            directory: MOMCacheNamespace.cacheDirectory("LTXURLCache")
        )
        session = LTXProxySupport.makeSession(configuration: config)
        folder = MOMCacheNamespace.supportDirectory("LTXCovers")
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private func normalized(_ urlString: String) -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !LTXCoverURL.isPlaceholder(trimmed) else { return nil }
        return trimmed
    }

    func cached(_ urlString: String) -> UIImage? {
        guard let key = normalized(urlString) else { return nil }
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if let disk = loadDisk(key) {
            cache.setObject(disk.image, forKey: key as NSString, cost: disk.data.count)
            return disk.image
        }
        return nil
    }

    func load(_ urlString: String, userAgent: String = LTXClient.defaultUserAgent) async -> UIImage? {
        guard let key = normalized(urlString) else { return nil }
        if let hit = cached(key) { return hit }
        if let running = inFlight[key] { return await running.value }

        guard let url = URL(string: key) else { return nil }
        let disk = diskURL(key)
        let referer = "https://ltxlib.dpdns.org/"
        let proxied = MOMCloudImage.proxyURLString(for: key, maxPixel: 800, referer: referer)
        var attempts: [(URL, Bool, TimeInterval)] = []
        if let proxyURL = URL(string: proxied), proxied != key {
            attempts.append((proxyURL, true, 3.0))
        }
        attempts.append((url, false, 9.0))

        let job = Task<UIImage?, Never> { [session] in
            let result: (image: UIImage, data: Data)? = await withTaskGroup(of: (UIImage, Data)?.self) { group in
                for (target, isProxy, timeout) in attempts {
                    group.addTask { [session] in
                        var request = URLRequest(url: target)
                        request.timeoutInterval = timeout
                        request.cachePolicy = .returnCacheDataElseLoad
                        if isProxy {
                            request.setValue("image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                        } else {
                            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                            request.setValue(referer, forHTTPHeaderField: "Referer")
                            request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                        }
                        do {
                            let (data, response) = try await session.data(for: request)
                            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
                            return await Task.detached(priority: .utility) {
                                Self.downsample(data, destination: disk)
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
            if let result {
                try? result.data.write(to: disk, options: .atomic)
                return result.image
            }
            return nil
        }
        inFlight[key] = job
        let image = await job.value
        inFlight.removeValue(forKey: key)
        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            cache.setObject(image, forKey: key as NSString, cost: cost)
        }
        return image
    }

    func prefetch(_ urls: [String]) {
        var seen = Set<String>()
        let unique = urls.compactMap { normalized($0) }
            .filter { seen.insert($0).inserted }
            .prefix(100)
        let list = Array(unique)
        guard !list.isEmpty else { return }
        Task(priority: .utility) { @MainActor in
            let limit = 8
            await withTaskGroup(of: Void.self) { group in
                var iterator = list.makeIterator()
                var active = 0
                while active < limit, let next = iterator.next() {
                    active += 1
                    group.addTask { @MainActor in _ = await self.load(next) }
                }
                while await group.next() != nil {
                    if let next = iterator.next() {
                        group.addTask { @MainActor in _ = await self.load(next) }
                    }
                }
            }
        }
    }

    // MARK: 持久封面

    private func diskURL(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".img")
    }

    private func loadDisk(_ key: String) -> (image: UIImage, data: Data)? {
        let file = diskURL(key)
        guard let data = try? Data(contentsOf: file), let image = UIImage(data: data) else { return nil }
        return (image, data)
    }

    nonisolated private static func downsample(_ data: Data, destination: URL) -> (image: UIImage, data: Data)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            guard let image = UIImage(data: data) else { return nil }
            return (image, data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 900,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            guard let image = UIImage(data: data) else { return nil }
            return (image, data)
        }
        let image = UIImage(cgImage: cg)
        guard let encoded = image.jpegData(compressionQuality: 0.82) else { return (image, data) }
        return (image, encoded)
    }
}

/// LTX 封面：列宽 / 详情页宽度随屏幕自适应，高度严格按原图宽高比（横版即横版，竖版即竖版）；
/// 首次载入后以弹簧动画切换至原图比例。
struct LTXCoverImage: View {
    let urlString: String
    var fallbackAspectRatio: CGFloat = 3.0 / 4.0
    /// 列表封面传入固定比例（LTX 站内 800×536 横版 ≈ 3:2），避免从加载占位切换到原图时
    /// 卡片高度突变造成比例失常、圆角错位与整页跳动；nil 时才按原图动态比例显示。
    var fixedAspectRatio: CGFloat? = nil
    var privacyBlurEnabled: Bool = true
    var reloadToken: Int = 0
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var image: UIImage?
    @State private var failed = false

    init(
        urlString: String,
        fallbackAspectRatio: CGFloat = 3.0 / 4.0,
        fixedAspectRatio: CGFloat? = nil,
        privacyBlurEnabled: Bool = true,
        reloadToken: Int = 0
    ) {
        self.urlString = urlString
        self.fallbackAspectRatio = fallbackAspectRatio
        self.fixedAspectRatio = fixedAspectRatio
        self.privacyBlurEnabled = privacyBlurEnabled
        self.reloadToken = reloadToken
        let sanitized = LTXCoverURL.isPlaceholder(urlString) ? "" : urlString
        self._image = State(initialValue: LTXCoverCache.shared.cached(sanitized))
    }

    private var sanitizedURLString: String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !LTXCoverURL.isPlaceholder(trimmed) else { return "" }
        return trimmed
    }

    private var resolvedAspect: CGFloat {
        if let fixedAspectRatio, fixedAspectRatio > 0 { return fixedAspectRatio }
        if let image, image.size.width > 0, image.size.height > 0 {
            return image.size.width / image.size.height
        }
        return fallbackAspectRatio > 0 ? fallbackAspectRatio : 3.0 / 4.0
    }

    private var hasURL: Bool {
        !sanitizedURLString.isEmpty
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.primary.opacity(0.06)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .blur(radius: privacyBlurEnabled && privacyMode ? 22 : 0)
                        .animation(Motion.control, value: privacyMode)
                } else if failed || !hasURL {
                    VStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.title3)
                        Text("暂无封面")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.secondary)
                }
                if privacyBlurEnabled, privacyMode, image != nil {
                    PrivacyLockOverlay(maxSize: 44)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .aspectRatio(resolvedAspect, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipped()
        .animation(fixedAspectRatio == nil && !reduceMotion ? Motion.coverRatio : nil, value: resolvedAspect)
        .task(id: "\(sanitizedURLString)#\(reloadToken)") {
            let target = sanitizedURLString
            if let cached = LTXCoverCache.shared.cached(target) {
                image = cached
                failed = false
                return
            }
            image = nil
            failed = target.isEmpty
            guard !target.isEmpty else { return }
            let loaded = await LTXCoverCache.shared.load(target)
            guard !Task.isCancelled else { return }
            if let loaded {
                image = loaded
                failed = false
            } else {
                image = nil
                failed = true
            }
        }
    }
}

// MARK: - 详情页封面高斯模糊背景

struct LTXCoverBackdrop: View {
    let urlString: String
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?

    init(urlString: String) {
        self.urlString = urlString
        self._image = State(initialValue: LTXCoverCache.shared.cached(urlString))
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(.systemBackground)
                if let image, !privacyMode {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .blur(radius: 42, opaque: true)
                        .scaleEffect(1.12)
                } else if !urlString.isEmpty && !privacyMode {
                    LinearGradient(
                        colors: [Brand.accent.opacity(0.22), Color(.systemBackground)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
                Color(.systemBackground)
                    .opacity(image == nil ? 0.55 : 0.50)
                LinearGradient(
                    colors: [Color.black.opacity(0.18), Color(.systemBackground).opacity(0.72)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task(id: urlString) {
            guard !urlString.isEmpty else { image = nil; return }
            if let cached = LTXCoverCache.shared.cached(urlString) {
                image = cached
                return
            }
            let loaded = await LTXCoverCache.shared.load(urlString)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

struct LTXBadge: View {
    let text: String
    let foreground: Color
    let background: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(background, in: Capsule())
            .fixedSize()
    }
}

// MARK: - 按压反馈

struct LTXCardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? Motion.pressScale : 1))
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
    }
}

struct LTXIconButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.9 : 1))
            .opacity(configuration.isPressed ? 0.65 : 1)
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
    }
}

struct LTXPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Brand.onAccentControl)
            .padding(.horizontal, Space.lg)
            .frame(minHeight: 44)
            .background(Brand.accentControl, in: Capsule())
            .opacity(configuration.isPressed ? 0.86 : 1)
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? Motion.pressScale : 1))
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
    }
}

struct LTXSecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, Space.lg)
            .frame(minHeight: 44)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(LineColor.hairline, lineWidth: 1)
            }
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? Motion.pressScale : 1))
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
    }
}