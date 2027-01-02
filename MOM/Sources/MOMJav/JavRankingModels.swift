import Foundation

// MARK: - JavRanking 全站模型

struct JavRankingActorRef: Codable, Hashable, Identifiable {
    let slug: String
    let name: String
    var gender: String?

    var id: String { slug }

    var isFemale: Bool {
        let value = (gender ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value == "female" || value == "女" || value == "actress"
    }
}

struct JavRankingVideo: Codable, Hashable, Identifiable {
    var videoId: Int?
    var code: String?
    var title: String
    var score: Int?
    var rank: Int?
    var coverUrl: String?
    var releaseDate: String?
    var actorLinks: [JavRankingActorRef]?
    var scope: String?
    var hasSub: Bool?
    var hasLtx: Bool?
    var has4k: Bool?
    var isSolo: Bool?
    var hasDownloadResource: Bool?

    var id: String {
        if let videoId { return String(videoId) }
        if let code, !code.isEmpty { return "code-" + code }
        return "title-" + title
    }

    init(
        videoId: Int? = nil,
        code: String? = nil,
        title: String,
        score: Int? = nil,
        rank: Int? = nil,
        coverUrl: String? = nil,
        releaseDate: String? = nil,
        actorLinks: [JavRankingActorRef]? = nil,
        scope: String? = nil,
        hasSub: Bool? = nil,
        hasLtx: Bool? = nil,
        has4k: Bool? = nil,
        isSolo: Bool? = nil,
        hasDownloadResource: Bool? = nil
    ) {
        self.videoId = videoId
        self.code = code
        self.title = title
        self.score = score
        self.rank = rank
        self.coverUrl = coverUrl
        self.releaseDate = releaseDate
        self.actorLinks = actorLinks
        self.scope = scope
        self.hasSub = hasSub
        self.hasLtx = hasLtx
        self.has4k = has4k
        self.isSolo = isSolo
        self.hasDownloadResource = hasDownloadResource
    }

    /// 仅女优：封面下方与详情页演员区域只展示 female 标记的演员。
    var femaleActorLinks: [JavRankingActorRef] {
        (actorLinks ?? []).filter(\.isFemale)
    }

    var javItem: JavItem {
        let identifier = videoId.map(String.init) ?? code ?? title
        return JavItem(
            source: .javranking,
            identifier: identifier,
            title: title,
            code: code ?? "",
            detailURLString: "https://javranking.cc/zh-hans/videos/\(identifier)/",
            coverURLString: coverUrl ?? "",
            releaseDate: releaseDate ?? "",
            score: score.map(String.init) ?? "",
            actors: femaleActorLinks.map(\.name),
            synopsis: title,
            previewOnly: true,
            detailLoaded: false
        )
    }

    var isUpcoming: Bool {
        guard let releaseDate, !releaseDate.isEmpty else { return false }
        let today = JavRankingDate.todayString()
        if releaseDate > today && !(hasDownloadResource ?? false) { return true }
        return false
    }

    var displayScore: String {
        guard let score, score > 0 else { return "" }
        return "\(score) 分"
    }
}

enum JavRankingDate {
    static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func todayString() -> String {
        formatter.string(from: Date())
    }

    static func age(from birthDate: String) -> Int? {
        guard let date = formatter.date(from: birthDate) else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        return calendar.dateComponents([.year], from: date, to: Date()).year
    }
}

// MARK: - 路线

enum JavRankingRoute: Hashable {
    case rankings
    case ranking(String)
    case curated
    case curatedDetail(String)
    case awardedVideos(region: String)
    case actors(region: String)
    case actor(String)
    case uhd
    case makers(region: String)
    case maker(String)
    case search(String)

    static func from(href: String) -> JavRankingRoute? {
        let full: String
        if href.hasPrefix("http") {
            full = href
        } else if href.hasPrefix("/") {
            full = "https://javranking.cc" + href
        } else {
            full = "https://javranking.cc/" + href
        }
        guard let components = URLComponents(string: full) else { return nil }
        let path = components.path
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[0] == "zh-hans" else { return nil }
        let section = parts[1]
        let tail = parts.count > 2 ? parts[2] : ""
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if query[item.name] == nil { query[item.name] = item.value ?? "" }
        }
        switch section {
        case "rankings":
            return tail.isEmpty ? .rankings : .ranking(tail)
        case "curated":
            return tail.isEmpty ? .curated : .curatedDetail(tail)
        case "most-awarded-videos":
            return .awardedVideos(region: query["tab"] == "western" ? "western" : "jav")
        case "most-awarded-actors":
            return .actors(region: query["tab"] == "western" ? "western" : "jav")
        case "actors":
            return tail.isEmpty ? .actors(region: "jav") : .actor(tail)
        case "4k":
            return .uhd
        case "most-awarded-makers":
            return .makers(region: query["tab"] == "western" ? "western" : "jav")
        case "makers":
            return tail.isEmpty ? .makers(region: "jav") : .maker(tail)
        case "search":
            return .search(query["q"] ?? "")
        default:
            return nil
        }
    }
}

// MARK: - 首页

struct JavRankingHomeRankingLink: Identifiable, Hashable, Codable {
    let slug: String
    let title: String
    let badge: String?
    let coverURL: String
    var id: String { slug }
}

struct JavRankingHomeActorPreview: Identifiable, Hashable, Codable {
    let slug: String
    let name: String
    let score: String
    let specs: String
    let videos: [JavRankingVideo]
    var id: String { slug }
}

struct JavRankingHomeSection: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let moreHref: String?
    var videos: [JavRankingVideo]
    var shufflePool: [JavRankingVideo]?
}

struct JavRankingHomeData: Codable {
    var sections: [JavRankingHomeSection]
    let rankingLinks: [JavRankingHomeRankingLink]
    let actorPreviews: [JavRankingHomeActorPreview]
    let discoveryPool: [JavRankingVideo]
}

// MARK: - 榜单目录

enum JavRankingCardStyle: String {
    case featured
    case month
    case year
    case standard
}

struct JavRankingDirectoryCard: Identifiable, Hashable {
    let slug: String
    let title: String
    let source: String
    let scope: String
    let searchText: String
    let countText: String
    let badge: String?
    let coverURL: String
    let posters: [String]
    let style: JavRankingCardStyle
    let yearText: String?
    let monthText: String?
    let sectionTitle: String

    var id: String { slug }

    var route: JavRankingRoute? {
        JavRankingRoute.from(href: "/zh-hans/rankings/\(slug)/")
    }
}

struct JavRankingDirectorySection: Identifiable, Hashable {
    let id: String
    let title: String
    let cards: [JavRankingDirectoryCard]
}

struct JavRankingDirectoryData {
    let title: String
    let subtitle: String
    let sections: [JavRankingDirectorySection]
}

// MARK: - 专栏 / 合集

struct JavCuratedCard: Identifiable, Hashable {
    let slug: String
    let subtitle: String
    let title: String
    let ambientURL: String
    let heroURL: String
    let codes: [(Int, String)]

    var id: String { slug }

    static func == (lhs: JavCuratedCard, rhs: JavCuratedCard) -> Bool {
        lhs.slug == rhs.slug && lhs.codes.map(\.1) == rhs.codes.map(\.1)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(slug)
        for code in codes { hasher.combine(code.1) }
    }
}

struct JavCollectionData {
    let title: String
    let badge: String?
    let items: [JavRankingVideo]
    let hasSortTabs: Bool
    let isCurated: Bool
}

// MARK: - 女优 / 片商

struct JavRankingActor: Identifiable, Hashable {
    let id: Int
    let name: String
    let slug: String
    let avatarURL: String
    let aliases: [String]
    let score: Int
    let rank: Int
    let filmCount: Int
    let birthDate: String
    let height: Int
    let cup: String
    let topVideos: [JavRankingVideo]

    var specs: String {
        var parts: [String] = []
        if height > 0 { parts.append("\(height)cm") }
        if !cup.isEmpty { parts.append("\(cup)罩杯") }
        return parts.joined(separator: " · ")
    }
}

struct JavRankingActorData {
    let region: String
    let total: Int
    let actors: [JavRankingActor]
}

struct JavActorGuide: Identifiable, Hashable {
    let code: String
    let badge: String
    let reason: String
    let videoId: Int?
    let coverURL: String
    var id: String { code + badge + reason }
}

struct JavActorTrivia: Identifiable, Hashable {
    let title: String
    let content: String
    let sourceLabel: String
    let sourceURL: String
    var id: String { title + content }
}

struct JavActorTimelineEvent: Identifiable, Hashable {
    let date: String
    let event: String
    var id: String { date + event }
}

struct JavActorDetailData {
    let slug: String
    let name: String
    let avatarURL: String
    let rankText: String
    let scoreText: String
    let aliases: [String]
    let status: String
    let specs: [String]
    let summary: String
    let works: [JavRankingVideo]
    let guides: [JavActorGuide]
    let trivia: [JavActorTrivia]
    let timeline: [JavActorTimelineEvent]
}

struct JavRankingMakerActress: Identifiable, Hashable, Codable {
    let id: Int?
    let name: String
    let slug: String
    let filmCount: Int?

    var identity: String { slug.isEmpty ? name : slug }
}

struct JavRankingMaker: Identifiable, Hashable, Codable {
    let id: Int?
    let region: String?
    let name: String
    let slug: String
    let score: Int
    let rank: Int
    let rankedVideoCount: Int
    let topActresses: [JavRankingMakerActress]
    let representativeVideos: [JavRankingVideo]?

    var identity: String { slug.isEmpty ? name : slug }
}

struct JavRankingMakerData: Codable {
    let region: String?
    let total: Int
    let makers: [JavRankingMaker]
}

struct JavMakerDetailData {
    let slug: String
    let name: String
    let rankText: String
    let scoreText: String
    let works: [JavRankingVideo]
}

// MARK: - 神作榜 / 4K

struct JavMostAwardedVideosData: Codable {
    let total: Int
    let pageSize: Int
    let videos: [JavRankingVideo]
}

struct JavUHDZoneData {
    let total: Int
    let pageSize: Int
    let videos: [JavRankingVideo]
}

struct JavUHDZonePage {
    let total: Int
    let totalPages: Int
    let pageSize: Int
    let page: Int
    let videos: [JavRankingVideo]
}

// MARK: - 本地关注

enum JavRankingFollowStore {
    private static let key = "MOMJav.RankingFollows.v1"

    static func isFollowing(_ id: String) -> Bool {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? []).contains(id)
    }

    static func toggle(_ id: String) -> Bool {
        var set = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        let following: Bool
        if set.contains(id) {
            set.remove(id)
            following = false
        } else {
            set.insert(id)
            following = true
        }
        UserDefaults.standard.set(Array(set), forKey: key)
        return following
    }
}

extension JavRankingVideo {
    var displayTitle: String {
        guard let code, !code.isEmpty else { return title }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.uppercased().hasPrefix(code.uppercased()) else { return trimmed }
        var rest = String(trimmed.dropFirst(code.count))
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " :：-·."))
        return rest.isEmpty ? trimmed : rest
    }

    var scoreValue: Int { score ?? 0 }
}
