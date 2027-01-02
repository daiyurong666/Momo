import Foundation

// MARK: - 分类
/// 5.1 `PeachDiscoveryStore` 买瓜来源的四个入口：推荐 + 三个固定分类。
public struct BuyGuaCategory: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let route: String

    public init(id: String, title: String, route: String) {
        self.id = id
        self.title = title
        self.route = route
    }

    public static let recommend = BuyGuaCategory(id: "recommend", title: "推荐", route: "buygua://recommend")
    public static let hot = BuyGuaCategory(id: "rdsj", title: "热门大瓜", route: "buygua://category/rdsj")
    public static let mustSee = BuyGuaCategory(id: "bkdg", title: "必看大瓜", route: "buygua://category/bkdg")
    public static let daily = BuyGuaCategory(id: "mrds", title: "每日大赛", route: "buygua://category/mrds")

    public static let all: [BuyGuaCategory] = [.recommend, .hot, .mustSee, .daily]
}

// MARK: - 列表卡片
/// 对应 5.1 `PeachMediaItem` 中买瓜来源的字段子集：id / 标题 / 封面 / 发布日期 / 详情地址。
public struct BuyGuaItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let coverRemote: String
    public let dateText: String
    public let publishedRaw: String
    public let publishedTimestamp: Double
    public let detailURLString: String
    public let detailPath: String

    public init(
        id: String,
        title: String,
        coverRemote: String,
        dateText: String,
        publishedRaw: String,
        publishedTimestamp: Double,
        detailURLString: String,
        detailPath: String
    ) {
        self.id = id
        self.title = title
        self.coverRemote = coverRemote
        self.dateText = dateText
        self.publishedRaw = publishedRaw
        self.publishedTimestamp = publishedTimestamp
        self.detailURLString = detailURLString
        self.detailPath = detailPath
    }

    /// 与 5.1 `PeachDiscoveryDetailString` 对齐：来源 · 日期。
    public var detailLine: String {
        dateText.isEmpty ? "买瓜" : "买瓜 · \(dateText)"
    }
}

// MARK: - 正文块
public enum BuyGuaBlockKind: String, Hashable, Sendable {
    case text
    case image
    case video
}

/// 5.1 `PeachBuyGuaDetailViewController` 渲染的三类块：文本段落 / 加密图片 / 原站视频。
public struct BuyGuaBlock: Identifiable, Hashable, Sendable {
    public let id: String
    public let kind: BuyGuaBlockKind
    public let value: String
    public let alt: String

    public init(id: String, kind: BuyGuaBlockKind, value: String, alt: String = "") {
        self.id = id
        self.kind = kind
        self.value = value
        self.alt = alt
    }
}

public struct BuyGuaResolvedVideo: Equatable, Sendable {
    public let url: URL
    public let videoID: String
    public let format: String

    public init(url: URL, videoID: String, format: String) {
        self.url = url
        self.videoID = videoID
        self.format = format
    }
}

public struct BuyGuaListPage: Sendable {
    public let items: [BuyGuaItem]
    public let page: Int
    public let hasMore: Bool
    public let home: String
    public let rawCardCount: Int

    public init(items: [BuyGuaItem], page: Int, hasMore: Bool, home: String, rawCardCount: Int) {
        self.items = items
        self.page = page
        self.hasMore = hasMore
        self.home = home
        self.rawCardCount = rawCardCount
    }
}

public struct BuyGuaDetailResult: Sendable {
    public let blocks: [BuyGuaBlock]
    public let hasVideoBlock: Bool
    public let videoID: String?
    public let home: String
    public let rawBodyLength: Int

    public init(blocks: [BuyGuaBlock], hasVideoBlock: Bool, videoID: String?, home: String, rawBodyLength: Int) {
        self.blocks = blocks
        self.hasVideoBlock = hasVideoBlock
        self.videoID = videoID
        self.home = home
        self.rawBodyLength = rawBodyLength
    }
}

// MARK: - 错误
public enum BuyGuaError: LocalizedError, Sendable {
    case noAvailableLine
    case emptyList
    case emptyDetail
    case videoUnavailable
    case imageUnavailable
    case downloadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noAvailableLine: return "买瓜源站暂时无法连接，请稍后重试"
        case .emptyList: return "这个分类暂时没有内容"
        case .emptyDetail: return "正文加载失败，请稍后重试"
        case .videoUnavailable: return "这条内容没有可播放的视频或视频已失效"
        case .imageUnavailable: return "图片加载失败"
        case .downloadFailed(let reason): return "下载失败：\(reason)"
        }
    }
}