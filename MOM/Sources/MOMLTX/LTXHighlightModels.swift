import Foundation

/// MOM-Cloud「LTX高分推荐」单条下载资源。
/// 后端统一把 owner 为 `LTXLTX 无码（推荐）` 的资源排在前面，且条目 tags 必含 `ltx`。
public struct LTXHighlightResource: Codable, Hashable, Sendable, Identifiable {
    public var id: String { link }

    public let link: String
    public let type: String
    public let size: Int64
    public let sizeText: String
    public let title: String
    public let owner: String
    public let tags: [String]
    public let isLTX: Bool
    public let provider: String
    public let quality: String
    public let uncensored: Bool
    public let subtitle: Bool
    public let published: String

    enum CodingKeys: String, CodingKey {
        case link, type, size, title, owner, tags, provider, quality, uncensored, subtitle, published
        case sizeText = "size_text"
        case isLTX = "is_ltx"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        link = (try? c.decode(String.self, forKey: .link)) ?? ""
        type = (try? c.decode(String.self, forKey: .type)) ?? ""
        if let value = try? c.decode(Int64.self, forKey: .size) {
            size = value
        } else if let value = try? c.decode(Double.self, forKey: .size), value.isFinite {
            size = Int64(value)
        } else {
            size = 0
        }
        sizeText = (try? c.decode(String.self, forKey: .sizeText)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        owner = (try? c.decode(String.self, forKey: .owner)) ?? ""
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        isLTX = (try? c.decode(Bool.self, forKey: .isLTX)) ?? false
        provider = (try? c.decode(String.self, forKey: .provider)) ?? ""
        quality = (try? c.decode(String.self, forKey: .quality)) ?? ""
        uncensored = (try? c.decode(Bool.self, forKey: .uncensored)) ?? false
        subtitle = (try? c.decode(Bool.self, forKey: .subtitle)) ?? false
        published = (try? c.decode(String.self, forKey: .published)) ?? ""
    }

    public var isMagnet: Bool {
        type.lowercased() == "magnet" || link.lowercased().hasPrefix("magnet:")
    }

    public var isEd2k: Bool {
        type.lowercased() == "ed2k" || link.lowercased().hasPrefix("ed2k:")
    }

    public var typeLabel: String {
        if isMagnet { return "磁力" }
        if isEd2k { return "ed2k" }
        return type.isEmpty ? "链接" : type
    }

    public var hasLTXTag: Bool {
        isLTX || tags.contains { $0.lowercased() == "ltx" }
    }

    public var ownerDisplay: String {
        let trimmed = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? (hasLTXTag ? LTXHighlightDefaults.owner : "其他来源") : trimmed
    }

    public var displayTags: [String] {
        var result: [String] = []
        if hasLTXTag { result.append("ltx") }
        for tag in tags where !tag.isEmpty && tag.lowercased() != "ltx" && !result.contains(tag) {
            result.append(tag)
        }
        return result
    }
}

public enum LTXHighlightDefaults {
    public static let owner = "LTXLTX 无码（推荐）"
    public static let tag = "ltx"
}

/// MOM-Cloud「LTX高分推荐」条目：javcosmos 评分榜作品 + 封面 + 剧照 + 磁力 / ed2k。
public struct LTXHighlightItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { workID }

    public let workID: String
    public let code: String
    public let title: String
    public let titleJA: String
    public let score: Double
    public let releaseDate: String
    public let durationMinutes: Int
    public let maker: String
    public let series: String
    public let actresses: [String]
    public let genres: [String]
    public let tags: [String]
    public let owner: String
    public let coverURL: String
    public let rawStills: [String]
    public let stills: [String]
    public let detailURL: String
    public let magnet: String
    public let ed2k: String
    public let resources: [LTXHighlightResource]
    public let hasLinks: Bool
    public let hasSubtitles: Bool
    public let linksCheckedAt: Int64
    public let linkError: String
    public let updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case workID = "work_id"
        case code, title, score, maker, series, actresses, genres, tags, owner, stills, magnet, ed2k, resources
        case titleJA = "title_ja"
        case releaseDate = "release_date"
        case durationMinutes = "duration_minutes"
        case coverURL = "cover_url"
        case rawStills = "raw_stills"
        case detailURL = "detail_url"
        case hasLinks = "has_links"
        case hasSubtitles = "has_subtitles"
        case linksCheckedAt = "links_checked_at"
        case linkError = "link_error"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workID = (try? c.decode(String.self, forKey: .workID)) ?? ""
        code = (try? c.decode(String.self, forKey: .code)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        titleJA = (try? c.decode(String.self, forKey: .titleJA)) ?? ""
        if let value = try? c.decode(Double.self, forKey: .score) {
            score = value
        } else if let value = try? c.decode(Int.self, forKey: .score) {
            score = Double(value)
        } else {
            score = 0
        }
        releaseDate = (try? c.decode(String.self, forKey: .releaseDate)) ?? ""
        durationMinutes = (try? c.decode(Int.self, forKey: .durationMinutes)) ?? 0
        maker = (try? c.decode(String.self, forKey: .maker)) ?? ""
        series = (try? c.decode(String.self, forKey: .series)) ?? ""
        actresses = (try? c.decode([String].self, forKey: .actresses)) ?? []
        genres = (try? c.decode([String].self, forKey: .genres)) ?? []
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        owner = (try? c.decode(String.self, forKey: .owner)) ?? LTXHighlightDefaults.owner
        coverURL = (try? c.decode(String.self, forKey: .coverURL)) ?? ""
        rawStills = (try? c.decode([String].self, forKey: .rawStills)) ?? []
        stills = (try? c.decode([String].self, forKey: .stills)) ?? []
        detailURL = (try? c.decode(String.self, forKey: .detailURL)) ?? ""
        magnet = (try? c.decode(String.self, forKey: .magnet)) ?? ""
        ed2k = (try? c.decode(String.self, forKey: .ed2k)) ?? ""
        resources = (try? c.decode([LTXHighlightResource].self, forKey: .resources)) ?? []
        hasLinks = (try? c.decode(Bool.self, forKey: .hasLinks)) ?? !resources.isEmpty
        hasSubtitles = (try? c.decode(Bool.self, forKey: .hasSubtitles)) ?? false
        if let value = try? c.decode(Int64.self, forKey: .linksCheckedAt) {
            linksCheckedAt = value
        } else if let value = try? c.decode(Double.self, forKey: .linksCheckedAt), value.isFinite {
            linksCheckedAt = Int64(value)
        } else {
            linksCheckedAt = 0
        }
        linkError = (try? c.decode(String.self, forKey: .linkError)) ?? ""
        if let value = try? c.decode(Int64.self, forKey: .updatedAt) {
            updatedAt = value
        } else if let value = try? c.decode(Double.self, forKey: .updatedAt), value.isFinite {
            updatedAt = Int64(value)
        } else {
            updatedAt = 0
        }
    }

    public var displayTitle: String {
        let zh = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !zh.isEmpty { return zh }
        let ja = titleJA.trimmingCharacters(in: .whitespacesAndNewlines)
        return ja.isEmpty ? code : ja
    }

    public var displayCode: String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "LTX-\(workID)" : trimmed
    }

    public var scoreText: String {
        guard score > 0 else { return "" }
        return String(format: "%.1f", score)
    }

    public var ownerDisplay: String {
        let trimmed = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? LTXHighlightDefaults.owner : trimmed
    }

    public var hasLTXTag: Bool {
        tags.contains { $0.lowercased() == "ltx" } || resources.contains(where: \.hasLTXTag)
    }

    public var displayTags: [String] {
        var result = ["ltx"]
        if hasSubtitles { result.append("中文字幕") }
        for tag in tags where !tag.isEmpty && !result.contains(tag) {
            result.append(tag)
        }
        return result
    }

    /// LTX 资源优先；同组内磁力排在 ed2k 前面，确保默认第一顺位始终是 LTX 磁力。
    public var sortedResources: [LTXHighlightResource] {
        let indexed = resources.enumerated().filter { !$0.element.link.isEmpty }
        return indexed.sorted { lhs, rhs in
            let lp = Self.priority(lhs.element)
            let rp = Self.priority(rhs.element)
            if lp != rp { return lp < rp }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    public var primaryResource: LTXHighlightResource? {
        sortedResources.first
    }

    public var primaryMagnet: LTXHighlightResource? {
        sortedResources.first(where: \.isMagnet)
    }

    public var primaryEd2k: LTXHighlightResource? {
        sortedResources.first(where: \.isEd2k)
    }

    private static func priority(_ resource: LTXHighlightResource) -> Int {
        if resource.hasLTXTag && resource.isMagnet { return 0 }
        if resource.hasLTXTag { return 1 }
        if resource.isMagnet { return 2 }
        if resource.isEd2k { return 3 }
        return 4
    }
}

/// `/api/ltx/highlights` 响应。
struct LTXHighlightListEnvelope: Decodable {
    let ok: Bool?
    let items: [LTXHighlightItem]
    let total: Int
    let syncedAt: Int64
    let linksReady: Int?
    let stale: Bool?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, items, total, stale, error
        case syncedAt = "synced_at"
        case linksReady = "links_ready"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try? c.decode(Bool.self, forKey: .ok)
        items = (try? c.decode([LTXHighlightItem].self, forKey: .items)) ?? []
        total = (try? c.decode(Int.self, forKey: .total)) ?? items.count
        if let value = try? c.decode(Int64.self, forKey: .syncedAt) {
            syncedAt = value
        } else if let value = try? c.decode(Double.self, forKey: .syncedAt), value.isFinite {
            syncedAt = Int64(value)
        } else {
            syncedAt = 0
        }
        linksReady = try? c.decode(Int.self, forKey: .linksReady)
        stale = try? c.decode(Bool.self, forKey: .stale)
        error = try? c.decode(String.self, forKey: .error)
    }
}

struct LTXHighlightItemEnvelope: Decodable {
    let ok: Bool?
    let item: LTXHighlightItem?
    let error: String?
}

/// 列表分页结果。
public struct LTXHighlightPage: Sendable {
    public let items: [LTXHighlightItem]
    public let total: Int
    public let syncedAt: Int64
    public let linksReady: Int
    public let stale: Bool
}