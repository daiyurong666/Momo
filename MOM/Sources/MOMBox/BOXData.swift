import Foundation
import UIKit
import MOMHub
#if canImport(CommonCrypto)
import CommonCrypto
#endif

private func boxDictionary(_ value: Any?) -> [String: Any]? {
    if let dict = value as? [String: Any] { return dict }
    if let dict = value as? NSDictionary {
        var result: [String: Any] = [:]
        for (key, entry) in dict {
            if let name = key as? String { result[name] = entry }
        }
        return result
    }
    return nil
}

private func boxString(_ value: Any?) -> String? {
    if let text = value as? String { return text }
    if let text = value as? NSString { return String(text) }
    if let number = value as? NSNumber { return number.stringValue }
    return nil
}

private func boxFirstString(_ dict: [String: Any], keys: [String]) -> String? {
    for key in keys {
        if let text = boxString(dict[key]), !text.isEmpty { return text }
    }
    return nil
}

private func boxPosterValue(_ dict: [String: Any]) -> BOXImageRef? {
    let keys = ["poster", "posterPath", "cover", "pic", "image", "thumb", "thumbnail", "vod_pic", "vod_pic_thumb", "img", "posterUrl", "coverUrl"]
    for key in keys {
        if let parsed = BOXImageRef.parse(dict[key]) { return parsed }
    }
    return nil
}

private func boxArray(_ value: Any?) -> [Any] {
    if let array = value as? [Any] { return array }
    if let array = value as? NSArray { return array.map { $0 } }
    return []
}

// MARK: - WeBox 返回数据解析（兼容插件原始 cursor/list/detail/play 契约）

public struct BOXImageDecode: Hashable, Sendable {
    public var algorithm: String
    public var key: String
    public var iv: String
    public var padding: String?

    public init(algorithm: String, key: String, iv: String, padding: String? = nil) {
        self.algorithm = algorithm
        self.key = key
        self.iv = iv
        self.padding = padding
    }
}

public struct BOXImageRef: Hashable, Sendable {
    public var dataURL: String?
    public var url: String?
    public var headers: [String: String]
    public var decode: BOXImageDecode?
    public var fallbacks: [BOXImageRef]

    public init(dataURL: String? = nil, url: String? = nil, headers: [String: String] = [:], decode: BOXImageDecode? = nil, fallbacks: [BOXImageRef] = []) {
        self.dataURL = dataURL
        self.url = url
        self.headers = headers
        self.decode = decode
        self.fallbacks = fallbacks
    }

    /// 统一封面地址：支持完整 URL、协议相对 `//host/...`、内嵌 data:image 与 webox:image 封装。
    public static func normalizedURLString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("data:image/") { return trimmed }
        let candidate: String
        if trimmed.hasPrefix("//") {
            candidate = "https:" + trimmed
        } else if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            candidate = trimmed
        } else {
            return nil
        }
        if let url = URL(string: candidate) { return url.absoluteString }
        return candidate.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? candidate
    }

    public static func parse(_ value: Any?) -> BOXImageRef? {
        if let raw = boxString(value) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            if text.lowercased().hasPrefix("data:image/") { return BOXImageRef(dataURL: text) }
            if text.hasPrefix("webox:image:") {
                let json = String(text.dropFirst("webox:image:".count))
                if let data = json.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) {
                    return parse(object)
                }
                return nil
            }
            guard let normalized = normalizedURLString(text) else { return nil }
            return BOXImageRef(url: normalized)
        }
        guard let dict = boxDictionary(value) else { return nil }
        let rawURL = boxString(dict["url"]) ?? boxString(dict["src"]) ?? boxString(dict["path"])
        if let rawURL, rawURL.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("webox:image:") {
            return parse(rawURL)
        }
        if let rawURL, rawURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("data:image/") {
            return BOXImageRef(dataURL: rawURL.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let fallbacks: [BOXImageRef] = boxArray(dict["fallbacks"]).compactMap { BOXImageRef.parse($0) }
        guard let rawURL, let url = normalizedURLString(rawURL) else {
            if !fallbacks.isEmpty { return BOXImageRef(fallbacks: fallbacks) }
            return nil
        }
        var headers: [String: String] = [:]
        if let rawHeaders = boxDictionary(dict["headers"]) {
            for (key, value) in rawHeaders {
                if let text = boxString(value) { headers[key] = text }
            }
        }
        var decode: BOXImageDecode?
        if let raw = boxDictionary(dict["decode"]),
           let algorithm = boxString(raw["algorithm"]),
           let key = boxString(raw["key"]),
           let iv = boxString(raw["iv"]) {
            decode = BOXImageDecode(algorithm: algorithm, key: key, iv: iv, padding: boxString(raw["padding"]))
        }
        return BOXImageRef(url: url, headers: headers, decode: decode, fallbacks: fallbacks)
    }

    public var cacheKey: String {
        if let dataURL {
            return "data-\(dataURL.count)-\(dataURL.prefix(64).hashValue)"
        }
        let headerKey = headers.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        return "\(url ?? "")|\(headerKey)|\(decode?.key ?? "")|\(decode?.iv ?? "")"
    }

    /// 交给 Hub 封面组件使用的字符串形式；带请求头/解密/回退链的封面编码为 webox:image: JSON。
    public var hubCoverString: String? {
        if let dataURL, !dataURL.isEmpty { return dataURL }
        guard let object = hubObject, JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return "webox:image:" + json
    }

    private var hubObject: [String: Any]? {
        var object: [String: Any] = [:]
        if let url, !url.isEmpty { object["url"] = url }
        if !headers.isEmpty { object["headers"] = headers }
        if let decode {
            var raw: [String: Any] = [
                "algorithm": decode.algorithm,
                "key": decode.key,
                "iv": decode.iv,
            ]
            if let padding = decode.padding { raw["padding"] = padding }
            object["decode"] = raw
        }
        let childObjects = fallbacks.compactMap { $0.hubObject }
        if !childObjects.isEmpty { object["fallbacks"] = childObjects }
        return object.isEmpty ? nil : object
    }
}

public struct BOXCatalogItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var poster: BOXImageRef?
    public var subtitle: String
    public var summary: String
    public var kind: String
    public var ratingText: String
    public var externalURL: String?

    public init(id: String, title: String, poster: BOXImageRef?, subtitle: String = "", summary: String = "", kind: String = "unknown", ratingText: String = "", externalURL: String? = nil) {
        self.id = id
        self.title = title
        self.poster = poster
        self.subtitle = subtitle
        self.summary = summary
        self.kind = kind
        self.ratingText = ratingText
        self.externalURL = externalURL
    }

    public init?(dict: [String: Any]) {
        guard let rawID = boxFirstString(dict, keys: ["id", "contentId", "vod_id", "vid"])?.trimmingCharacters(in: .whitespacesAndNewlines), !rawID.isEmpty else { return nil }
        self.id = rawID
        self.title = boxFirstString(dict, keys: ["title", "name", "vod_name"]) ?? "未命名"
        self.poster = boxPosterValue(dict)
        self.subtitle = boxFirstString(dict, keys: ["subtitle", "description", "vod_remarks"]) ?? ""
        self.summary = boxFirstString(dict, keys: ["summary", "description", "content"]) ?? ""
        self.kind = boxFirstString(dict, keys: ["kind", "type"]) ?? "unknown"
        if let rating = boxDictionary(dict["rating"]) {
            let value = boxString(rating["value"]) ?? ""
            let label = boxString(rating["label"]) ?? ""
            self.ratingText = [value, label].filter { !$0.isEmpty }.joined(separator: " ")
        } else {
            self.ratingText = ""
        }
        self.externalURL = boxFirstString(dict, keys: ["externalUrl", "externalURL"])
    }
}

public struct BOXCatalogPage: Sendable {
    public let items: [BOXCatalogItem]
    public let nextCursor: String?
}

public struct BOXEpisode: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var subtitle: String
    public var poster: BOXImageRef?
    public var groupID: String
    public var groupName: String

    public init(id: String, name: String, subtitle: String = "", poster: BOXImageRef? = nil, groupID: String = "", groupName: String = "") {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.poster = poster
        self.groupID = groupID
        self.groupName = groupName
    }
}

public struct BOXDetail: Sendable {
    public let item: BOXCatalogItem
    public let summary: String
    public let episodes: [BOXEpisode]

    public init(item: BOXCatalogItem, summary: String, episodes: [BOXEpisode]) {
        self.item = item
        self.summary = summary
        self.episodes = episodes
    }
}

public struct BOXPlaybackSource: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var urlString: String?
    public var manifest: String?
    public var baseUrl: String?
    public var mime: String
    public var headers: [String: String]
    public var downloadable: Bool
    public var hasProcessor: Bool
    public var summary: String

    public var isHLS: Bool {
        if manifest != nil { return true }
        let lower = (urlString ?? "").lowercased()
        return lower.contains(".m3u8") || lower.contains(".m3u") || mime.lowercased().contains("mpegurl")
    }
}

public enum BOXValueParser {
    public static func page(_ raw: Any) -> BOXCatalogPage {
        let dict = boxDictionary(raw)
        let rawItems: [Any] = {
            if let array = raw as? [Any] { return array }
            if let array = raw as? NSArray { return array.map { $0 } }
            guard let dict else { return [] }
            let items = boxArray(dict["items"])
            if !items.isEmpty { return items }
            let list = boxArray(dict["list"])
            if !list.isEmpty { return list }
            let dataArray = boxArray(dict["data"])
            if !dataArray.isEmpty { return dataArray }
            if let dataDict = boxDictionary(dict["data"]) {
                let nested = boxArray(dataDict["items"])
                if !nested.isEmpty { return nested }
            }
            return []
        }()
        let items = rawItems.compactMap { entry -> BOXCatalogItem? in
            guard let itemDict = boxDictionary(entry) else { return nil }
            return BOXCatalogItem(dict: itemDict)
        }
        let cursor: String?
        if let dict, let value = boxFirstString(dict, keys: ["nextCursor", "cursor", "next"]), !value.isEmpty {
            cursor = value
        } else {
            cursor = nil
        }
        return BOXCatalogPage(items: items, nextCursor: cursor)
    }

    public static func filters(_ raw: Any) -> [[String: Any]] {
        if let list = raw as? [[String: Any]] { return list }
        if let array = raw as? [Any] { return array.compactMap { boxDictionary($0) } }
        if let dict = boxDictionary(raw) {
            let list = boxArray(dict["filters"])
            if !list.isEmpty { return list.compactMap { boxDictionary($0) } }
        }
        return []
    }

    public static func detail(_ raw: Any, fallback: BOXCatalogItem) -> BOXDetail {
        let dict = boxDictionary(raw) ?? [:]
        var item = fallback
        if let parsed = BOXCatalogItem(dict: dict) {
            item = parsed
        } else {
            if let poster = boxPosterValue(dict) { item.poster = poster }
            if let title = boxFirstString(dict, keys: ["title", "name", "vod_name"]), !title.isEmpty { item.title = title }
            if let subtitle = boxFirstString(dict, keys: ["subtitle", "vod_remarks"]) { item.subtitle = subtitle }
            if let summary = boxFirstString(dict, keys: ["summary", "description", "content"]) { item.summary = summary }
        }
        let summary = boxFirstString(dict, keys: ["summary", "description", "content"]) ?? item.summary
        var episodes: [BOXEpisode] = []

        func appendEpisodes(from group: [String: Any], groupID: String, groupName: String) {
            let groupPoster = boxPosterValue(group)
            for rawEpisode in boxArray(group["episodes"]) {
                guard let episode = boxDictionary(rawEpisode),
                      let episodeID = boxFirstString(episode, keys: ["id", "episodeId", "link", "url"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !episodeID.isEmpty else { continue }
                let name = boxFirstString(episode, keys: ["name", "title"]) ?? "第 \(episodes.count + 1) 集"
                let subtitle = boxFirstString(episode, keys: ["subtitle", "description"]) ?? ""
                let poster = boxPosterValue(episode) ?? groupPoster
                episodes.append(BOXEpisode(id: episodeID, name: name, subtitle: subtitle, poster: poster, groupID: groupID, groupName: groupName))
            }
        }

        let groups = boxArray(dict["groups"])
        for rawGroup in groups {
            guard let group = boxDictionary(rawGroup) else { continue }
            let groupID = boxFirstString(group, keys: ["id", "groupId"]) ?? ""
            let groupName = boxFirstString(group, keys: ["name", "title"]) ?? ""
            appendEpisodes(from: group, groupID: groupID, groupName: groupName)
        }
        if groups.isEmpty {
            let topEpisodes = boxArray(dict["episodes"])
            let videos = boxArray(dict["videos"])
            let fallbackEpisodes = !topEpisodes.isEmpty ? topEpisodes : videos
            if !fallbackEpisodes.isEmpty {
                appendEpisodes(from: ["episodes": fallbackEpisodes], groupID: "default", groupName: "默认")
            }
        }
        return BOXDetail(item: item, summary: summary, episodes: episodes)
    }

    public static func playbackSources(_ raw: Any) -> [BOXPlaybackSource] {
        // __wbx_momo_play 返回插件原始结果 {sources:[...]}，也兼容直接返回 sources 数组。
        let list: [[String: Any]]
        if let dict = boxDictionary(raw), !boxArray(dict["sources"]).isEmpty {
            list = boxArray(dict["sources"]).compactMap { boxDictionary($0) }
        } else if let sources = raw as? [Any] {
            list = sources.compactMap { boxDictionary($0) }
        } else {
            list = []
        }
        var result: [BOXPlaybackSource] = []
        for (index, source) in list.enumerated() {
            let id = boxFirstString(source, keys: ["id", "sourceId"]) ?? "source-\(index)"
            let name = boxFirstString(source, keys: ["name", "title"]) ?? "线路 \(index + 1)"
            var headers: [String: String] = [:]
            if let rawHeaders = boxDictionary(source["headers"]) {
                for (key, value) in rawHeaders {
                    if let text = boxString(value) { headers[key] = text }
                }
            }
            let url = boxFirstString(source, keys: ["url", "urlString"])
            let manifest = boxFirstString(source, keys: ["manifest"])
            let baseUrl = boxFirstString(source, keys: ["baseUrl"])
            let mime = boxFirstString(source, keys: ["mime", "mimeType"]) ?? ""
            let downloadable = (source["downloadable"] as? Bool) ?? true
            let hasProcessor = boxDictionary(source["processor"]) != nil
            let summary = boxFirstString(source, keys: ["summary"]) ?? ""
            result.append(BOXPlaybackSource(id: id, name: name, urlString: url, manifest: manifest, baseUrl: baseUrl, mime: mime, headers: headers, downloadable: downloadable, hasProcessor: hasProcessor, summary: summary))
        }
        return result
    }
}

// MARK: - 封面加载器（headers / fallbacks / AES-128-CBC 解密）

public final class BOXImageLoader: @unchecked Sendable {
    public static let shared = BOXImageLoader()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 120
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    public func cachedImage(for ref: BOXImageRef) -> UIImage? {
        cache.object(forKey: ref.cacheKey as NSString)
    }

    public func loadImage(for ref: BOXImageRef) async -> UIImage? {
        if let cached = cachedImage(for: ref) { return cached }
        if let dataURL = ref.dataURL, let image = decodeDataURL(dataURL) {
            cache.setObject(image, forKey: ref.cacheKey as NSString)
            return image
        }
        if let urlString = ref.url,
           let normalized = BOXImageRef.normalizedURLString(urlString),
           let url = URL(string: normalized) {
            if let image = await download(url: url, headers: ref.headers, decode: ref.decode) {
                cache.setObject(image, forKey: ref.cacheKey as NSString)
                return image
            }
        }
        for fallback in ref.fallbacks {
            if let image = await loadImage(for: fallback) { return image }
        }
        return nil
    }

    private func decodeDataURL(_ value: String) -> UIImage? {
        guard let comma = value.firstIndex(of: ",") else { return nil }
        let meta = value[..<comma]
        let body = String(value[value.index(after: comma)...])
        let data: Data?
        if meta.contains(";base64") {
            data = Data(base64Encoded: body, options: [.ignoreUnknownCharacters])
        } else {
            data = body.removingPercentEncoding?.data(using: .utf8)
        }
        guard let data else { return nil }
        return UIImage(data: data)
    }

    private func download(url: URL, headers: [String: String], decode: BOXImageDecode?) async -> UIImage? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        guard let (raw, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              !raw.isEmpty, raw.count <= 8 * 1024 * 1024 else { return nil }
        var imageData = raw
        if let decode {
            guard let decoded = Self.decrypt(data: raw, decode: decode) else { return nil }
            imageData = decoded
        }
        return UIImage(data: imageData)
    }

    private static func decrypt(data: Data, decode: BOXImageDecode) -> Data? {
        guard decode.algorithm.lowercased() == "aes-cbc" else { return nil }
        guard let key = keyData(decode.key), let iv = keyData(decode.iv), iv.count == 16 else { return nil }
        #if canImport(CommonCrypto)
        let options = (decode.padding?.lowercased() == "none") ? 0 : CCOptions(kCCOptionPKCS7Padding)
        var output = Data(count: data.count + kCCBlockSizeAES128)
        let outputCapacity = output.count
        var moved = 0
        let status = output.withUnsafeMutableBytes { outBytes -> CCCryptorStatus in
            let outPtr = outBytes.bindMemory(to: UInt8.self).baseAddress
            return data.withUnsafeBytes { inBytes -> CCCryptorStatus in
                key.withUnsafeBytes { keyBytes -> CCCryptorStatus in
                    iv.withUnsafeBytes { ivBytes -> CCCryptorStatus in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), options,
                                keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                                inBytes.baseAddress, data.count, outPtr, outputCapacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output.prefix(moved)
        #else
        return nil
        #endif
    }

    private static func keyData(_ raw: String) -> Data? {
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.lowercased().hasPrefix("0x") { clean = String(clean.dropFirst(2)) }
        if !clean.isEmpty, clean.count % 2 == 0, clean.rangeOfCharacter(from: CharacterSet(charactersIn: "0123456789abcdefABCDEF").inverted) == nil {
            var bytes: [UInt8] = []
            var index = clean.startIndex
            while index < clean.endIndex {
                let next = clean.index(index, offsetBy: 2)
                guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
                bytes.append(byte)
                index = next
            }
            return Data(bytes)
        }
        if let base64 = Data(base64Encoded: clean), !base64.isEmpty { return base64 }
        return clean.data(using: .utf8)
    }
}

// MARK: - Hub 封面组件桥（独立模块不共享存储与运行时，只复用 Hub 的封面加载器注册点）

public enum BOXHubImageBridge {
    private static let lock = NSLock()
    private static var installed = false

    public static func installIfNeeded() {
        lock.lock()
        if installed {
            lock.unlock()
            return
        }
        installed = true
        lock.unlock()
        HubImageLoader.shared.registerExternalLoader(prefix: "webox:image:") { key in
            guard let ref = BOXImageRef.parse(key) else { return nil }
            return await BOXImageLoader.shared.loadImage(for: ref)
        }
    }
}
