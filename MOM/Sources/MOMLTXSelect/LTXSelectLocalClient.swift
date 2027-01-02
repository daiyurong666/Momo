import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MOMJav

/// LTX 精选本机数据源：直接访问 javcosmos，不依赖 MOM-Cloud。
/// 站点已开启登录门：访客过门 `/_browse/gate` 与账号登录统一由 MOMJav 的 JavJavcosmosSession 完成；
/// 本客户端负责解析原站 LTX 专区「最近加入 / 评分最高」与日热度 / 周热度 / 销量三榜。
public enum LTXSelectLocalClient {
    public static let origin = "https://javcosmos.com"
    public static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private static var session: JavJavcosmosSession { JavJavcosmosSession.shared }

    public static func fetchRanking(
        category: LTXSelectCategory,
        limit: Int = 100,
        timeout: TimeInterval = 25
    ) async throws -> LTXSelectResponse {
        let session = self.session
        try await session.ensureLogin()
        let url = URL(string: origin + category.pagePath)!
        let referer = category.isZoneListing ? "\(origin)/zones/ltx" : "\(origin)/rankings"
        var result = try await session.getText(url: url, referer: referer)
        if result.status == 401 || result.status == 403 {
            try await session.ensureLogin(force: true)
            result = try await session.getText(url: url, referer: referer)
        }
        guard result.status == 200 else {
            throw LTXSelectError.notReady("javcosmos \(category.title)请求失败（HTTP \(result.status)）")
        }
        let parsed: [LTXSelectItem]
        if category.isZoneListing {
            parsed = parseZoneHTML(result.body, category: category)
        } else {
            parsed = parseRankingHTML(result.body, category: category)
        }
        guard !parsed.isEmpty else {
            throw LTXSelectError.notReady("javcosmos \(category.title)未解析到作品，站点可能改版或网络受限")
        }
        let capped = Array(parsed.prefix(max(1, min(limit, 120))))
        return LTXSelectResponse(
            ok: true,
            category: category.rawValue,
            title: category.title,
            heatLabel: category.heatLabel,
            syncedAt: Int64(Date().timeIntervalSince1970 * 1000),
            stale: false,
            total: capped.count,
            error: nil,
            items: capped
        )
    }

    // MARK: - LTX 专区卡片解析（最近加入 / 评分最高）

    public static func parseZoneHTML(_ html: String, category: LTXSelectCategory) -> [LTXSelectItem] {
        let anchorPattern = "<a\\b([^>]*)>([\\s\\S]*?)</a>"
        guard let anchorRegex = try? NSRegularExpression(pattern: anchorPattern, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        let matches = anchorRegex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        var items: [LTXSelectItem] = []
        var seen = Set<String>()
        for match in matches {
            guard match.numberOfRanges > 2 else { continue }
            let attrs = ns.substring(with: match.range(at: 1))
            let inner = ns.substring(with: match.range(at: 2))
            guard attrs.range(of: "work-card", options: .caseInsensitive) != nil,
                  attrs.range(of: "class=\"[^\\\"]*work-card[^\\\"]*\"", options: [.regularExpression, .caseInsensitive]) != nil else { continue }
            // 源站标记不可播放的卡片不纳入 LTX 精选，避免点开无正片。
            if attrs.range(of: "data-work-playable=\"false\"", options: .caseInsensitive) != nil { continue }
            let workID = JavJavcosmosHTML.firstMatch(attrs, pattern: "href=\"/work/(\\d+)")
            guard !workID.isEmpty, seen.insert(workID).inserted else { continue }
            let imgTag = JavJavcosmosHTML.firstMatch(inner, pattern: "(<img\\b[^>]*>)")
            let coverRaw = imgTag.isEmpty ? "" : JavJavcosmosHTML.firstMatch(imgTag, pattern: "\\bsrc=\"([^\"]+)\"")
            let alt = JavJavcosmosHTML.decodeEntities(JavJavcosmosHTML.firstMatch(imgTag, pattern: "\\balt=\"([^\"]*)\""))
            var code = alt.trimmingCharacters(in: .whitespacesAndNewlines)
            if code.hasSuffix("封面") { code = String(code.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines) }
            if code.isEmpty {
                code = JavJavcosmosHTML.decodeEntities(JavJavcosmosHTML.firstMatch(inner, pattern: "class=\"code-plate[^\"]*\"[^>]*aria-label=\"([^\"]+)\""))
            }
            let scoreRaw = JavJavcosmosHTML.firstMatch(inner, pattern: "class=\"rating-value\"[^>]*>\\s*([0-9]+(?:\\.[0-9]+)?)")
            let score = Double(scoreRaw) ?? 0
            let titleRaw = JavJavcosmosHTML.firstMatch(inner, pattern: "<h3\\b[^>]*>([\\s\\S]*?)</h3>")
            let title = JavJavcosmosHTML.stripTags(titleRaw)
            let date = JavJavcosmosHTML.firstMatch(inner, pattern: "\\b(20\\d{2}-\\d{2}-\\d{2})\\b")
            guard !code.isEmpty || !title.isEmpty else { continue }
            let cover = JavJavcosmosHTML.decodeEntities(coverRaw)
            items.append(LTXSelectItem(
                rank: items.count + 1,
                workID: workID,
                code: code,
                title: title.isEmpty ? code : title,
                actor: "",
                heat: 0,
                coverURL: cover,
                detailURL: "\(origin)/work/\(workID)",
                score: score,
                releaseDate: date
            ))
            if items.count >= 120 { break }
        }
        return items
    }

    // MARK: - 三榜 HTML 解析（与云端同口径）

    public static func parseRankingHTML(_ html: String, category: LTXSelectCategory) -> [LTXSelectItem] {
        let anchorPattern = "<a\\b([^>]*)>([\\s\\S]*?)</a>"
        guard let anchorRegex = try? NSRegularExpression(pattern: anchorPattern, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        let matches = anchorRegex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        var items: [LTXSelectItem] = []
        var seen = Set<String>()
        for match in matches {
            guard match.numberOfRanges > 2 else { continue }
            let attrs = ns.substring(with: match.range(at: 1))
            let inner = ns.substring(with: match.range(at: 2))
            guard let classRegex = try? NSRegularExpression(pattern: "class=\"[^\"]*rank-(?:lead|pair-card|row)[^\"]*\"", options: [.caseInsensitive]),
                  classRegex.firstMatch(in: attrs, options: [], range: NSRange(location: 0, length: (attrs as NSString).length)) != nil else { continue }
            // 销量榜部分作品带 data-work-playable="false"（源站也判定不可播放），不纳入 LTX 精选，避免点开无正片。
            if attrs.range(of: "data-work-playable=\"false\"", options: .caseInsensitive) != nil { continue }
            let workID = JavJavcosmosHTML.firstMatch(attrs, pattern: "href=\"/work/(\\d+)")
            guard !workID.isEmpty, seen.insert(workID).inserted else { continue }
            let imgTag = JavJavcosmosHTML.firstMatch(inner, pattern: "(<img\\b[^>]*>)")
            let coverRaw = imgTag.isEmpty ? "" : JavJavcosmosHTML.firstMatch(imgTag, pattern: "\\bsrc=\"([^\"]+)\"")
            let alt = JavJavcosmosHTML.decodeEntities(JavJavcosmosHTML.firstMatch(imgTag, pattern: "\\balt=\"([^\"]*)\""))
            let plateCode = JavJavcosmosHTML.decodeEntities(JavJavcosmosHTML.firstMatch(inner, pattern: "class=\"code-plate[^\"]*\"[^>]*aria-label=\"([^\"]+)\""))
            var code = plateCode
            if code.isEmpty {
                code = alt.trimmingCharacters(in: .whitespacesAndNewlines)
                if code.hasSuffix("封面") { code = String(code.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            let rankRaw = JavJavcosmosHTML.firstMatch(inner, pattern: "class=\"rank-num\"[^>]*>\\s*(\\d+)")
            let titleRaw = JavJavcosmosHTML.firstMatch(inner, pattern: "class=\"rank-(?:lead|row|pair)-title\"[^>]*>([\\s\\S]*?)</p>")
            let actorRaw = JavJavcosmosHTML.firstMatch(inner, pattern: "class=\"ready-who\"[^>]*>([\\s\\S]*?)</p>")
            let heatRaw = JavJavcosmosHTML.firstMatch(inner, pattern: "class=\"heat-count\"[^>]*>[\\s\\S]*?<strong[^>]*>\\s*([\\d,]+)")
            var title = JavJavcosmosHTML.stripTags(titleRaw)
            if title.isEmpty { title = code.isEmpty ? alt : alt }
            if code.isEmpty && title.isEmpty { continue }
            let rank = Int(rankRaw) ?? (items.count + 1)
            let heat = Int(heatRaw.replacingOccurrences(of: ",", with: "")) ?? 0
            let cover = JavJavcosmosHTML.decodeEntities(coverRaw)
            items.append(LTXSelectItem(
                rank: rank,
                workID: workID,
                code: code,
                title: title,
                actor: JavJavcosmosHTML.stripTags(actorRaw),
                heat: heat,
                coverURL: cover,
                detailURL: "\(origin)/work/\(workID)"
            ))
            if items.count >= 120 { break }
        }
        items.sort { $0.rank < $1.rank }
        if items.contains(where: { $0.rank <= 0 }) {
            items = items.enumerated().map { index, item in
                if item.rank > 0 { return item }
                return LTXSelectItem(
                    rank: index + 1,
                    workID: item.workID,
                    code: item.code,
                    title: item.title,
                    actor: item.actor,
                    heat: item.heat,
                    coverURL: item.coverURL,
                    detailURL: item.detailURL
                )
            }
        }
        return items
    }
}
