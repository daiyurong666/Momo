import Foundation
import MOMSecurity
import UIKit
import SwiftSoup
import MOMDesign
import MOMGate

/// 宿主 htmlQuery：返回 `{ html, outerHtml, text, attrs, tag }` 数组，与 HGhubX QuickJS 宿主约定一致。
enum HubHTMLQuery {
    private static let lock = NSLock()
    private static var cache: [String: Document] = [:]
    private static var order: [String] = []

    static func query(html: String, selector: String) -> [[String: Any]] {
        guard !html.isEmpty, !selector.isEmpty else { return [] }
        let document: Document
        if let cached = cachedDocument(html) {
            document = cached
        } else if let parsed = try? SwiftSoup.parse(html) {
            storeDocument(parsed, key: html)
            document = parsed
        } else {
            return []
        }
        let elements = (try? document.select(selector)) ?? Elements()
        var out: [[String: Any]] = []
        out.reserveCapacity(elements.size())
        for element in elements {
            var attrs: [String: String] = [:]
            if let attributes = element.getAttributes() {
                for attr in attributes {
                    attrs[attr.getKey()] = attr.getValue()
                }
            }
            let text = (try? element.text()) ?? ""
            let inner = (try? element.html()) ?? ""
            let outer = (try? element.outerHtml()) ?? inner
            let tag = element.tagName()
            out.append([
                "html": inner,
                "outerHtml": outer,
                "text": text,
                "attrs": attrs,
                "tag": tag,
            ])
        }
        return out
    }

    private static func cachedDocument(_ html: String) -> Document? {
        lock.lock()
        defer { lock.unlock() }
        return cache[htmlKey(html)]
    }

    private static func storeDocument(_ document: Document, key html: String) {
        lock.lock()
        defer { lock.unlock() }
        let key = htmlKey(html)
        cache[key] = document
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > 6 {
            let oldest = order.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    private static func htmlKey(_ html: String) -> String {
        String(html.hashValue) + ":" + String(html.count)
    }
}

/// hub 独立封面缓存：与黄果/One/Jable 模块的图片缓存完全分离。
/// 缓存目录位于 `Application Support/MOMCache/<build+sourceHash>/HubCovers`，覆盖安装自动隔离。
/// 支持其他独立模块（例如 BOX）按 URL 前缀注册外部封面加载器，复用 Hub 的卡片与详情背景。
public final class HubImageLoader {
    public static let shared = HubImageLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let lock = NSLock()
    private var decryptConfigs: [SubscriptionPackage.Manifest.ImageDecrypt] = []
    private var externalLoaders: [(prefix: String, loader: @Sendable (String) async -> UIImage?)] = []
    private let diskDirectory: URL

    private init() {
        cache.countLimit = 260
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        configuration.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: configuration, delegate: MOMTrustedSessionDelegate.shared, delegateQueue: nil)
        diskDirectory = MOMCacheNamespace.supportDirectory("HubCovers")
    }

    /// 注册外部 URL 前缀加载器；命中前缀时不走 Hub 自身的 HTTP/解密链路。
    public func registerExternalLoader(prefix: String, loader: @escaping @Sendable (String) async -> UIImage?) {
        guard !prefix.isEmpty else { return }
        lock.lock()
        externalLoaders.removeAll { $0.prefix == prefix }
        externalLoaders.insert((prefix, loader), at: 0)
        lock.unlock()
    }

    private func externalLoader(for urlString: String) -> (@Sendable (String) async -> UIImage?)? {
        lock.lock()
        defer { lock.unlock() }
        return externalLoaders.first(where: { urlString.hasPrefix($0.prefix) })?.loader
    }

    func registerDecrypt(_ config: SubscriptionPackage.Manifest.ImageDecrypt?) {
        guard let config, let key = config.key, !key.isEmpty else { return }
        let algorithm = (config.algorithm ?? "aes").lowercased()
        guard algorithm.contains("aes") || algorithm.contains("xor") else { return }
        lock.lock()
        if !decryptConfigs.contains(where: {
            $0.algorithm == config.algorithm && $0.key == config.key && $0.iv == config.iv
                && $0.keyEncoding == config.keyEncoding && $0.offset == config.offset && $0.limit == config.limit
        }) {
            decryptConfigs.append(config)
        }
        lock.unlock()
    }

    private func decodeImage(_ data: Data) -> UIImage? {
        if let image = UIImage(data: data) { return image }
        lock.lock()
        let configs = decryptConfigs
        lock.unlock()
        for config in configs {
            guard let key = config.key, !key.isEmpty else { continue }
            let algorithm = (config.algorithm ?? "aes").lowercased()
            let plain: Data?
            if algorithm.contains("xor") {
                plain = HubCrypto.decryptXorImage(data, key: key, keyEncoding: config.keyEncoding, offset: config.offset, limit: config.limit)
            } else {
                plain = HubCrypto.decryptImage(data, key: key, iv: config.iv ?? "")
            }
            if let plain, let image = UIImage(data: plain) { return image }
        }
        return nil
    }

    private func diskPath(for urlString: String) -> URL {
        diskDirectory.appendingPathComponent(HubCrypto.sha256Hex(urlString) + ".img")
    }

    public func cachedImage(for urlString: String) -> UIImage? {
        cache.object(forKey: urlString as NSString)
    }

    public func loadImage(urlString: String, referer: String) async -> UIImage? {
        if let hit = cachedImage(for: urlString) { return hit }
        if let loader = externalLoader(for: urlString) {
            if let image = await loader(urlString) {
                cache.setObject(image, forKey: urlString as NSString)
                return image
            }
            return nil
        }
        let diskURL = diskPath(for: urlString)
        if let data = try? Data(contentsOf: diskURL), let image = decodeImage(data) {
            cache.setObject(image, forKey: urlString as NSString)
            return image
        }
        if urlString.hasPrefix("data:") {
            guard let comma = urlString.firstIndex(of: ","),
                  let data = HubCrypto.decodeFlexibleBase64(String(urlString[urlString.index(after: comma)...])),
                  let image = decodeImage(data) else { return nil }
            cache.setObject(image, forKey: urlString as NSString)
            try? data.write(to: diskURL, options: .atomic)
            return image
        }
        guard let url = URL(string: urlString), url.scheme == "http" || url.scheme == "https" else { return nil }
        var headers: [String: String] = [
            "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
            "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.6",
        ]
        if !referer.isEmpty { headers["Referer"] = referer }
        // API 域与图片 CDN 不同源时，带 API Referer 会被 CDN 403；首次失败后去掉 Referer 重试。
        var attempts: [[String: String]] = [headers]
        if !referer.isEmpty {
            var withoutReferer = headers
            withoutReferer.removeValue(forKey: "Referer")
            attempts.append(withoutReferer)
        }
        for attempt in attempts {
            do {
                let (data, response) = try await MOMDirectHTTP.fetchData(url: url, headers: attempt, timeout: 18)
                if (200...299).contains(response.statusCode), let image = decodeImage(data) {
                    cache.setObject(image, forKey: urlString as NSString)
                    try? data.write(to: diskURL, options: .atomic)
                    return image
                }
            } catch {
                // 部分封面域不走过门身份；退回普通 URLSession。
            }
        }
        let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
        for attempt in attempts {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue(ua, forHTTPHeaderField: "User-Agent")
            for (key, value) in attempt { request.setValue(value, forHTTPHeaderField: key) }
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let image = decodeImage(data) else { continue }
            cache.setObject(image, forKey: urlString as NSString)
            try? data.write(to: diskURL, options: .atomic)
            return image
        }
        return nil
    }
}