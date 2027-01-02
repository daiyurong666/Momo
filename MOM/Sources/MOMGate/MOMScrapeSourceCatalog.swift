import Foundation

/// 5.1 全部 34 个刮削源注册表（PeachScraperSource.m definitions 逐项转录）：
/// 过门能力页按分类展示；MOMPeach 的 PeachScraperSourceKind 直接复用本表，避免两处源名称/域名漂移。
public enum MOMScrapeSourceCategory: String, CaseIterable, Sendable, Identifiable {
    case official
    case fc2Amateur
    case index
    case western

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .official: return "官方片商 / 官方镜像"
        case .fc2Amateur: return "FC2 / 素人 / 存档"
        case .index: return "综合索引 / 资料站"
        case .western: return "欧美来源（独立服务）"
        }
    }

    public var symbol: String {
        switch self {
        case .official: return "building.columns"
        case .fc2Amateur: return "person.2"
        case .index: return "list.bullet.rectangle"
        case .western: return "globe.americas"
        }
    }
}

public struct MOMScrapeSourceInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let baseURLString: String
    public let host: String
    public let category: MOMScrapeSourceCategory
    public let needsCredential: Bool
    public let detail: String
}

public enum MOMScrapeSourceCatalog {
    public static let all: [MOMScrapeSourceInfo] = [
        // 官方片商 / 官方镜像（10）
        info("dmm", "DMM", "https://api.video.dmm.co.jp", .official, false, "GraphQL 官方 API"),
        info("fanza", "FANZA", "https://www.dmm.co.jp", .official, false, "www.dmm.co.jp digital/videoa"),
        info("1pondo", "一本道", "https://www.1pondo.tv", .official, false, "无码片商官网"),
        info("kmib", "K-MIB 官网", "https://www.k-mib.com/", .official, false, "韩国 MIB 官网"),
        info("r18dev", "r18.dev", "https://r18.dev", .official, false, "官方镜像 / 元数据"),
        info("prestige", "Prestige", "https://www.prestige-av.com", .official, false, "片商官网"),
        info("mgstage", "MGStage", "https://www.mgstage.com", .official, false, "MGS 素人系片商官网"),
        info("faleno", "FALENO", "https://faleno.jp", .official, false, "片商官网"),
        info("dahlia", "DAHLIA", "https://dahlia-av.jp", .official, false, "片商官网"),
        info("makers", "片商官网（29 家）", "https://www.s1s1s1.com", .official, false, "29 厂牌路由"),
        // FC2 / 素人 / 存档（9）
        info("fc2", "FC2", "https://adult.contents.fc2.com", .fc2Amateur, false, "FC2 官方"),
        info("fc2cmadb", "FC2CMADB", "https://fc2cmadb.com", .fc2Amateur, false, "FC2 元数据库"),
        info("fc2ppvdb", "FC2PPV-DB", "https://fc2ppv-db.com", .fc2Amateur, false, "FC2 PPV 资料库"),
        info("fc2club", "FC2Club", "https://fc2club.top", .fc2Amateur, false, "社区存档站"),
        info("javten", "JAVten", "https://javten.com", .fc2Amateur, false, "FC2 / 素人索引"),
        info("javarchive", "JavArchive", "https://javarchive.com", .fc2Amateur, false, "FC2 存档站"),
        info("sougouwiki", "素人系総合 Wiki", "https://seesaawiki.jp/w/sougouwiki/", .fc2Amateur, false, "素人 Wiki"),
        info("av_neme", "このAV女優の名前教えてwiki", "https://seesaawiki.jp/av_neme/", .fc2Amateur, false, "素人 Wiki"),
        info("av_name", "AV女優の名前特定wiki", "https://seesaawiki.jp/av_name/", .fc2Amateur, false, "素人 Wiki"),
        // 综合索引 / 资料站（10）
        info("javranking", "JavRanking", "https://javranking.cc/zh-hans/", .index, false, "榜单 / 详情 / 剧照优先源"),
        info("jable", "Jable", "https://jable.tv/", .index, false, "索引 / 播放站"),
        info("whos", "whos.tv", "https://whos.tv/", .index, false, "索引站"),
        info("avbase", "AVBase", "https://www.avbase.net", .index, false, "AV 资料库"),
        info("javbus", "JavBus", "https://www.javbus.com", .index, false, "综合索引"),
        info("javdb", "JavDB", "https://javdb.com", .index, false, "综合索引"),
        info("javlibrary", "JAVLibrary", "https://www.javlibrary.com/cn/", .index, false, "华语资料库"),
        info("freejavbt", "FreeJavBT", "https://freejavbt.com", .index, false, "社区转载站"),
        info("airav", "AIRAV", "https://airavmk.com", .index, false, "社区转载站"),
        info("avsox", "AVSOX", "https://avsox.click", .index, false, "无码转载索引"),
        // 欧美来源（3）
        info("stashdb", "StashDB", "https://stashdb.org", .western, true, "欧美独立服务 · 需 API Key"),
        info("theporndb", "ThePornDB", "https://theporndb.net", .western, true, "欧美独立服务 · 需 API Key"),
        info("vixen-network", "Vixen Media Group", "https://www.vixen.com", .western, false, "欧美片商官方"),
    ]

    private static let index: [String: MOMScrapeSourceInfo] = {
        Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    }()

    public static func info(id: String) -> MOMScrapeSourceInfo? { index[id] }

    public static func sources(in category: MOMScrapeSourceCategory) -> [MOMScrapeSourceInfo] {
        all.filter { $0.category == category }
    }

    private static func info(_ id: String, _ title: String, _ baseURL: String, _ category: MOMScrapeSourceCategory, _ needsCredential: Bool, _ detail: String) -> MOMScrapeSourceInfo {
        let host = URL(string: baseURL)?.host?.lowercased() ?? baseURL
        return MOMScrapeSourceInfo(id: id, title: title, baseURLString: baseURL, host: host, category: category, needsCredential: needsCredential, detail: detail)
    }
}
