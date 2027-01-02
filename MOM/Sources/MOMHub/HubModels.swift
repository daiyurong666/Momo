import Foundation

// MARK: - hub 订阅包（仅支持 JSON / HGhubX schemaVersion 1）

public enum HubModuleInfo {
    public static let name = "hub"
    public static let format = "json"
    public static let runtime = "quickjs-jsc"
    public static let maxEpisodeCount = 5000
}

public struct SubscriptionPackage: Codable, Identifiable, Sendable {
    public struct Manifest: Codable, Sendable {
        public struct Runtime: Codable, Sendable {
            public var kind: String?
            public var entry: String?
        }

        public struct Network: Codable, Sendable {
            public var origins: [String]?
            public var mediaOrigins: [String]?
            public var publishOrigins: [String]?
            public var mode: String?
        }

        public struct Capabilities: Codable, Sendable {
            public var home: Bool?
            public var search: Bool?
            public var posts: Bool?
            public var account: Bool?
            public var lines: Bool?
        }

        public struct Media: Codable, Sendable {
            public var imageDecrypt: ImageDecrypt?
        }

        public struct ImageDecrypt: Codable, Sendable {
            public var algorithm: String?
            public var key: String?
            public var iv: String?
            public var keyEncoding: String?
            public var offset: Int?
            public var limit: Int?
        }

        public struct Catalog: Codable, Sendable {
            public var shortcuts: [Shortcut]?
            public var channels: [Channel]?
        }

        public struct Shortcut: Codable, Identifiable, Sendable {
            public var id: String
            public var label: String
            public var icon: String?
        }

        public struct Channel: Codable, Identifiable, Sendable {
            public var id: String
            public var label: String
            public var kind: String?
            public var icon: String?
        }

        public var schemaVersion: Int?
        public var id: String
        public var name: String
        public var version: String?
        public var apiVersion: String?
        public var description: String?
        public var author: String?
        public var runtime: Runtime?
        public var network: Network?
        public var capabilities: Capabilities?
        public var media: Media?
        public var catalog: Catalog?
    }

    public var schemaVersion: Int
    public var manifest: Manifest
    public var code: String?
    public var updateUrls: [String]?

    public var id: String { manifest.id }
    public var name: String { manifest.name }
    public var version: String? { manifest.version }
    public var apiVersion: String? { manifest.apiVersion }
    public var description: String? { manifest.description }
    public var author: String? { manifest.author }
    public var runtime: Manifest.Runtime? { manifest.runtime }
    public var network: Manifest.Network? { manifest.network }
    public var capabilities: Manifest.Capabilities? { manifest.capabilities }
    public var media: Manifest.Media? { manifest.media }
    public var catalog: Manifest.Catalog? { manifest.catalog }

    public init(schemaVersion: Int, manifest: Manifest, code: String?, updateUrls: [String]? = nil) {
        self.schemaVersion = schemaVersion
        self.manifest = manifest
        self.code = code
        self.updateUrls = updateUrls
    }

    public var isPlayableNatively: Bool {
        guard let code, !code.isEmpty else { return false }
        return manifest.runtime?.kind == nil || manifest.runtime?.kind == "quickjs"
    }

    public var primaryOrigin: String? {
        let origins = manifest.network?.origins ?? []
        if let first = origins.first(where: { !$0.contains("*") && URL(string: $0) != nil }) { return first }
        return manifest.network?.mediaOrigins?.first(where: { !$0.contains("*") && URL(string: $0) != nil })
    }

    public var supportsPosts: Bool { manifest.capabilities?.posts == true }

    /// 纯图文源：capabilities.posts 为真且没有视频首页能力时，搜索默认使用 kind=post。
    public var isPostFirstSource: Bool {
        supportsPosts && manifest.capabilities?.home != true
    }

    public var tags: [String] {
        var result: [String] = ["JSON", "hub"]
        if let kind = manifest.runtime?.kind, !kind.isEmpty { result.append(kind) }
        if let mode = manifest.network?.mode, !mode.isEmpty { result.append(mode == "browser" ? "浏览器模式" : mode) }
        if manifest.capabilities?.home == true { result.append("首页") }
        if manifest.capabilities?.search == true { result.append("搜索") }
        if manifest.capabilities?.posts == true { result.append("图文") }
        if manifest.capabilities?.lines == true { result.append("线路") }
        if manifest.capabilities?.account == true { result.append("账号") }
        if let channels = manifest.catalog?.channels, !channels.isEmpty { result.append("\(channels.count) 个分类") }
        return result
    }
}

// MARK: - 已导入订阅（与模块内黄果、Jable 等数据完全隔离）

public struct ImportedSubscription: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var summary: String
    public var author: String
    public var tags: [String]
    public var importedAt: Date
    public var packageFileName: String
    public var isPlayableNatively: Bool
    public var format: String?

    public init(
        id: String,
        name: String,
        version: String,
        summary: String,
        author: String,
        tags: [String],
        importedAt: Date = Date(),
        packageFileName: String,
        isPlayableNatively: Bool,
        format: String? = HubModuleInfo.format
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.summary = summary
        self.author = author
        self.tags = tags
        self.importedAt = importedAt
        self.packageFileName = packageFileName
        self.isPlayableNatively = isPlayableNatively
        self.format = format
    }

    public var formatLabel: String { (format ?? HubModuleInfo.format).uppercased() }
}

// MARK: - hub 广场

public struct HubSource: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var tags: [String]
    public var updatedAt: Date?
    public var importCount: Int?
    public var packageURL: URL?
    public var manifestID: String?
    public var version: String?
    public var author: String?

    public init(
        id: String, name: String, summary: String, tags: [String] = [],
        updatedAt: Date? = nil, importCount: Int? = nil, packageURL: URL? = nil,
        manifestID: String? = nil, version: String? = nil, author: String? = nil
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.tags = tags
        self.updatedAt = updatedAt
        self.importCount = importCount
        self.packageURL = packageURL
        self.manifestID = manifestID
        self.version = version
        self.author = author
    }
}

public enum SubscriptionError: LocalizedError, Equatable {
    case notJSON
    case unsupportedFormat(String)
    case unsupportedSchema(Int?)
    case missingManifest
    case missingCode
    case missingIdentifier
    case duplicateSource(String)
    case network(String)
    case regionBlocked
    case hubUnauthorized
    case hubPointsRequired(cost: Int, balance: Int?)
    case hubPointsInsufficient(cost: Int, balance: Int?)
    case hubChannelRequired(String?)
    case hubUnavailable(String)
    case invalidResponse
    case unsupportedRuntime(String)
    case notImported(String)
    case runtime(String)

    public var errorDescription: String? {
        switch self {
        case .notJSON:
            return "文件不是有效的 JSON 订阅包；hub 仅支持 JSON 格式"
        case .unsupportedFormat(let format):
            return "hub 仅支持 JSON 格式订阅，检测到 \(format) 格式，请使用对应格式的独立模块导入"
        case .unsupportedSchema(let value):
            return "订阅包 schemaVersion 不受支持（\(value.map(String.init) ?? "缺失")）"
        case .missingManifest:
            return "订阅包缺少 manifest"
        case .missingCode:
            return "订阅包缺少内联 code"
        case .missingIdentifier:
            return "订阅包缺少 manifest.id"
        case .duplicateSource(let name):
            return "已存在同名源：\(name)"
        case .network(let message):
            return "网络请求失败：\(message)"
        case .regionBlocked:
            return "订阅广场当前网络不可达：站点对当前地区返回 403（访问受限）"
        case .hubUnauthorized:
            return "订阅广场登录密钥无效或已过期"
        case .hubPointsRequired(let cost, let balance):
            return "首次获取该源需要消耗 \(cost) 积分解锁（当前余额 \(balance.map(String.init) ?? "未知") 积分）"
        case .hubPointsInsufficient(let cost, let balance):
            return "积分不足：需要 \(cost) 积分，当前余额 \(balance.map(String.init) ?? "未知") 积分"
        case .hubChannelRequired(let message):
            if let message, !message.isEmpty {
                return "订阅广场要求先关注 @HGhubX 并私聊 @usagehubbot 发送 /bind 完成绑定（\(message)）"
            }
            return "订阅广场要求先关注 @HGhubX 并私聊 @usagehubbot 发送 /bind 完成绑定"
        case .hubUnavailable(let message):
            return "订阅广场接口不可用：\(message)"
        case .invalidResponse:
            return "服务器返回了无法识别的数据"
        case .unsupportedRuntime(let kind):
            return "当前版本不支持 \(kind) 运行时"
        case .notImported(let id):
            return "订阅包尚未导入：\(id)"
        case .runtime(let message):
            return "源运行失败：\(message)"
        }
    }
}

// MARK: - 通用源数据模型

public struct HubItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var cover: String
    public var tags: [String]
    public var score: Double
    public var episodeCount: Int
    public var cateName: String
    public var subtitle: String
    public var metricLabel: String
    public var metricValue: String
    public var kind: String
    public var seriesID: String?
    public var season: Int?
    public var author: String

    public init(
        id: String, title: String, cover: String = "", tags: [String] = [],
        score: Double = 0, episodeCount: Int = 1, cateName: String = "",
        subtitle: String = "", metricLabel: String = "", metricValue: String = "",
        kind: String = "video", seriesID: String? = nil, season: Int? = nil, author: String = ""
    ) {
        self.id = id
        self.title = title
        self.cover = cover
        self.tags = tags
        self.score = score
        self.episodeCount = episodeCount
        self.cateName = cateName
        self.subtitle = subtitle
        self.metricLabel = metricLabel
        self.metricValue = metricValue
        self.kind = kind
        self.seriesID = seriesID
        self.season = season
        self.author = author
    }

    public var isPost: Bool { kind == "post" }

    /// 图文和视频同 id 混排时用于列表去重与 SwiftUI 身份。
    public var uid: String { isPost ? "post:\(id)" : "video:\(id)" }

    /// 收藏键保持视频原有纯 id，兼容已经存在的旧收藏；图文加前缀隔离。
    public var favoriteKey: String { isPost ? "post:\(id)" : id }

    public var coverURL: URL? {
        guard let url = URL(string: cover), !cover.isEmpty else { return nil }
        return url
    }

    /// 详情解析缺少字段时，用当前卡片补齐系列与季信息。
    public func mergingMetadata(from raw: [String: Any]) -> HubItem {
        var out = self
        if let kind = HubValueParser.nonEmptyString(raw["kind"] ?? raw["type"]) { out.kind = kind.lowercased() }
        if let series = HubValueParser.nonEmptyString(raw["series_id"] ?? raw["seriesId"]) { out.seriesID = series }
        if let season = Int(HubValueParser.int(raw["season"] ?? raw["season_number"], default: 0).description), season > 0 { out.season = season }
        if let author = HubValueParser.authorName(raw["author"] ?? raw["uploader"]) {
            out.author = author
        }
        return out
    }
}

public struct HubPage: Sendable {
    public var items: [HubItem]
    public var page: Int
    public var pages: Int
    public var total: Int
    public var hasMore: Bool

    public init(items: [HubItem], page: Int, pages: Int, total: Int, hasMore: Bool) {
        self.items = items
        self.page = page
        self.pages = pages
        self.total = total
        self.hasMore = hasMore
    }

    public static let empty = HubPage(items: [], page: 1, pages: 0, total: 0, hasMore: false)
}

public struct HubEpisode: Identifiable, Hashable, Sendable {
    public var index: Int
    public var title: String
    public var duration: String

    public var id: Int { index }

    public init(index: Int, title: String = "", duration: String = "") {
        self.index = index
        self.title = title
        self.duration = duration
    }

    public var hasCustomTitle: Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed == "第 \(index) 集" || trimmed == "第\(index)集" || trimmed == "\(index)" { return false }
        let upper = trimmed.uppercased()
        let genericPrefixes = ["EP ", "EP.", "EP", "E", "第", "全", "HD", "BD"]
        if upper.hasPrefix("EP") || upper.hasPrefix("E") {
            let digits = upper.drop(while: { $0 == "E" || $0 == "P" || $0 == " " || $0 == "." || $0 == "-" })
            if !digits.isEmpty, digits.allSatisfy(\.isNumber) { return false }
        }
        if trimmed.hasPrefix("第") && trimmed.hasSuffix("集") {
            let middle = trimmed.dropFirst().dropLast()
            if !middle.isEmpty, middle.allSatisfy({ $0.isNumber || "零一二三四五六七八九十百千万两".contains($0) }) { return false }
        }
        _ = genericPrefixes
        return true
    }

    public var displayTitle: String {
        hasCustomTitle ? title.trimmingCharacters(in: .whitespacesAndNewlines) : "第 \(index) 集"
    }

    public var compactTitle: String {
        hasCustomTitle ? displayTitle : "第 \(index) 集"
    }
}

public struct HubDetail: Sendable {
    public var item: HubItem
    public var description: String
    public var episodes: [HubEpisode]
    public var related: [HubItem]
    public var createdAt: String
    public var ratingText: String
    public var seasons: [HubItem]
    public var kind: String
    public var seriesID: String?
    public var season: Int?

    public init(
        item: HubItem, description: String = "", episodes: [HubEpisode] = [], related: [HubItem] = [],
        createdAt: String = "", ratingText: String = "", seasons: [HubItem] = [],
        kind: String = "video", seriesID: String? = nil, season: Int? = nil
    ) {
        self.item = item
        self.description = description
        self.episodes = episodes
        self.related = related
        self.createdAt = createdAt
        self.ratingText = ratingText
        self.seasons = seasons
        self.kind = kind
        self.seriesID = seriesID
        self.season = season
    }
}

/// 图文帖子详情。正文可以是纯文本或轻量 HTML，展示前会转成纯文本；图片与视频分别渲染。
public struct HubPostDetail: Sendable {
    public struct Media: Identifiable, Hashable, Sendable {
        public var id: String { "\(kind):\(url)" }
        public var url: String
        public var kind: String
        public var poster: String

        public init(url: String, kind: String = "image", poster: String = "") {
            self.url = url
            self.kind = kind
            self.poster = poster
        }
    }

    public var id: String
    public var title: String
    public var author: String
    public var avatar: String
    public var createdAt: String
    public var content: String
    public var plainContent: String
    public var tags: [String]
    public var images: [String]
    public var media: [Media]
    public var videoURL: String
    public var cover: String
    public var stats: String
    public var related: [HubItem]

    public init(
        id: String, title: String, author: String = "", avatar: String = "", createdAt: String = "",
        content: String = "", plainContent: String = "", tags: [String] = [], images: [String] = [],
        media: [Media] = [], videoURL: String = "", cover: String = "", stats: String = "", related: [HubItem] = []
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.avatar = avatar
        self.createdAt = createdAt
        self.content = content
        self.plainContent = plainContent
        self.tags = tags
        self.images = images
        self.media = media
        self.videoURL = videoURL
        self.cover = cover
        self.stats = stats
        self.related = related
    }
}

public struct HubPlayback: Sendable {
    public var videoURL: String
    public var streams: [String: String]
    public var headers: [String: String]
    public var title: String
    public var episode: Int
    public var isHLS: Bool
    public var poster: String
    /// 源直接返回的内联 `#EXTM3U` 播放列表（例如 com.iqiyi.web）；由本地 HLS 网关在内存中改写分发。
    public var inlinePlaylist: String?
    public var inlineBaseURL: String?

    public init(videoURL: String, streams: [String: String] = [:], headers: [String: String] = [:], title: String = "", episode: Int = 1, poster: String = "", inlinePlaylist: String? = nil, inlineBaseURL: String? = nil) {
        self.videoURL = videoURL
        self.streams = streams
        self.headers = headers
        self.title = title
        self.episode = episode
        self.poster = poster
        self.inlinePlaylist = inlinePlaylist
        self.inlineBaseURL = inlineBaseURL
        let lower = videoURL.lowercased()
        self.isHLS = inlinePlaylist != nil || lower.contains(".m3u8") || lower.contains(".m3u")
    }

    public var candidates: [(label: String, url: String)] {
        if let inlinePlaylist, !inlinePlaylist.isEmpty { return [] }
        var out: [(String, String)] = []
        if !videoURL.isEmpty { out.append(("main", videoURL)) }
        for key in streams.keys.sorted() {
            if let value = streams[key], !value.isEmpty, value != videoURL {
                out.append((key, value))
            }
        }
        return out.map { (label: $0.0, url: $0.1) }
    }
}

// MARK: - JS 返回值映射

public enum HubValueParser {
    static func string(_ value: Any?) -> String {
        if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    static func nonEmptyString(_ value: Any?) -> String? {
        let text = string(value)
        return text.isEmpty ? nil : text
    }

    static func int(_ value: Any?, default fallback: Int = 0) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String, let value = Int(text) { return value }
        return fallback
    }

    static func double(_ value: Any?) -> Double {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String, let value = Double(text) { return value }
        return 0
    }

    static func dict(_ value: Any?) -> [String: Any] {
        value as? [String: Any] ?? [:]
    }

    static func array(_ value: Any?) -> [Any] {
        value as? [Any] ?? []
    }

    static func tags(_ value: Any?) -> [String] {
        var out: [String] = []
        if let list = value as? [String] {
            out = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        } else if let list = value as? [[String: Any]] {
            out = list.map { entry in
                [string(entry["name"]), string(entry["label"]), string(entry["title"])].first(where: { !$0.isEmpty }) ?? ""
            }
        } else if let text = value as? String {
            out = text.split(whereSeparator: { ",，#/|".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) }
        }
        var seen = Set<String>()
        return out.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func authorName(_ value: Any?) -> String? {
        if let text = nonEmptyString(value) { return text }
        if let dict = value as? [String: Any] {
            let name = [string(dict["name"]), string(dict["nickname"]), string(dict["title"]), string(dict["username"])].first(where: { !$0.isEmpty })
            return name
        }
        return nil
    }

    static func kind(_ raw: [String: Any]) -> String {
        let value = string(raw["kind"] ?? raw["type"]).lowercased()
        return value == "post" ? "post" : "video"
    }

    static func season(_ raw: [String: Any]) -> Int? {
        let value = int(raw["season"] ?? raw["season_number"] ?? raw["seasonNumber"], default: 0)
        return value > 0 ? value : nil
    }

    static func item(_ raw: [String: Any]) -> HubItem? {
        let rawID = [string(raw["id"]), string(raw["video_id"]), string(raw["slug"]), string(raw["vodId"]), string(raw["post_id"])].first(where: { !$0.isEmpty }) ?? ""
        guard !rawID.isEmpty else { return nil }
        let title = [string(raw["title"]), string(raw["name"]), string(raw["vodName"])].first(where: { !$0.isEmpty }) ?? "未命名内容"
        let cover = [string(raw["cover"]), string(raw["poster"]), string(raw["pic"]), string(raw["thumbnail"]), string(raw["image"]), string(raw["vodPic"])].first(where: { !$0.isEmpty }) ?? ""
        let tagList = tags(raw["tags"] ?? raw["labels"] ?? raw["vodClass"])
        let score = double(raw["score"] ?? raw["rating"])
        let episodes = array(raw["episodes"])
        let episodeCount = max(int(raw["episode_count"] ?? raw["episodeCount"] ?? raw["total_episodes"], default: episodes.isEmpty ? 1 : episodes.count), episodes.isEmpty ? 1 : episodes.count)
        let cate = [string(raw["cate_name"]), string(raw["cateName"]), string(raw["category"])].first(where: { !$0.isEmpty }) ?? ""
        let subtitle = [string(raw["subtitle"]), string(raw["created_at"]), string(raw["date"])].first(where: { !$0.isEmpty }) ?? ""
        let metricLabel = string(raw["metric_label"])
        let metricValue = string(raw["metric_value"])
        let itemKind = kind(raw)
        let author = authorName(raw["author"] ?? raw["uploader"]) ?? ""
        return HubItem(
            id: rawID, title: title, cover: cover, tags: tagList, score: score,
            episodeCount: itemKind == "post" ? 0 : episodeCount, cateName: cate,
            subtitle: subtitle, metricLabel: metricLabel, metricValue: metricValue,
            kind: itemKind,
            seriesID: nonEmptyString(raw["series_id"] ?? raw["seriesId"]),
            season: season(raw),
            author: author
        )
    }

    static func page(_ object: Any, requestedPage: Int = 1, size: Int = 24, defaultKind: String? = nil) -> HubPage {
        // 部分源（如黄果）home 返回分区数组：`[{ items: [...] }, ...]`，需要拍平。
        if let sections = object as? [Any] {
            var flat: [Any] = []
            for section in sections {
                if let dict = section as? [String: Any], let nested = dict["items"] as? [Any] {
                    let sectionKind = nonEmptyString(dict["kind"] ?? dict["type"]) ?? nonEmptyString(defaultKind)
                    for raw in nested {
                        if var child = raw as? [String: Any] {
                            if child["kind"] == nil, child["type"] == nil, let sectionKind { child["kind"] = sectionKind }
                            flat.append(child)
                        }
                    }
                } else if var dict = section as? [String: Any] {
                    if dict["kind"] == nil, dict["type"] == nil, let fallbackKind = nonEmptyString(defaultKind) { dict["kind"] = fallbackKind }
                    flat.append(dict)
                }
            }
            let mapped = dedupe(flat.compactMap { raw -> HubItem? in
                guard let dict = raw as? [String: Any] else { return nil }
                return item(dict)
            })
            return HubPage(items: mapped, page: requestedPage, pages: 1, total: mapped.count, hasMore: false)
        }
        let root = dict(object)
        let listKey = root["items"] != nil ? "items" : (root["list"] != nil ? "list" : (root["posts"] != nil ? "posts" : (root["videos"] != nil ? "videos" : "results")))
        let rawItems = array(root[listKey])
        let inheritedKind = nonEmptyString(root["kind"] ?? root["type"]) ?? nonEmptyString(defaultKind)
        let items = dedupe(rawItems.compactMap { raw -> HubItem? in
            guard let dict = raw as? [String: Any] else { return nil }
            // 结果项没有 kind 时继承列表级 kind；纯图文源首页由调用方传入 defaultKind=post。
            var merged = dict
            if merged["kind"] == nil, merged["type"] == nil, let inheritedKind {
                merged["kind"] = inheritedKind
            }
            return item(merged)
        })
        let pagination = dict(root["pagination"])
        let page = max(int(pagination["page"] ?? root["page"], default: requestedPage), 1)
        let total = int(pagination["total"] ?? root["total"], default: items.count)
        var pages = int(pagination["pages"] ?? root["pages"] ?? root["total_pages"], default: 0)
        let hasMoreFlag = (root["has_more"] as? Bool) ?? (root["hasMore"] as? Bool) ?? (pagination["has_more"] as? Bool) ?? (pagination["hasMore"] as? Bool)
        if pages == 0 {
            if let flag = hasMoreFlag {
                pages = flag ? page + 1 : page
            } else if total > 0, size > 0 {
                pages = Int(ceil(Double(total) / Double(size)))
            } else {
                pages = items.count >= size ? page + 1 : page
            }
        }
        let hasMore = hasMoreFlag ?? (page < pages)
        return HubPage(items: items, page: page, pages: pages, total: total, hasMore: hasMore)
    }

    static func detail(_ object: Any, fallback: HubItem, related: Any?) -> HubDetail {
        let root = dict(object)
        let data = dict(root["detail"] ?? root["data"])
        let merged = data.isEmpty ? root : data
        let itemRaw = dict(merged["item"])
        let parsed = item(merged) ?? item(itemRaw) ?? fallback
        let base = fallback.mergingMetadata(from: itemRaw.isEmpty ? merged : itemRaw)
        let finalItem = {
            var value = parsed
            if value.id == fallback.id {
                if value.seriesID == nil { value.seriesID = base.seriesID }
                if value.season == nil { value.season = base.season }
                if value.kind == "video", base.kind == "post" { value.kind = base.kind }
            }
            return value
        }()
        let rawDescription = [string(merged["description"]), string(merged["intro"]), string(merged["summary"]), string(merged["content"])].first(where: { !$0.isEmpty }) ?? ""
        let description = plainText(fromHTML: rawDescription)
        let episodeRaw = array(merged["episodes"] ?? merged["episode_list"] ?? merged["playlist"])
        var episodes: [HubEpisode] = []
        for (offset, raw) in episodeRaw.enumerated() {
            if let value = raw as? [String: Any] {
                let index = int(value["ep_num"] ?? value["episode"] ?? value["ep"] ?? value["index"], default: offset + 1)
                let title = [string(value["title"]), string(value["name"])].first(where: { !$0.isEmpty }) ?? ""
                let duration = [string(value["duration"]), string(value["time"])].first(where: { !$0.isEmpty }) ?? ""
                episodes.append(HubEpisode(index: max(index, 1), title: title, duration: duration))
            } else if let text = raw as? String {
                episodes.append(HubEpisode(index: offset + 1, title: text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            if episodes.count >= HubModuleInfo.maxEpisodeCount { break }
        }
        if episodes.isEmpty, finalItem.kind != "post" {
            let count = max(finalItem.episodeCount, 1)
            episodes = (1...min(count, HubModuleInfo.maxEpisodeCount)).map { HubEpisode(index: $0) }
        }
        episodes.sort { $0.index < $1.index }
        // 同一集号重复时保留首项，并按集号去重，避免源返回多个清晰度线路时选集重复。
        var seenEpisode = Set<Int>()
        episodes = episodes.filter { seenEpisode.insert($0.index).inserted }
        if episodes.count > HubModuleInfo.maxEpisodeCount {
            episodes = Array(episodes.prefix(HubModuleInfo.maxEpisodeCount))
        }

        let seasonRaw = array(merged["seasons"] ?? merged["season_list"] ?? merged["series"] ?? merged["entries"])
        let seasonItems = dedupe(seasonRaw.compactMap { entry -> HubItem? in
            guard let dict = entry as? [String: Any] else { return nil }
            var normalized = dict
            if normalized["kind"] == nil { normalized["kind"] = "video" }
            return item(normalized)
        })
        let relatedPage = page(related ?? merged["related"] ?? [:], requestedPage: 1, size: 24)
        let created = [string(merged["created_at"]), string(merged["publish_time"]), string(merged["date"])].first(where: { !$0.isEmpty }) ?? ""
        let rating = string(merged["score"] ?? merged["rating"])
        let resolvedSeries = finalItem.seriesID ?? nonEmptyString(merged["series_id"] ?? merged["seriesId"])
        let resolvedSeason = finalItem.season ?? season(merged)
        return HubDetail(
            item: finalItem, description: description, episodes: episodes, related: relatedPage.items,
            createdAt: created, ratingText: rating, seasons: seasonItems,
            kind: finalItem.kind, seriesID: resolvedSeries, season: resolvedSeason
        )
    }

    /// `post(item id)` 返回值解析。兼容 `{post:{...}}`、`{detail:{...}}` 与平铺对象。
    static func post(_ object: Any, fallback: HubItem, related: Any? = nil) -> HubPostDetail {
        let root = dict(object)
        let nested = dict(root["post"] ?? root["detail"] ?? root["data"])
        let merged = nested.isEmpty ? root : nested
        let id = [string(merged["id"]), string(merged["post_id"]), fallback.id].first(where: { !$0.isEmpty }) ?? fallback.id
        let title = [string(merged["title"]), string(merged["name"]), fallback.title].first(where: { !$0.isEmpty }) ?? "图文详情"
        let rawContent = [string(merged["content"]), string(merged["body"]), string(merged["html"]), string(merged["text"]), string(merged["description"])].first(where: { !$0.isEmpty }) ?? ""
        let author = authorName(merged["author"] ?? merged["uploader"] ?? merged["user"]) ?? fallback.author
        let avatar = [string(merged["avatar"]), string(merged["author_avatar"]), string(dict(merged["author"])["avatar"])].first(where: { !$0.isEmpty }) ?? ""
        let created = [string(merged["created_at"]), string(merged["publish_time"]), string(merged["date"]), string(merged["time"])].first(where: { !$0.isEmpty }) ?? fallback.subtitle

        var imageURLs: [String] = []
        func appendImage(_ value: Any?) {
            if let text = nonEmptyString(value) { imageURLs.append(text); return }
            if let dict = value as? [String: Any] {
                let url = [string(dict["url"]), string(dict["src"]), string(dict["image"]), string(dict["image_url"]), string(dict["cover"]), string(dict["thumb"])].first(where: { !$0.isEmpty }) ?? ""
                if !url.isEmpty { imageURLs.append(url) }
            }
        }
        for key in ["images", "image_urls", "pics", "photos", "gallery"] {
            for entry in array(merged[key]) { appendImage(entry) }
        }
        var mediaList: [HubPostDetail.Media] = []
        for entry in array(merged["media"] ?? merged["attachments"]) {
            if let dict = entry as? [String: Any] {
                let kind = string(dict["kind"] ?? dict["type"]).lowercased()
                let url = [string(dict["url"]), string(dict["src"]), string(dict["image_url"]), string(dict["video_url"])].first(where: { !$0.isEmpty }) ?? ""
                guard !url.isEmpty else { continue }
                let poster = [string(dict["poster"]), string(dict["cover"]), string(dict["thumb"])].first(where: { !$0.isEmpty }) ?? ""
                let resolvedKind = kind.contains("video") ? "video" : "image"
                mediaList.append(HubPostDetail.Media(url: url, kind: resolvedKind, poster: poster))
                if resolvedKind == "image" { imageURLs.append(url) }
            } else if let text = nonEmptyString(entry) {
                imageURLs.append(text)
            }
        }
        // 正文中的 <img src> 作为补充图片，不重复加入。
        let htmlImages = extractImageSources(fromHTML: rawContent)
        for url in htmlImages where !imageURLs.contains(url) { imageURLs.append(url) }
        var seenImage = Set<String>()
        imageURLs = imageURLs.filter { !$0.isEmpty && seenImage.insert($0).inserted }

        let videoURL = [string(merged["video_url"]), string(merged["videoUrl"]), string(merged["play_url"]), string(merged["mp4"])].first(where: { !$0.isEmpty }) ?? ""
        if !videoURL.isEmpty, mediaList.first(where: { $0.kind == "video" && $0.url == videoURL }) == nil {
            let poster = [string(merged["video_poster"]), string(merged["video_cover"]), string(merged["cover"])].first(where: { !$0.isEmpty }) ?? fallback.cover
            mediaList.insert(HubPostDetail.Media(url: videoURL, kind: "video", poster: poster), at: 0)
        }
        let cover = [string(merged["cover"]), string(merged["poster"]), imageURLs.first ?? "", fallback.cover].first(where: { !$0.isEmpty }) ?? ""
        let stats: String = {
            let views = [string(merged["views"]), string(merged["view_count"])].first(where: { !$0.isEmpty }) ?? ""
            let likes = [string(merged["likes"]), string(merged["like_count"])].first(where: { !$0.isEmpty }) ?? ""
            let comments = [string(merged["comments"]), string(merged["comment_count"])].first(where: { !$0.isEmpty }) ?? ""
            var parts: [String] = []
            if !views.isEmpty { parts.append("浏览 \(views)") }
            if !likes.isEmpty { parts.append("赞 \(likes)") }
            if !comments.isEmpty { parts.append("评论 \(comments)") }
            return parts.joined(separator: " · ")
        }()
        let relatedItems = page(related ?? root["related"] ?? merged["related"] ?? [:], requestedPage: 1, size: 12).items
        return HubPostDetail(
            id: id, title: title, author: author, avatar: avatar, createdAt: created,
            content: rawContent, plainContent: plainText(fromHTML: rawContent),
            tags: tags(merged["tags"] ?? merged["labels"]), images: imageURLs, media: mediaList,
            videoURL: videoURL, cover: cover, stats: stats, related: relatedItems
        )
    }

    static func playback(_ object: Any, fallbackTitle: String, episode: Int, baseURL: String? = nil) -> HubPlayback? {
        if let text = object as? String, !text.isEmpty {
            if text.contains("#EXTM3U") {
                return HubPlayback(videoURL: "", title: fallbackTitle, episode: episode, inlinePlaylist: text, inlineBaseURL: nonEmptyString(baseURL))
            }
            return HubPlayback(videoURL: text, title: fallbackTitle, episode: episode)
        }
        let root = dict(object)
        let nested = dict(root["playback"] ?? root["data"])
        let merged = nested.isEmpty ? root : nested
        var streams: [String: String] = [:]
        for (key, value) in dict(merged["streams"]) {
            let text = string(value)
            if !text.isEmpty { streams[key] = text }
        }
        var video = [string(merged["video_url"]), string(merged["url"]), string(merged["play_url"]), string(merged["mp4"])].first(where: { !$0.isEmpty }) ?? streams["main"] ?? streams.values.first ?? ""
        if video.isEmpty, let list = merged["lines"] as? [[String: Any]] {
            for line in list {
                let candidate = [string(line["url"]), string(line["video_url"])].first(where: { !$0.isEmpty }) ?? ""
                if !candidate.isEmpty { video = candidate; break }
            }
        }
        var headers: [String: String] = [:]
        for (key, value) in dict(merged["headers"]) { headers[key] = string(value) }
        let title = string(merged["title"])
        let ep = max(int(merged["ep"], default: episode), 1)
        let poster = [string(merged["poster"]), string(merged["cover"])].first(where: { !$0.isEmpty }) ?? ""
        let inline = [string(merged["playlist"]), string(merged["playlistHevc"])].first(where: { $0.contains("#EXTM3U") }) ?? ""
        if video.isEmpty, !inline.isEmpty {
            let base = [string(merged["playlistBaseUrl"]), string(merged["playlist_base_url"]), string(baseURL)].first(where: { !$0.isEmpty }) ?? ""
            return HubPlayback(
                videoURL: "", streams: streams, headers: headers,
                title: title.isEmpty ? fallbackTitle : title, episode: ep, poster: poster,
                inlinePlaylist: inline, inlineBaseURL: base.isEmpty ? nil : base
            )
        }
        guard !video.isEmpty else { return nil }
        return HubPlayback(videoURL: video, streams: streams, headers: headers, title: title.isEmpty ? fallbackTitle : title, episode: ep, poster: poster)
    }

    static func dedupe(_ items: [HubItem]) -> [HubItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.uid).inserted }
    }

    static func plainText(fromHTML html: String) -> String {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("<") && trimmed.contains(">") else { return trimmed }
        var text = trimmed
        text = text.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</p\\s*>", with: "\n\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<li[^>]*>", with: "• ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</li\\s*>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<[^>]+>", with: "", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&mdash;", "—"), ("&hellip;", "…"),
        ]
        for (key, value) in entities { text = text.replacingOccurrences(of: key, with: value) }
        text = text.replacingOccurrences(of: "(?i)<[^>]+>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "[ \\t]+\\n", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func extractImageSources(fromHTML html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "(?i)<img[^>]+src\\s*=\\s*[\"']([^\"']+)[\"']", options: []) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.matches(in: html, options: [], range: range).compactMap { match in
            guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: html) else { return nil }
            return String(html[r])
        }
    }
}