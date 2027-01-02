import Foundation
import MOMJav

/// LTX 精选榜单分类：
/// - 原站 LTX 专区：最近加入 / 评分最高；
/// - 原站三榜：日热度榜 / 周热度榜 / 销量榜。
public enum LTXSelectCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case recent
    case rated
    case daily
    case weekly
    case sales

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .recent: return "最近加入"
        case .rated: return "评分最高"
        case .daily: return "日热度榜"
        case .weekly: return "周热度榜"
        case .sales: return "销量榜"
        }
    }

    public var shortTitle: String {
        switch self {
        case .recent: return "最近"
        case .rated: return "评分"
        case .daily: return "日热度"
        case .weekly: return "周热度"
        case .sales: return "销量"
        }
    }

    public var summary: String {
        switch self {
        case .recent: return "原站 LTX 专区最近加入"
        case .rated: return "原站 LTX 专区评分最高"
        case .daily: return "当日播放热度"
        case .weekly: return "近 7 天播放热度"
        case .sales: return "FANZA 周销量榜"
        }
    }

    public var pagePath: String {
        switch self {
        case .recent: return "/zones/ltx"
        case .rated: return "/zones/ltx?sort=rated"
        case .daily: return "/rankings/daily"
        case .weekly: return "/rankings/weekly"
        case .sales: return "/rankings/dmm"
        }
    }

    public var heatLabel: String {
        switch self {
        case .recent: return "最近加入"
        case .rated: return "评分"
        case .daily: return "当日播放"
        case .weekly: return "近 7 天播放"
        case .sales: return "FANZA 周榜"
        }
    }

    public var isZoneListing: Bool {
        switch self {
        case .recent, .rated: return true
        case .daily, .weekly, .sales: return false
        }
    }
}

/// 单条榜单作品：封面用于瀑布流；点击进入 JavDetailView 后走本机 javcosmos 源站详情与 HLS 播放链路。
public struct LTXSelectItem: Identifiable, Decodable, Hashable, Sendable {
    public let rank: Int
    public let workID: String
    public let code: String
    public let title: String
    public let actor: String
    public let heat: Int
    public let coverURL: String
    public let detailURL: String
    public let score: Double
    public let releaseDate: String

    public var id: String { workID }

    enum CodingKeys: String, CodingKey {
        case rank, code, title, actor, heat, score
        case workID = "work_id"
        case coverURL = "cover_url"
        case detailURL = "detail_url"
        case releaseDate = "release_date"
    }

    public init(
        rank: Int,
        workID: String,
        code: String,
        title: String,
        actor: String,
        heat: Int,
        coverURL: String,
        detailURL: String,
        score: Double = 0,
        releaseDate: String = ""
    ) {
        self.rank = rank
        self.workID = workID
        self.code = code
        self.title = title
        self.actor = actor
        self.heat = heat
        self.coverURL = coverURL
        self.detailURL = detailURL
        self.score = score
        self.releaseDate = releaseDate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rank = (try? c.decode(Int.self, forKey: .rank)) ?? 0
        workID = (try? c.decode(String.self, forKey: .workID)) ?? ""
        code = (try? c.decode(String.self, forKey: .code)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        actor = (try? c.decode(String.self, forKey: .actor)) ?? ""
        heat = (try? c.decode(Int.self, forKey: .heat)) ?? 0
        coverURL = (try? c.decode(String.self, forKey: .coverURL)) ?? ""
        detailURL = (try? c.decode(String.self, forKey: .detailURL)) ?? ""
        if let value = try? c.decode(Double.self, forKey: .score) {
            score = value
        } else if let value = try? c.decode(Int.self, forKey: .score) {
            score = Double(value)
        } else {
            score = 0
        }
        releaseDate = (try? c.decode(String.self, forKey: .releaseDate)) ?? ""
    }

    public var displayCode: String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "#\(rank)" : trimmed
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return code }
        if !code.isEmpty, trimmed.uppercased() == code.uppercased() { return trimmed }
        return trimmed
    }

    public var actorLine: String {
        let trimmed = actor.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        return trimmed.components(separatedBy: "、").first ?? trimmed
    }

    public var scoreText: String {
        guard score > 0 else { return "" }
        return String(format: "%.1f", score)
    }

    /// 沿用 JAV 模块的详情外观，但详情/播放由本机 javcosmos 源站客户端解析：
    /// 直接走源站 prepare → sessions → HLS，不使用 JAV 内置四源线路。
    public var javItem: JavItem {
        let identifier = code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? workID : code
        return JavItem(
            source: .javranking,
            identifier: identifier,
            title: displayTitle,
            code: code,
            detailURLString: detailURL,
            coverURLString: coverURL,
            releaseDate: releaseDate,
            score: scoreText,
            actors: actor.isEmpty ? [] : actor.components(separatedBy: "、"),
            synopsis: "",
            magnets: [],
            magnetTags: nil,
            streams: [],
            previewOnly: true,
            detailLoaded: false
        )
    }
}

public struct LTXSelectResponse: Decodable, Sendable {
    public let ok: Bool?
    public let category: String?
    public let title: String?
    public let heatLabel: String?
    public let syncedAt: Int64?
    public let stale: Bool?
    public let total: Int?
    public let error: String?
    public let items: [LTXSelectItem]

    enum CodingKeys: String, CodingKey {
        case ok, category, title, stale, total, error, items
        case heatLabel = "heat_label"
        case syncedAt = "synced_at"
    }

    public init(
        ok: Bool?,
        category: String?,
        title: String?,
        heatLabel: String?,
        syncedAt: Int64?,
        stale: Bool?,
        total: Int?,
        error: String?,
        items: [LTXSelectItem]
    ) {
        self.ok = ok
        self.category = category
        self.title = title
        self.heatLabel = heatLabel
        self.syncedAt = syncedAt
        self.stale = stale
        self.total = total
        self.error = error
        self.items = items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try? c.decode(Bool.self, forKey: .ok)
        category = try? c.decode(String.self, forKey: .category)
        title = try? c.decode(String.self, forKey: .title)
        heatLabel = try? c.decode(String.self, forKey: .heatLabel)
        syncedAt = try? c.decode(Int64.self, forKey: .syncedAt)
        stale = try? c.decode(Bool.self, forKey: .stale)
        total = try? c.decode(Int.self, forKey: .total)
        error = try? c.decode(String.self, forKey: .error)
        items = (try? c.decode([LTXSelectItem].self, forKey: .items)) ?? []
    }
}

public enum LTXSelectError: LocalizedError, Sendable {
    case notReady(String)

    public var errorDescription: String? {
        switch self {
        case .notReady(let message):
            return message
        }
    }
}
