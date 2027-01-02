import Foundation
import SwiftSoup

enum JavRankingParser {
    private static let baseURL = URL(string: "https://javranking.cc/")!

    // MARK: - 基础工具

    static func resolveURLString(_ raw: String, base: URL = baseURL) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        if value.hasPrefix("http://") || value.hasPrefix("https://") { return value }
        if value.hasPrefix("//") { return "https:" + value }
        if let url = URL(string: value, relativeTo: base)?.absoluteURL { return url.absoluteString }
        return value
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let value = any as? NSNumber { return value.intValue }
        if let value = any as? String { return Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func boolValue(_ any: Any?) -> Bool {
        if let value = any as? NSNumber { return value.boolValue }
        if let value = any as? String {
            let lower = value.lowercased()
            return lower == "1" || lower == "true" || lower == "yes"
        }
        return false
    }

    private static func stringValue(_ any: Any?) -> String {
        if let value = any as? String { return value }
        if let value = any as? NSNumber { return value.stringValue }
        return ""
    }

    private static func scopeName(_ raw: Int) -> String {
        switch raw {
        case 1: return "uncensored"
        case 2: return "fc2"
        case 3: return "western"
        default: return "censored"
        }
    }

    private static func parseActorRefs(_ any: Any?) -> [JavRankingActorRef] {
        guard let rows = any as? [Any] else { return [] }
        var refs: [JavRankingActorRef] = []
        for item in rows {
            if let pair = item as? [Any], pair.count >= 2 {
                let slug = stringValue(pair[0]).replacingOccurrences(of: "/zh-hans/actors/", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let name = stringValue(pair[1])
                let genderCode = pair.count > 2 ? intValue(pair[2]) : nil
                let gender: String? = genderCode == 1 ? "female" : (genderCode == 2 ? "male" : nil)
                if !slug.isEmpty || !name.isEmpty {
                    refs.append(JavRankingActorRef(slug: slug, name: name, gender: gender))
                }
            } else if let dict = item as? [String: Any] {
                let slug = stringValue(dict["slug"])
                let name = stringValue(dict["name"])
                if !slug.isEmpty || !name.isEmpty {
                    refs.append(JavRankingActorRef(slug: slug, name: name, gender: dict["gender"] as? String))
                }
            }
        }
        return refs
    }

    private static func stripCodePrefix(_ title: String, code: String) -> String {
        guard !code.isEmpty else { return title }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.uppercased().hasPrefix(code.uppercased()) else { return trimmed }
        var rest = String(trimmed.dropFirst(code.count))
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " :：-·."))
        return rest.isEmpty ? trimmed : rest
    }

    private static func videoIdentifier(fromHref href: String) -> String? {
        let full: String
        if href.hasPrefix("http") {
            full = href
        } else if href.hasPrefix("/") {
            full = "https://javranking.cc" + href
        } else {
            full = "https://javranking.cc/" + href
        }
        guard let range = full.range(of: "/videos/") else { return nil }
        let tail = full[range.upperBound...]
        let value = tail.split(separator: "/").first.map(String.init) ?? ""
        guard !value.isEmpty else { return nil }
        return value
    }

    private static func slugFromActorHref(_ href: String) -> String {
        guard let range = href.range(of: "/actors/") else { return "" }
        return String(href[range.upperBound...]).split(separator: "/").first.map(String.init) ?? ""
    }

    /// 解析 JavRanking 演员链接旁的性别标记。
    /// 线上卡片 / 详情 DOM：`<a href="/zh-hans/actors/...">姓名</a><span class="actor-gender actor-gender--female" aria-label="女">`，
    /// 仅当明确标记为 female 时才视为女优；其余（male / 未知）一律不显示。
    static func actorGender(for anchor: Element) -> String? {
        func normalized(_ classNames: String, _ ariaLabel: String) -> String? {
            let cls = classNames.lowercased()
            let aria = ariaLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if cls.contains("actor-gender--female") || cls.contains("actor-female") || cls.contains("actress")
                || cls.contains("gender-female") || aria == "女" || aria.contains("女优") {
                return "female"
            }
            if cls.contains("actor-gender--male") || cls.contains("actor-male")
                || cls.contains("gender-male") || aria == "男" || aria.contains("男优") {
                return "male"
            }
            return nil
        }
        var sibling: Element? = try? anchor.nextElementSibling()
        var hops = 0
        while let element = sibling, hops < 2 {
            let cls = ((try? element.classNames()) ?? []).joined(separator: " ")
            let aria = (try? element.attr("aria-label")) ?? ""
            if let gender = normalized(cls, aria) { return gender }
            sibling = try? element.nextElementSibling()
            hops += 1
        }
        var cursor: Element? = anchor
        var depth = 0
        while let element = cursor, depth < 2 {
            let cls = ((try? element.classNames()) ?? []).joined(separator: " ")
            let aria = (try? element.attr("aria-label")) ?? ""
            if let gender = normalized(cls, aria) { return gender }
            cursor = element.parent()
            depth += 1
        }
        return nil
    }

    // MARK: - JSON 与脚本

    static func extractScriptBody(_ html: String, id: String) -> String? {
        let pattern = "<script[^>]*\\bid\\s*=\\s*[\"']\(NSRegularExpression.escapedPattern(for: id))[\"'][^>]*>([\\s\\S]*?)</script>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    private static func extractJSONScriptBodies(_ html: String) -> [String] {
        let pattern = "<script[^>]*type\\s*=\\s*[\"']application/json[\"'][^>]*>([\\s\\S]*?)</script>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            return ns.substring(with: match.range(at: 1))
        }
    }

    static func decodeVideos(from data: Data) -> [JavRankingVideo] {
        if let decoded = try? JSONDecoder().decode([JavRankingVideo].self, from: data), !decoded.isEmpty {
            return decoded
        }
        if let wrapped = try? JSONDecoder().decode(JavMostAwardedVideosData.self, from: data), !wrapped.videos.isEmpty {
            return wrapped.videos
        }
        guard let raw = try? JSONSerialization.jsonObject(with: data) else { return [] }
        return manualVideos(from: raw)
    }

    private static func manualVideos(from raw: Any) -> [JavRankingVideo] {
        let rows: [Any]
        if let array = raw as? [Any] {
            rows = array
        } else if let dict = raw as? [String: Any], let array = dict["videos"] as? [Any] {
            rows = array
        } else {
            return []
        }
        var result: [JavRankingVideo] = []
        for item in rows {
            guard let row = item as? [String: Any], let title = row["title"] as? String, !title.isEmpty else { continue }
            let code = row["code"] as? String
            let videoId = intValue(row["videoId"]) ?? intValue(row["id"])
            var refs: [JavRankingActorRef] = []
            if let linkRows = row["actorLinks"] as? [[String: Any]] {
                refs = linkRows.compactMap { link in
                    let slug = stringValue(link["slug"])
                    let name = stringValue(link["name"])
                    guard !name.isEmpty else { return nil }
                    return JavRankingActorRef(slug: slug, name: name, gender: link["gender"] as? String)
                }
            }
            result.append(JavRankingVideo(
                videoId: videoId,
                code: code,
                title: title,
                score: intValue(row["score"]),
                rank: intValue(row["rank"]),
                coverUrl: row["coverUrl"] as? String,
                releaseDate: row["releaseDate"] as? String,
                actorLinks: refs,
                scope: row["scope"] as? String,
                hasSub: boolValue(row["hasSub"]),
                hasLtx: boolValue(row["hasLtx"]),
                has4k: boolValue(row["has4k"]),
                isSolo: boolValue(row["isSolo"]),
                hasDownloadResource: boolValue(row["hasDownloadResource"])
            ))
        }
        return result
    }

    static func extractEmbeddedVideos(_ html: String) -> [JavRankingVideo] {
        for body in extractJSONScriptBodies(html) {
            guard body.contains("\"videoId\"") || body.contains("\"code\"") else { continue }
            guard let data = body.data(using: .utf8) else { continue }
            let videos = decodeVideos(from: data)
            if !videos.isEmpty { return videos }
        }
        return []
    }

    // MARK: - HTML 影片卡片

    static func parseVideoCards(_ html: String) -> [JavRankingVideo] {
        guard let doc = try? SwiftSoup.parse(html) else { return [] }
        guard let cards = try? doc.select("article.video-card").array() else { return [] }
        return parseCardElements(cards)
    }

    private static func parseCardElements(_ cards: [Element]) -> [JavRankingVideo] {
        var videos: [JavRankingVideo] = []
        var seen = Set<String>()
        for card in cards {
            let classes = ((try? card.classNames()) ?? []).joined(separator: " ").lowercased()
            if classes.contains("spot-b-card") || classes.contains("sponsored") { continue }
            let anchors = (try? card.select("a[href]").array()) ?? []
            guard let coverAnchor = anchors.first(where: { ((try? $0.attr("href")) ?? "").contains("/videos/") }) else { continue }
            let href = (try? coverAnchor.attr("href")) ?? ""
            guard let identifier = videoIdentifier(fromHref: href), seen.insert(identifier).inserted else { continue }
            let videoId = Int(identifier)
            let code = JavHTMLParser.normalizeCode(((try? card.select("[data-video-card-code]").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            var title = ((try? card.select("[data-video-card-title]").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty {
                title = ((try? coverAnchor.attr("aria-label")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if let colon = title.firstIndex(of: ":") { title = String(title[title.index(after: colon)...]).trimmingCharacters(in: .whitespaces) }
                if let range = title.range(of: ". 中字") { title = String(title[..<range.lowerBound]) }
            }
            title = stripCodePrefix(title, code: code)
            if title.isEmpty { title = code }
            guard !title.isEmpty else { continue }

            var cover = ""
            if let img = (try? card.select(".cover-art img").first()) ?? (try? card.select("img").first()) {
                for attr in ["src", "data-src", "data-lazy-src"] {
                    if let value = try? img.attr(attr), !value.isEmpty, !value.hasPrefix("data:") {
                        cover = resolveURLString(value)
                        break
                    }
                }
            }
            guard !cover.isEmpty else { continue }

            let score = Int(((try? card.select("[data-video-card-score-value]").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            var date = ((try? card.select("[data-video-card-date]").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if date.isEmpty { date = ((try? card.attr("data-release-date")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            if date.isEmpty, let parent = card.parent(), let parentDate = try? parent.attr("data-release-date") { date = parentDate }

            var refs: [JavRankingActorRef] = []
            let scopedActorAnchors = (try? card.select("[data-video-card-actors] a[href*=\"/actors/\"]").array()) ?? []
            let entityActorAnchors = (try? card.select("a.entity-link[href*=\"/actors/\"]").array()) ?? []
            let actorAnchors = scopedActorAnchors.isEmpty ? entityActorAnchors : scopedActorAnchors
            for anchor in actorAnchors {
                let name = ((try? anchor.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let slug = slugFromActorHref((try? anchor.attr("href")) ?? "")
                if !name.isEmpty, !refs.contains(where: { $0.name == name }) {
                    refs.append(JavRankingActorRef(slug: slug, name: name, gender: actorGender(for: anchor)))
                }
            }

            func badgeVisible(_ selector: String) -> Bool {
                guard let element = try? card.select(selector).first() else { return false }
                let hidden = element.hasAttr("hidden")
                return !hidden
            }

            let scope = ((try? card.attr("data-scope")) ?? "").isEmpty ? "censored" : ((try? card.attr("data-scope")) ?? "")
            let hasSub = badgeVisible("[data-video-card-sub]") || classes.contains("has-sub")
            let hasLtx = badgeVisible("[data-video-card-ltx]")
            let has4k = badgeVisible("[data-video-card-4k]")
            videos.append(JavRankingVideo(
                videoId: videoId,
                code: code,
                title: title,
                score: score,
                rank: nil,
                coverUrl: cover,
                releaseDate: date,
                actorLinks: refs,
                scope: scope,
                hasSub: hasSub,
                hasLtx: hasLtx,
                has4k: has4k,
                isSolo: nil,
                hasDownloadResource: nil
            ))
        }
        return videos
    }

    // MARK: - 首页

    static func parseHomeData(_ html: String) -> JavRankingHomeData {
        guard let doc = try? SwiftSoup.parse(html) else {
            return JavRankingHomeData(sections: [], rankingLinks: [], actorPreviews: [], discoveryPool: [])
        }
        var discoveryPool: [JavRankingVideo] = []
        if let body = extractScriptBody(html, id: "discovery-pool")?.data(using: .utf8) {
            discoveryPool = decodeVideos(from: body)
        }

        var sections: [JavRankingHomeSection] = []
        var rankingLinks: [JavRankingHomeRankingLink] = []
        var actorPreviews: [JavRankingHomeActorPreview] = []

        let sectionElements = (try? doc.select("main > section.content-section").array()) ?? []
        for (index, section) in sectionElements.enumerated() {
            let classes = ((try? section.classNames()) ?? []).joined(separator: " ")
            let title = ((try? section.select("h2").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if classes.contains("home-browse-rankings") {
                let cards = (try? section.select("article.ranking-card").array()) ?? []
                for card in cards {
                    guard let anchor = try? card.select("a[href*=\"/rankings/\"]").first() else { continue }
                    let href = (try? anchor.attr("href")) ?? ""
                    guard let route = JavRankingRoute.from(href: href) else { continue }
                    let slug: String
                    if case .ranking(let value) = route { slug = value } else { continue }
                    let cardTitle = ((try? anchor.attr("title")) ?? "").isEmpty ? (((try? anchor.attr("aria-label")) ?? "").replacingOccurrences(of: "查看榜单: ", with: "")) : ((try? anchor.attr("title")) ?? "")
                    let badge = ((try? card.select(".ranking-card__badge").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    var cover = ""
                    if let img = try? card.select("img").first() {
                        cover = resolveURLString((try? img.attr("src")) ?? "")
                    }
                    rankingLinks.append(JavRankingHomeRankingLink(slug: slug, title: cardTitle, badge: badge.isEmpty ? nil : badge, coverURL: cover))
                }
                continue
            }
            if classes.contains("home-most-awarded-actors") {
                let blocks = (try? section.select(".awarded-actor-section").array()) ?? []
                for block in blocks {
                    guard let anchor = try? block.select("h2 a[href*=\"/actors/\"]").first() else { continue }
                    let href = (try? anchor.attr("href")) ?? ""
                    let slug = slugFromActorHref(href)
                    guard !slug.isEmpty else { continue }
                    let name = ((try? anchor.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let score = ((try? block.select(".ranking-stats__item--score strong").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let specs = ((try? block.select("[data-actor-specs-value]").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let cards = (try? block.select("article.video-card").array()) ?? []
                    let videos = Array(parseCardElements(cards).prefix(4))
                    actorPreviews.append(JavRankingHomeActorPreview(slug: slug, name: name, score: score, specs: specs, videos: videos))
                }
                continue
            }
            guard !title.isEmpty else { continue }
            var moreHref: String?
            let actionAnchors = (try? section.select("a.section-heading__action, a.text-link").array()) ?? []
            for anchor in actionAnchors {
                if let href = try? anchor.attr("href"), !href.isEmpty {
                    moreHref = href
                    break
                }
            }
            if classes.contains("home-random-recommendations") {
                var pool = discoveryPool
                if pool.isEmpty {
                    let cards = (try? section.select("article.video-card").array()) ?? []
                    pool = parseCardElements(cards)
                }
                var generator = SystemRandomNumberGenerator()
                var shuffled = pool
                shuffled.shuffle(using: &generator)
                sections.append(JavRankingHomeSection(id: "random", title: title, moreHref: moreHref, videos: Array(shuffled.prefix(8)), shufflePool: pool))
                continue
            }
            let cards = (try? section.select("article.video-card").array()) ?? []
            var videos = parseCardElements(cards)
            if videos.isEmpty, let poolBody = extractScriptBody(html, id: poolID(for: classes))?.data(using: .utf8) {
                videos = Array(decodeVideos(from: poolBody).prefix(10))
            }
            if !videos.isEmpty {
                let sectionID = classes.components(separatedBy: " ").first(where: { $0.hasPrefix("home-") }) ?? "section-\(index)"
                sections.append(JavRankingHomeSection(id: sectionID, title: title, moreHref: moreHref, videos: Array(videos.prefix(10)), shufflePool: nil))
            }
        }

        return JavRankingHomeData(
            sections: sections,
            rankingLinks: rankingLinks,
            actorPreviews: actorPreviews,
            discoveryPool: discoveryPool
        )
    }

    private static func poolID(for classes: String) -> String {
        if classes.contains("home-ltx-videos") { return "ltx-pool" }
        if classes.contains("home-western-videos") { return "western-pool" }
        if classes.contains("home-4k-videos") { return "4k-pool" }
        if classes.contains("home-weekly-hot-videos") { return "weekly-hot-pool" }
        if classes.contains("home-javlibrary-monthly-videos") { return "javlibrary-monthly-pool" }
        if classes.contains("home-dmm-monthly-videos") { return "dmm-monthly-pool" }
        return "discovery-pool"
    }

    // MARK: - 全部榜单

    static func parseRankingsDirectory(_ html: String) -> JavRankingDirectoryData {
        guard let doc = try? SwiftSoup.parse(html) else {
            return JavRankingDirectoryData(title: "全部排行榜", subtitle: "", sections: [])
        }
        let title = ((try? doc.select("h1").first()?.text()) ?? "全部排行榜").trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = ((try? doc.select(".rnew-header p").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [JavRankingDirectorySection] = []
        let sectionElements = (try? doc.select("[data-rankings-section]").array()) ?? []
        for (index, section) in sectionElements.enumerated() {
            let sectionTitle = ((try? section.select(".rnew-section__title").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawID = ((try? section.attr("data-rankings-section")) ?? "")
            let cardsItems = (try? section.select("li[data-ranking-card]").array()) ?? []
            var cards: [JavRankingDirectoryCard] = []
            for item in cardsItems {
                guard let anchor = try? item.select("a[href*=\"/rankings/\"]").first() else { continue }
                let href = (try? anchor.attr("href")) ?? ""
                guard let route = JavRankingRoute.from(href: href), case .ranking(let slug) = route else { continue }
                let article = (try? item.select("article").first())
                let classes = article.flatMap { try? $0.classNames() }?.joined(separator: " ") ?? ""
                let style: JavRankingCardStyle
                if classes.contains("rcard-feat") { style = .featured }
                else if classes.contains("rcard-month") { style = .month }
                else if classes.contains("rcard-year") { style = .year }
                else { style = .standard }
                var cardTitle = ((try? article?.select("h3").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if cardTitle.isEmpty {
                    cardTitle = ((try? anchor.attr("aria-label")) ?? "").replacingOccurrences(of: "查看榜单: ", with: "")
                }
                let source = ((try? item.attr("data-ranking-source")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let scope = ((try? item.attr("data-ranking-scope")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let searchText = ((try? item.attr("data-ranking-search")) ?? "").lowercased()
                var countText = ((try? article?.select(".rcard-month__count, .rcard-feat__count, .rcard-year__count").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if countText.isEmpty {
                    countText = ((try? article?.select(".rcard-month__origin, .rcard-feat__origin, .rcard-year__origin").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if countText.isEmpty { countText = "收录作品" }
                let badge = ((try? article?.select("[class*=__badge]").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                var images: [String] = []
                if let imgElements = try? article?.select("img").array() {
                    for img in imgElements {
                        let src = resolveURLString((try? img.attr("src")) ?? "")
                        if !src.isEmpty, !images.contains(src) { images.append(src) }
                    }
                }
                if images.isEmpty, let src = try? anchor.select("img").first()?.attr("src"), !src.isEmpty {
                    images.append(resolveURLString(src))
                }
                let cover = images.first ?? ""
                let yearText = ((try? article?.select(".rcard-month__year, .rcard-year__footer h3").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let monthText = ((try? article?.select(".rcard-month__mon").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                cards.append(JavRankingDirectoryCard(
                    slug: slug,
                    title: cardTitle,
                    source: source,
                    scope: scope,
                    searchText: searchText,
                    countText: countText,
                    badge: badge.isEmpty ? nil : badge,
                    coverURL: cover,
                    posters: images,
                    style: style,
                    yearText: yearText.isEmpty ? nil : yearText,
                    monthText: monthText.isEmpty ? nil : monthText,
                    sectionTitle: sectionTitle
                ))
            }
            if !cards.isEmpty {
                sections.append(JavRankingDirectorySection(id: rawID.isEmpty ? "section-\(index)" : rawID, title: sectionTitle, cards: cards))
            }
        }
        return JavRankingDirectoryData(title: title, subtitle: subtitle, sections: sections)
    }

    // MARK: - 精选专栏

    static func parseCuratedCards(_ html: String) -> [JavCuratedCard] {
        guard let doc = try? SwiftSoup.parse(html) else { return [] }
        let cards = (try? doc.select("article.curated-card").array()) ?? []
        var result: [JavCuratedCard] = []
        for card in cards {
            guard let anchor = try? card.select("a.curated-card__link").first() else { continue }
            let href = (try? anchor.attr("href")) ?? ""
            guard let route = JavRankingRoute.from(href: href), case .curatedDetail(let slug) = route else { continue }
            let subtitle = ((try? card.select(".curated-card__subtitle").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = ((try? card.select(".curated-card__title").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let ambient = resolveURLString((try? card.select(".curated-card__ambient-img").first()?.attr("src")) ?? "")
            let hero = resolveURLString((try? card.select(".curated-card__hero-img").first()?.attr("src")) ?? "")
            var codes: [(Int, String)] = []
            let items = (try? card.select(".curated-card__item").array()) ?? []
            for item in items {
                let number = Int(((try? item.select(".curated-card__item-num").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? (codes.count + 1)
                let code = ((try? item.select(".curated-card__item-code").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !code.isEmpty { codes.append((number, code)) }
            }
            result.append(JavCuratedCard(slug: slug, subtitle: subtitle, title: title, ambientURL: ambient, heroURL: hero.isEmpty ? ambient : hero, codes: codes))
        }
        return result
    }

    static func parseCollection(_ html: String, isCurated: Bool) -> JavCollectionData {
        let doc = try? SwiftSoup.parse(html)
        let title = ((try? doc?.select("h1").first()?.text()) ?? "榜单").trimmingCharacters(in: .whitespacesAndNewlines)
        let badge = ((try? doc?.select(".section-heading__cycle-badge").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let embedded = extractEmbeddedVideos(html)
        let cards = parseVideoCards(html)
        let items = embedded.isEmpty ? cards : embedded
        var hasSortTabs = false
        if let doc {
            if ((try? doc.select(".ranking-sort-btn, .actor-sort-btn, .entity-sort-btn").array()) ?? []).count > 0 { hasSortTabs = true }
        }
        return JavCollectionData(title: title, badge: badge.isEmpty ? nil : badge, items: items, hasSortTabs: hasSortTabs, isCurated: isCurated)
    }

    // MARK: - 女优榜

    static func parseActorRanking(_ data: Data) throws -> JavRankingActorData {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JavError.parse("女优榜数据格式异常")
        }
        let rows = root["actors"] as? [Any] ?? []
        var actors: [JavRankingActor] = []
        actors.reserveCapacity(rows.count)
        for item in rows {
            guard let row = item as? [Any], row.count >= 11 else { continue }
            let id = intValue(row[0]) ?? 0
            let name = stringValue(row[1])
            let slug = stringValue(row[2])
            guard !name.isEmpty, !slug.isEmpty else { continue }
            // 榜单 JSON 里部分演员头像字段是占位数字（如 `1`），旧逻辑按相对路径拼成
            // `${base}/zh-hans/1` 必然 404，导致女优榜头像空白。演员静态头像稳定为
            // `/actor/avatar/{演员ID}.webp`，遇到纯数字/空值占位时按行内 ID 还原真实地址。
            let rawAvatar = stringValue(row[3]).trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedAvatar = resolveURLString(rawAvatar)
            let avatarIsPlaceholder = rawAvatar.isEmpty
                || Int(rawAvatar) != nil
                || resolvedAvatar.isEmpty
            let avatar: String
            if avatarIsPlaceholder, id > 0 {
                avatar = "https://static.javranking.cc/actor/avatar/\(id).webp"
            } else {
                avatar = resolvedAvatar
            }
            let aliases = row[4] as? [String] ?? []
            let score = intValue(row[5]) ?? 0
            let rank = intValue(row[6]) ?? 0
            let filmCount = intValue(row[7]) ?? 0
            let birthDate = stringValue(row[8])
            let height = intValue(row[9]) ?? 0
            let cup = stringValue(row[10])
            var topVideos: [JavRankingVideo] = []
            if row.count > 11, let works = row[11] as? [Any] {
                for work in works {
                    guard let workRow = work as? [Any], workRow.count >= 7 else { continue }
                    let videoId = intValue(workRow[0])
                    let code = stringValue(workRow[1])
                    let title = stringValue(workRow[2])
                    guard !title.isEmpty else { continue }
                    let cover: String
                    if let raw = workRow[5] as? String, raw.hasPrefix("http") {
                        cover = raw
                    } else {
                        cover = videoId.map { "https://static.javranking.cc/video/cover/\($0).webp" } ?? ""
                    }
                    var refs: [JavRankingActorRef] = []
                    if workRow.count > 8 {
                        refs = parseActorRefs(workRow[8])
                        if refs.isEmpty, workRow.count > 9 { refs = parseActorRefs(workRow[9]) }
                    }
                    topVideos.append(JavRankingVideo(
                        videoId: videoId,
                        code: code,
                        title: title,
                        score: intValue(workRow[3]),
                        coverUrl: cover,
                        releaseDate: stringValue(workRow[6]),
                        actorLinks: refs,
                        scope: scopeName(intValue(workRow[4]) ?? 0),
                        hasSub: boolValue(workRow[7])
                    ))
                }
            }
            actors.append(JavRankingActor(
                id: id,
                name: name,
                slug: slug,
                avatarURL: avatar,
                aliases: aliases,
                score: score,
                rank: rank,
                filmCount: filmCount,
                birthDate: birthDate,
                height: height,
                cup: cup,
                topVideos: topVideos
            ))
        }
        return JavRankingActorData(region: root["region"] as? String ?? "jav", total: intValue(root["total"]) ?? actors.count, actors: actors)
    }

    static func parseActorDetail(_ html: String, slug: String) -> JavActorDetailData? {
        guard let doc = try? SwiftSoup.parse(html) else { return nil }
        let name = ((try? doc.select(".actor-name-text").first()?.text()) ?? (try? doc.select("h1").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let avatar = resolveURLString((try? doc.select("img.actor-avatar-img").first()?.attr("src")) ?? "")
        var rankText = ((try? doc.select(".actor-stats-badge .ranking-stats__item--rank strong").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        rankText = rankText.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let metaText = ((try? doc.select(".actor-meta-row").first()?.text()) ?? "")
        if rankText.isEmpty, let range = metaText.range(of: "#[0-9]+", options: .regularExpression) {
            rankText = String(metaText[range].dropFirst())
        }
        let scoreText = ((try? doc.select(".actor-stats-badge .ranking-stats__item--score strong").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let aliasesText = ((try? doc.select(".actor-aliases-list").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let aliases = aliasesText.split(separator: "·").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let status = ((try? doc.select(".fact-status-val").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let specElements = (try? doc.select(".actor-spec-chip").array()) ?? []
        var specs: [String] = []
        for element in specElements {
            let text = ((try? element.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { specs.append(text) }
        }
        let summary = ((try? doc.select(".actor-summary-text").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var works = extractEmbeddedVideos(html)
        if works.isEmpty { works = parseVideoCards(html) }

        var guides: [JavActorGuide] = []
        for card in (try? doc.select("article.actor-watch-card").array()) ?? [] {
            let code = ((try? card.select("a.actor-watch-card__code").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let badge = ((try? card.select(".actor-watch-card__badge").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = ((try? card.select(".actor-watch-card__reason").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let href = (try? card.select("a[href*=\"/videos/\"]").first()?.attr("href")) ?? ""
            let videoId = videoIdentifier(fromHref: href).flatMap(Int.init)
            let cover = resolveURLString((try? card.select("img").first()?.attr("src")) ?? "")
            if !code.isEmpty {
                guides.append(JavActorGuide(code: code, badge: badge, reason: reason, videoId: videoId, coverURL: cover))
            }
        }
        var trivia: [JavActorTrivia] = []
        for card in (try? doc.select("article.actor-trivia-card").array()) ?? [] {
            let title = ((try? card.select(".actor-trivia-card__title").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let content = ((try? card.select(".actor-trivia-card__content").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceAnchor = try? card.select("a.actor-trivia-card__source-link").first()
            let sourceLabel = ((try? sourceAnchor?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceURL = (try? sourceAnchor?.attr("href")) ?? ""
            if !title.isEmpty {
                trivia.append(JavActorTrivia(title: title, content: content, sourceLabel: sourceLabel, sourceURL: sourceURL))
            }
        }
        var timeline: [JavActorTimelineEvent] = []
        for item in (try? doc.select(".actor-timeline__item").array()) ?? [] {
            let date = ((try? item.select(".actor-timeline__date").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let event = ((try? item.select(".actor-timeline__event").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !event.isEmpty { timeline.append(JavActorTimelineEvent(date: date, event: event)) }
        }
        return JavActorDetailData(
            slug: slug,
            name: name,
            avatarURL: avatar,
            rankText: rankText,
            scoreText: scoreText,
            aliases: aliases,
            status: status,
            specs: specs,
            summary: summary,
            works: works,
            guides: guides,
            trivia: trivia,
            timeline: timeline
        )
    }

    // MARK: - 片商榜

    static func parseMakerRanking(_ data: Data) throws -> JavRankingMakerData {
        if let decoded = try? JSONDecoder().decode(JavRankingMakerData.self, from: data) {
            return decoded
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JavError.parse("片商榜数据格式异常")
        }
        var makers: [JavRankingMaker] = []
        for item in root["makers"] as? [[String: Any]] ?? [] {
            guard let name = item["name"] as? String else { continue }
            let slug = item["slug"] as? String ?? ""
            var actresses: [JavRankingMakerActress] = []
            for actress in item["topActresses"] as? [[String: Any]] ?? [] {
                guard let actressName = actress["name"] as? String else { continue }
                actresses.append(JavRankingMakerActress(
                    id: intValue(actress["id"]),
                    name: actressName,
                    slug: actress["slug"] as? String ?? "",
                    filmCount: intValue(actress["filmCount"])
                ))
            }
            let reps = (item["representativeVideos"] as? [Any] ?? []).flatMap { raw -> [JavRankingVideo] in
                guard let dict = raw as? [String: Any] else { return [] }
                return manualVideos(from: [dict])
            }
            makers.append(JavRankingMaker(
                id: intValue(item["id"]),
                region: item["region"] as? String,
                name: name,
                slug: slug,
                score: intValue(item["score"]) ?? 0,
                rank: intValue(item["rank"]) ?? 0,
                rankedVideoCount: intValue(item["rankedVideoCount"]) ?? 0,
                topActresses: actresses,
                representativeVideos: reps
            ))
        }
        return JavRankingMakerData(region: root["region"] as? String ?? "jav", total: intValue(root["total"]) ?? makers.count, makers: makers)
    }

    static func parseMakerDetail(_ html: String, slug: String) -> JavMakerDetailData? {
        guard let doc = try? SwiftSoup.parse(html) else { return nil }
        let name = ((try? doc.select(".entity-profile__name").first()?.text()) ?? (try? doc.select("h1").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let rankText = ((try? doc.select(".ranking-stats__item--rank strong").first()?.text()) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let scoreText = ((try? doc.select(".ranking-stats__item--score strong").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var works = extractEmbeddedVideos(html)
        if works.isEmpty { works = parseVideoCards(html) }
        return JavMakerDetailData(slug: slug, name: name, rankText: rankText, scoreText: scoreText, works: works)
    }

    // MARK: - 神作榜 / 4K

    static func parseMostAwardedVideos(_ data: Data) throws -> JavMostAwardedVideosData {
        if let decoded = try? JSONDecoder().decode(JavMostAwardedVideosData.self, from: data) {
            return decoded
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JavError.parse("神作榜数据格式异常")
        }
        let videos = manualVideos(from: root)
        return JavMostAwardedVideosData(total: intValue(root["total"]) ?? videos.count, pageSize: intValue(root["pageSize"]) ?? 20, videos: videos)
    }

    static func parseUHDZoneData(_ data: Data) throws -> JavUHDZoneData {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JavError.parse("4K 专区数据格式异常")
        }
        var videos = manualVideos(from: root)
        for index in videos.indices { videos[index].has4k = true }
        let total = intValue(root["total"]) ?? videos.count
        let pageSize = max(1, intValue(root["pageSize"]) ?? 20)
        return JavUHDZoneData(total: total, pageSize: pageSize, videos: videos)
    }

    /// 复刻站点 4K 前端分页：首屏保留 1 个赞助位，因此第 1 页展示 pageSize-1 部，
    /// 从第 2 页起每页展示 pageSize 部，并与站点 data-total-pages 保持一致。
    static func paginateUHDZone(_ data: JavUHDZoneData, page: Int) -> JavUHDZonePage {
        let pageSize = max(1, data.pageSize)
        let total = max(0, data.total)
        let sponsorSlot = pageSize > 1
        let totalPages: Int
        if sponsorSlot {
            let first = pageSize - 1
            totalPages = total <= first ? 1 : 1 + (total - first + pageSize - 1) / pageSize
        } else {
            totalPages = max(1, (total + pageSize - 1) / pageSize)
        }
        let current = min(max(1, page), max(1, totalPages))
        let start: Int
        let end: Int
        if sponsorSlot {
            if current == 1 {
                start = 0
                end = pageSize - 1
            } else {
                start = (pageSize - 1) + (current - 2) * pageSize
                end = start + pageSize
            }
        } else {
            start = (current - 1) * pageSize
            end = start + pageSize
        }
        let lower = min(max(0, start), data.videos.count)
        let upper = min(max(lower, end), data.videos.count)
        return JavUHDZonePage(
            total: total,
            totalPages: totalPages,
            pageSize: pageSize,
            page: current,
            videos: Array(data.videos[lower..<upper])
        )
    }

    static func parseUHDZonePage(_ html: String, page: Int) -> JavUHDZonePage {
        guard let doc = try? SwiftSoup.parse(html) else {
            return JavUHDZonePage(total: 0, totalPages: 1, pageSize: 20, page: page, videos: [])
        }
        let section = (try? doc.select("section[data-uhd-zone-content]").first()) ?? doc
        let total = Int(((try? section.attr("data-total-items")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let totalPages = max(1, Int(((try? section.attr("data-total-pages")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1)
        let pageSize = Int(((try? section.attr("data-page-size")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 20
        let cards = (try? section.select("article.video-card").array()) ?? []
        var videos = parseCardElements(cards)
        if videos.isEmpty { videos = parseVideoCards(html) }
        for index in videos.indices { videos[index].has4k = true }
        return JavUHDZonePage(total: total, totalPages: totalPages, pageSize: pageSize, page: page, videos: videos)
    }
}
