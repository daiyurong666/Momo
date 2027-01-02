import Foundation

// MARK: - 快闪条目
/// 目标站点是 Next.js 的 RSC 页面，条目以对象形式内嵌在 HTML 里，
/// 形如 {"id":746692,"url_cd":"…","url":"https://video.twimg.com/…/x.mp4?tag=29",
///      "time":16,"thumbnail":"https://pbs.twimg.com/…jpg","pv":"10", …}
/// 因此不需要跑 JS，按对象切块后逐字段正则即可。
struct FlashItem: Identifiable, Hashable, Codable {
    let id: Int
    /// 站点条目的短码（url_cd），用于查询轻量媒体元数据确认标签/动漫归属。
    let urlCode: String?
    let videoURL: URL
    let thumbURL: URL?
    let duration: Int          // 秒
    let account: String?
    /// 站点记录直接标注的动漫标题；非空即属于动漫内容。
    let animeTitle: String?
    let views: Int             // 站点上的播放量（pv）
    let favorites: Int         // 站点上的收藏量（favorite）
    let pageURL: URL?

    /// 下载文件名使用原文件标题：优先取原始视频 URL 的文件名，空时回退站点编号。
    var downloadTitle: String {
        let raw = videoURL.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != "/", trimmed.count > 1 {
            return trimmed
        }
        return "快闪-\(id)"
    }
}

// MARK: - 轻量媒体元数据（/api/media/{url_cd}）
/// 列表页只带基础字段，不带标签；详情页 HTML 过大。
/// 站点提供 /api/media/{url_cd} 小体积 JSON，包含 time、anime_title 与 tags，可在首屏并行补齐过滤依据。
struct FlashMediaMetadata: Decodable {
    let time: Int?
    let animeTitle: String?
    let tags: [FlashMediaTag]?

    enum CodingKeys: String, CodingKey {
        case time
        case animeTitle = "anime_title"
        case tags
    }
}

struct FlashMediaTag: Decodable {
    let tagID: Int
    let name: String?
    let nameZhCN: String?
    let nameZhTW: String?
    let code: String?

    enum CodingKeys: String, CodingKey {
        case tagID = "tag_id"
        case name
        case nameZhCN = "name_zh_cn"
        case nameZhTW = "name_zh_tw"
        case code
    }
}

// MARK: - 内容过滤规则
/// 快闪过滤：时长必须大于 20 秒（20 秒及以下全部剔除），并剔除动漫、动画内容。
/// 动漫/动画判定同时覆盖：列表 anime_title、文字关键词、媒体元数据 anime_title 与站点动漫标签（tag_id = 7）。
enum FlashContentFilter {
    static let minimumExclusiveDuration = 20
    /// 站点“动漫 / 二次元”分类标签 ID。
    static let animeTagIDs: Set<Int> = [7]
    /// 账号名/标签名/标题命中的动漫、动画关键词。
    static let animeKeywords: [String] = [
        "anime",
        "animation",
        "animated",
        "cartoon",
        "hentai",
        "mmd",
        "3dcg",
        "2dcg",
        "acg",
        "动漫",
        "动画",
        "二次元",
        "里番",
        "アニメ"
    ]

    /// 仅凭列表字段即可完成的过滤：时长 > 20 秒，且列表未标注动漫或命中动漫关键词。
    static func allowsBeforeMetadata(_ item: FlashItem) -> Bool {
        guard item.duration > minimumExclusiveDuration else { return false }
        if let title = normalized(item.animeTitle), containsAnimeKeyword(in: title) { return false }
        if let account = normalized(item.account), containsAnimeKeyword(in: account) { return false }
        return true
    }

    /// 解析 /api/media/{url_cd} 返回的轻量 JSON。
    static func parseMetadata(_ data: Data) -> FlashMediaMetadata? {
        try? JSONDecoder().decode(FlashMediaMetadata.self, from: data)
    }

    /// 元数据判定：时长为 20 秒及以下、带 anime_title、或带站点动漫标签/动漫关键词标签均视为应过滤。
    static func isBlocked(metadata: FlashMediaMetadata) -> Bool {
        if let time = metadata.time, time <= minimumExclusiveDuration { return true }
        if let title = normalized(metadata.animeTitle), containsAnimeKeyword(in: title) { return true }
        for tag in metadata.tags ?? [] {
            if animeTagIDs.contains(tag.tagID) { return true }
            let tagText = [tag.name, tag.nameZhCN, tag.nameZhTW, tag.code]
                .compactMap { normalized($0) }
                .joined(separator: " ")
            if containsAnimeKeyword(in: tagText) { return true }
        }
        return false
    }

    static func containsAnimeKeyword(in raw: String) -> Bool {
        let lower = raw.lowercased()
        for keyword in animeKeywords where lower.contains(keyword) {
            return true
        }
        return false
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "null" { return nil }
        return trimmed
    }
}

// MARK: - 解析
enum FlashParser {
    /// HTML 里双引号被转义成 \"，先还原再匹配
    static func parse(_ html: String) -> [FlashItem] {
        let text = html.replacingOccurrences(of: "\\\"", with: "\"")
        let ns = text as NSString

        // 以 "id":123,"url_cd": 作为一条记录的开头
        guard let head = try? NSRegularExpression(pattern: #""id":(\d+),"url_cd":"#) else {
            return []
        }
        let heads = head.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !heads.isEmpty else { return [] }

        var seen = Set<Int>()
        var items: [FlashItem] = []

        for (i, h) in heads.enumerated() {
            guard h.numberOfRanges == 2,
                  let id = Int(ns.substring(with: h.range(at: 1))) else { continue }
            if !seen.insert(id).inserted { continue }

            // 记录块：本条开头到下一条开头（最后一条给足 4000 字符窗口）
            let start = h.range.location
            let limit = i + 1 < heads.count ? heads[i + 1].range.location : min(ns.length, start + 4000)
            guard limit > start else { continue }
            let chunk = ns.substring(with: NSRange(location: start, length: limit - start))

            guard let video = URL(string: field(#""url":"(https://video\.twimg\.com/[^"]+)""#, chunk) ?? "")
            else { continue }

            let secs = Int(field(#""time":(\d+),"#, chunk) ?? "") ?? 0
            let thumb = field(#""thumbnail":"(https://pbs\.twimg\.com/[^"]+)""#, chunk)
            let account = field(#""tweet_account":"([^"]+)""#, chunk)
            let urlCode = field(#""url_cd":"([^"]+)""#, chunk)
            let animeTitle = field(#""anime_title":"((?:[^"\\]|\\.)*)""#, chunk)
            let pv = Int(field(#""pv":"?(\d+)"?"#, chunk) ?? "") ?? 0
            let fav = Int(field(#""favorite":"?(\d+)"?"#, chunk) ?? "") ?? 0

            items.append(
                FlashItem(
                    id: id,
                    urlCode: normalizedOptional(urlCode),
                    videoURL: video,
                    thumbURL: thumb.flatMap(URL.init(string:)),
                    duration: secs,
                    account: normalizedOptional(account),
                    animeTitle: normalizedOptional(animeTitle),
                    views: pv,
                    favorites: fav,
                    pageURL: nil
                )
            )
        }

        return items
    }

    /// 取第一个捕获组
    private static func field(_ pattern: String, _ text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
              m.numberOfRanges > 1 else { return nil }
        let value = (text as NSString).substring(with: m.range(at: 1))
        return value.isEmpty ? nil : value
    }

    private static func normalizedOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "null" { return nil }
        return trimmed
    }
}