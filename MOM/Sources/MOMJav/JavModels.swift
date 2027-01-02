import Foundation

// MARK: - 来源声明

public enum JavSourceKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case javday
    case javranking

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .javday: return "JavDay"
        case .javranking: return "JavRanking"
        }
    }

    public var baseURLString: String {
        switch self {
        // 用户指定主入口为 https://javday.app；源站恢复时直接使用，503 时由 JavService 自动回退旧版可用镜像。
        case .javday: return "https://javday.app/"
        case .javranking: return "https://javranking.cc/zh-hans/"
        }
    }

    /// JavDay 在 javday.app 源站不可达时使用的直连镜像。
    public var mirrorBaseURLString: String? {
        switch self {
        case .javday: return "https://www.javday.one/"
        case .javranking: return nil
        }
    }

    public var origin: String {
        switch self {
        case .javday: return "https://javday.app"
        case .javranking: return "https://javranking.cc"
        }
    }

    public var referer: String {
        switch self {
        case .javday: return "https://www.javday.one/"
        case .javranking: return "https://javranking.cc/zh-hans/"
        }
    }

    public var baseURL: URL {
        URL(string: baseURLString) ?? URL(string: "https://www.javday.one/")!
    }

    public var defaultCategories: [JavCategory] {
        switch self {
        case .javday:
            // JavDay 两站（javday.app / www.javday.one）共用旧版栏目路径；实际请求时主站失败会自动切换镜像。
            return [
                JavCategory(source: .javday, title: "最近更新", urlString: "https://www.javday.one/label/new/"),
                JavCategory(source: .javday, title: "人气系列", urlString: "https://www.javday.one/label/hot/"),
                JavCategory(source: .javday, title: "日韩无码", urlString: "https://www.javday.one/category/1/"),
                JavCategory(source: .javday, title: "国产精品", urlString: "https://www.javday.one/category/2/"),
                JavCategory(source: .javday, title: "日韩精品", urlString: "https://www.javday.one/category/3/"),
                JavCategory(source: .javday, title: "欧美精品", urlString: "https://www.javday.one/category/4/"),
                JavCategory(source: .javday, title: "中文字幕", urlString: "https://www.javday.one/category/6/"),
                JavCategory(source: .javday, title: "人妻系列", urlString: "https://www.javday.one/category/7/"),
            ]
        case .javranking:
            return [
                JavCategory(source: .javranking, title: "首页", urlString: "https://javranking.cc/zh-hans/"),
                JavCategory(source: .javranking, title: "本周热播榜", urlString: "https://javranking.cc/zh-hans/rankings/javranking-hottest-top250-weekly/"),
                JavCategory(source: .javranking, title: "神作榜", urlString: "https://javranking.cc/zh-hans/most-awarded-videos/"),
            ]
        }
    }
}

/// JavRanking 影片的播放源：JavPlayPro、123AV、JavDay 与独立复制的 Jable 为内置正片线路；
/// PikPak 与 115 云播为详情页独立按钮，不进入内置线路面板与自动选源。
public enum JavPlaybackSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case javPlayPro
    case av123
    case pikPak
    case cloud115
    case javDay
    case jable

    public var id: String { rawValue }

    /// JavRanking 详情页默认优先 JavPlayPro，其次 123AV、JavDay，最后 Jable 兜底；
    /// PikPak 与 115 云播为详情页独立按钮，绝不进入正片播放按钮的选源与自动探测链路。
    public static let defaultSource: JavPlaybackSource = .javPlayPro
    public static let preferredOrder: [JavPlaybackSource] = [.javPlayPro, .av123, .javDay, .jable, .cloud115]
    /// 正片播放按钮允许参与选源的内置线路（明确排除 PikPak 与 115 云播）。
    public static let primaryOrder: [JavPlaybackSource] = [.javPlayPro, .av123, .javDay, .jable]

    public var displayName: String {
        switch self {
        case .javPlayPro: return "JavPlayPro"
        case .av123: return "123AV"
        case .pikPak: return "PikPak"
        case .cloud115: return "115 云播"
        case .javDay: return "JavDay"
        case .jable: return "Jable"
        }
    }

    public var shortDetail: String {
        switch self {
        case .javPlayPro: return "容器解包线路"
        case .av123: return "123AV 清晰度 HLS 线路"
        case .pikPak: return "PikPak 磁力秒播线路"
        case .cloud115: return "115 离线下载与直链播放"
        case .javDay: return "正片直链线路"
        case .jable: return "浏览器过门 HLS 线路"
        }
    }
}

// MARK: - 封面比例

/// JavRanking / JavDay 实际封面尺寸为 800×539 / 800×538，二者统一按约 1.484 的原始比例展示，
/// 不再用 16:9 强行裁切，避免详情 hero 与列表卡片比例失真。
public enum JavCoverAspect {
    public static let ratio: Double = 800.0 / 539.0
}

public struct JavCategory: Identifiable, Hashable, Sendable {
    public let source: JavSourceKind
    public let title: String
    public let urlString: String

    public var id: String { source.rawValue + "|" + urlString }

    public init(source: JavSourceKind, title: String, urlString: String) {
        self.source = source
        self.title = title
        self.urlString = urlString
    }

    public var url: URL? { URL(string: urlString) }
}

// MARK: - 列表 / 详情模型

public struct JavStream: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let title: String
    public let urlString: String
    public let kind: String
    public let container: String
    public let headers: [String: String]
    public let preview: Bool
    public let playbackSource: JavPlaybackSource?
    /// 清晰度标签（4K / 1440P / 1080P / 720P / 480P / 360P / 具体高度P）；缺失时显示「未知」，不再回退「自动」。
    public let quality: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        urlString: String,
        kind: String,
        container: String = "",
        headers: [String: String] = [:],
        preview: Bool = false,
        playbackSource: JavPlaybackSource? = nil,
        quality: String = "未知"
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.kind = kind
        self.container = container
        self.headers = headers
        self.preview = preview
        self.playbackSource = playbackSource
        let trimmedQuality = quality.trimmingCharacters(in: .whitespacesAndNewlines)
        self.quality = (trimmedQuality.isEmpty || trimmedQuality == "自动") ? "未知" : trimmedQuality
    }

    enum CodingKeys: String, CodingKey {
        case id, title, urlString, kind, container, headers, preview, playbackSource, quality
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        urlString = try container.decode(String.self, forKey: .urlString)
        kind = try container.decode(String.self, forKey: .kind)
        self.container = try container.decodeIfPresent(String.self, forKey: .container) ?? ""
        headers = try container.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        preview = try container.decodeIfPresent(Bool.self, forKey: .preview) ?? false
        playbackSource = try container.decodeIfPresent(JavPlaybackSource.self, forKey: .playbackSource)
        let decodedQuality = try container.decodeIfPresent(String.self, forKey: .quality) ?? ""
        quality = (decodedQuality.isEmpty || decodedQuality == "自动") ? "未知" : decodedQuality
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(urlString, forKey: .urlString)
        try container.encode(kind, forKey: .kind)
        try container.encode(self.container, forKey: .container)
        try container.encode(headers, forKey: .headers)
        try container.encode(preview, forKey: .preview)
        try container.encodeIfPresent(playbackSource, forKey: .playbackSource)
        try container.encode(quality, forKey: .quality)
    }

    public var url: URL? { URL(string: urlString) }
    public var displayQuality: String {
        let trimmed = quality.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty || trimmed == "自动") ? "未知" : trimmed
    }

    /// 后台真实分辨率探测完成后生成同身份线路副本，仅替换清晰度标签与标题中的占位文字。
    public func withQuality(_ newQuality: String) -> JavStream {
        let normalized = newQuality.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized != "自动" else { return self }
        let updatedTitle = title.replacingOccurrences(of: "未知", with: normalized)
        return JavStream(
            id: id,
            title: updatedTitle,
            urlString: urlString,
            kind: kind,
            container: container,
            headers: headers,
            preview: preview,
            playbackSource: playbackSource,
            quality: normalized
        )
    }
}

/// JavRanking 源站评论条目（与本机详情解析、MOM-Cloud `reviews` 字段共用）。
public struct JavReview: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let author: String
    public let rating: Double?
    public let likes: Int
    public let content: String
    public let date: String

    public init(id: String, author: String, rating: Double?, likes: Int, content: String, date: String) {
        self.id = id
        self.author = author
        self.rating = rating
        self.likes = likes
        self.content = content
        self.date = date
    }
}

public struct JavItem: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let source: JavSourceKind
    public let identifier: String
    public var title: String
    public var code: String
    public var detailURLString: String
    public var coverURLString: String
    /// JavRanking 详情页剧照（samples）。旧版本地缓存没有该字段时保持 nil，解码兼容。
    public var stills: [String]?
    /// JavRanking 源站评论。旧版本地缓存没有该字段时保持 nil，解码兼容。
    public var reviews: [JavReview]?
    public var releaseDate: String
    public var score: String
    public var actors: [String]
    public var synopsis: String
    public var magnets: [String]
    /// JavRanking 磁力资源区标签（键为链接原文，值为如 ["LTX 去码"] / ["无码"]），用于 115 云播选链优先级。
    public var magnetTags: [String: [String]]?
    public var streams: [JavStream]
    public var previewOnly: Bool
    public var detailLoaded: Bool

    public init(
        source: JavSourceKind,
        identifier: String,
        title: String,
        code: String = "",
        detailURLString: String,
        coverURLString: String = "",
        stills: [String]? = nil,
        reviews: [JavReview]? = nil,
        releaseDate: String = "",
        score: String = "",
        actors: [String] = [],
        synopsis: String = "",
        magnets: [String] = [],
        magnetTags: [String: [String]]? = nil,
        streams: [JavStream] = [],
        previewOnly: Bool = false,
        detailLoaded: Bool = false
    ) {
        self.source = source
        self.identifier = identifier
        self.id = source.rawValue + ":" + identifier
        self.title = title
        self.code = code
        self.detailURLString = detailURLString
        self.coverURLString = coverURLString
        self.stills = stills
        self.reviews = reviews
        self.releaseDate = releaseDate
        self.score = score
        self.actors = actors
        self.synopsis = synopsis
        self.magnets = magnets
        self.magnetTags = magnetTags
        self.streams = streams
        self.previewOnly = previewOnly
        self.detailLoaded = detailLoaded
    }

    public var detailURL: URL? { URL(string: detailURLString) }
    public var coverURL: URL? { URL(string: coverURLString) }
    /// LTX精选（javcosmos 榜单卡片）始终走本机 javcosmos 源站详情与源站 HLS，不使用 JAV 内置四源。
    public var prefersLocalJavPlayback: Bool {
        detailURL?.host?.lowercased().contains("javcosmos.com") == true
    }

    /// javcosmos 作品 ID（详情链接 `/work/{id}`）；非 javcosmos 条目返回 nil。
    public var javcosmosWorkID: String? {
        guard prefersLocalJavPlayback, let detailURL else { return nil }
        for component in detailURL.pathComponents {
            if !component.isEmpty, component.allSatisfy(\.isNumber) { return component }
        }
        return nil
    }
    public var displayTitle: String {
        if !code.isEmpty && !title.uppercased().contains(code.uppercased()) {
            return "\(code) \(title)"
        }
        return title
    }
}

public struct JavPage: Sendable {
    public let items: [JavItem]
    public let page: Int
    public let hasMore: Bool

    public init(items: [JavItem], page: Int, hasMore: Bool) {
        self.items = items
        self.page = page
        self.hasMore = hasMore
    }
}

// MARK: - 错误

public enum JavError: LocalizedError, Sendable {
    case invalidURL
    case http(Int, String)
    case parse(String)
    case empty(String)
    case noPlayback(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "来源地址无效"
        case .http(let status, let host):
            return "站点 \(host) 返回 HTTP \(status)"
        case .parse(let message):
            return "页面解析失败：\(message)"
        case .empty(let message):
            return message
        case .noPlayback(let message):
            return message
        case .network(let message):
            return "网络请求失败：\(message)"
        }
    }
}

// MARK: - JPLP / JPVR 容器识别（JavPlayPro PNG 尾包）

public enum JavContainer {
    public static func isContainerURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "png" || ext == "jplp" || ext == "jpvr"
    }

    public static func dataHasMarker(_ data: Data, magic: String) -> Bool {
        guard !data.isEmpty, let marker = magic.data(using: .ascii) else { return false }
        return data.range(of: marker) != nil
    }

    /// IEND 后依次为 marker、版本、载荷长度（4 字节小端）、保留位与真实媒体字节。
    public static func payloadInfo(in data: Data, magic: String) -> (offset: Int, length: Int)? {
        guard !data.isEmpty, let marker = magic.data(using: .ascii) else { return nil }
        guard let found = data.range(of: marker) else { return nil }
        let location = found.lowerBound
        guard location + 16 <= data.count else { return nil }
        let bytes = Array(data[(location + 8)..<(location + 12)])
        let b0 = UInt32(bytes[0])
        let b1 = UInt32(bytes[1]) << 8
        let b2 = UInt32(bytes[2]) << 16
        let b3 = UInt32(bytes[3]) << 24
        let littleLength = b0 | b1 | b2 | b3
        let offset = location + 16
        guard offset <= data.count else { return nil }
        let declared = Int(littleLength)
        let available = data.count - offset
        let length = declared > 0 ? declared : available
        return (offset, min(length, available))
    }

    public static func extractPayload(from data: Data, magic: String) -> Data? {
        guard let info = payloadInfo(in: data, magic: magic), info.length > 0 else { return nil }
        return data.subdata(in: info.offset..<(info.offset + info.length))
    }
}
struct JavHostSheet: Identifiable {
    let host: String
    var id: String { host }
}