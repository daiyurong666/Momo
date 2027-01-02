import Foundation

/// LTX 目录对账结果：区分新增、更新、未变化与下架，供列表总数与同步状态实时展示。
struct LTXReconcileResult {
    let merged: [String: LTXItem]
    let added: Int
    let updated: Int
    let unchanged: Int
    let removedCodes: [String]

    var removed: Int { removedCodes.count }
    var hasChanges: Bool { added > 0 || updated > 0 || !removedCodes.isEmpty }
}

/// LTX 目录纯逻辑编解码（无 UIKit / Combine 依赖，可由 Linux 同源实测 harness 直接编译验证）。
enum LTXCatalogCodec {
    static let movieURLPattern = "<loc>\\s*https?://ltxlib\\.dpdns\\.org/movie/([^<\\s]+)\\s*</loc>"

    static func parseSitemapCodes(_ xml: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: movieURLPattern, options: [.caseInsensitive]) else { return [] }
        let ns = xml as NSString
        var seen = Set<String>()
        var codes: [String] = []
        for match in regex.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges > 1 else { continue }
            let raw = ns.substring(with: match.range(at: 1))
            let unescaped = raw.replacingOccurrences(of: "&amp;", with: "&")
            let decoded = unescaped.removingPercentEncoding ?? unescaped
            if !decoded.isEmpty, !seen.contains(decoded) {
                seen.insert(decoded)
                codes.append(decoded)
            }
        }
        return codes
    }

    /// 提取页面 `__LTX_INIT__` 脚本中的 firstPage 字典（首页与详情页共用）。
    static func initFirstPage(from html: String) -> [String: Any]? {
        guard let range = html.range(of: "id=\"__LTX_INIT__\""),
              let start = html.range(of: ">", range: range.upperBound..<html.endIndex),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex) else {
            return nil
        }
        let jsonText = String(html[start.upperBound..<end.lowerBound])
        guard let data = jsonText.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let firstPage = root["firstPage"] as? [String: Any] else {
            return nil
        }
        return firstPage
    }

    /// 提取首页 SSR 的 firstPage 最新番号列表（站点可能先更新首页、sitemap 稍后才收录）。
    static func parseInitCodes(_ html: String) -> [String] {
        guard let firstPage = initFirstPage(from: html),
              let rawItems = firstPage["items"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        var codes: [String] = []
        for raw in rawItems {
            let code = LTXJSON.string(raw["code"]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !code.isEmpty, seen.insert(code).inserted {
                codes.append(code)
            }
        }
        return codes
    }

    /// 解析首页 SSR 的 firstPage 完整条目（标题/封面/演员/分类），用于无需逐条抓详情即可更新最近条目元数据。
    static func parseInitItems(_ html: String) -> [LTXItem] {
        guard let firstPage = initFirstPage(from: html),
              let rawItems = firstPage["items"] as? [[String: Any]] else { return [] }
        let genreMap = genreLabelMap(from: firstPage["genres"])
        var seen = Set<String>()
        var items: [LTXItem] = []
        for raw in rawItems {
            guard var item = LTXItem(dictionary: raw) else { continue }
            guard seen.insert(item.code).inserted else { continue }
            if let rawGenres = raw["genres"] as? [String] {
                item.genres = resolveGenres(rawGenres, map: genreMap)
            }
            if item.cover.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                item.cover = LTXDMMCover.firstCandidate(for: item.code) ?? ""
            }
            items.append(item)
        }
        return items
    }

    static func parseMovieHTML(_ html: String, fallbackCode: String) -> LTXItem? {
        guard let firstPage = initFirstPage(from: html),
              let rawItems = firstPage["items"] as? [[String: Any]] else {
            return nil
        }
        let rawItem = rawItems.first(where: { ($0["code"] as? String) == fallbackCode }) ?? rawItems.first
        guard let raw = rawItem, var item = LTXItem(dictionary: raw) else { return nil }
        let genreMap = genreLabelMap(from: firstPage["genres"])
        if let rawGenres = raw["genres"] as? [String] {
            item.genres = resolveGenres(rawGenres, map: genreMap)
        }
        if item.cover.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            item.cover = LTXDMMCover.firstCandidate(for: item.code) ?? ""
        }
        return item
    }

    static func genreLabelMap(from value: Any?) -> [String: String] {
        guard let dict = value as? [String: Any] else { return [:] }
        var map: [String: String] = [:]
        for (key, entry) in dict {
            guard key.hasPrefix("c") else { continue }
            if let values = entry as? [Any] {
                let first = values.compactMap { $0 as? String }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                map[key] = first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? key
            } else if let text = entry as? String, !text.isEmpty {
                map[key] = text
            }
        }
        return map
    }

    static func resolveGenres(_ rawGenres: [String], map: [String: String]) -> [String] {
        var seen = Set<String>()
        var resolved: [String] = []
        for code in rawGenres {
            let label = map[code] ?? code
            if !label.isEmpty, !seen.contains(label) {
                seen.insert(label)
                resolved.append(label)
            }
        }
        return resolved
    }

    /// 合并多个目录来源：后来源覆盖同番号非空元数据，空字段不覆盖旧值；同时保留旧来源的可用直链资源。
    /// 加载顺序必须为 `[App 内置种子, 稳定持久目录]`：持久目录是最新远端数据，优先于随包内置快照，
    /// 内置种子仅在首次安装/断网/缓存损坏时兜底。
    static func mergeLayers(_ layers: [[LTXItem]]) -> [String: LTXItem] {
        var combined: [String: LTXItem] = [:]
        for layer in layers {
            for item in layer where !item.code.isEmpty {
                combined[item.code] = mergeItem(existing: combined[item.code], incoming: item)
            }
        }
        return combined
    }

    /// 增量合并新抓取条目到现有字典，保留旧直链与非空元数据，返回新字典。
    static func mergeIncoming(existing: [String: LTXItem], incoming: [LTXItem]) -> [String: LTXItem] {
        var merged = existing
        for item in incoming where !item.code.isEmpty {
            merged[item.code] = mergeItem(existing: merged[item.code], incoming: item)
        }
        return merged
    }

    /// 全量/增量对账：
    /// - incoming 中已有 code 按字段级规则更新非空元数据，并始终保留本地已有可用直链；
    /// - 新 code 直接加入；
    /// - `authoritativeCodes` 非 nil 时以其为当前活动集合，剔除不在集合中的下架条目。
    static func reconcile(
        existing: [String: LTXItem],
        incoming: [LTXItem],
        authoritativeCodes: Set<String>? = nil
    ) -> LTXReconcileResult {
        var merged = existing
        var added = 0
        var updated = 0
        var unchanged = 0

        for item in incoming where !item.code.isEmpty {
            if let authoritative = authoritativeCodes, !authoritative.contains(item.code) { continue }
            if let old = merged[item.code] {
                let next = mergeItem(existing: old, incoming: item)
                if next != old {
                    merged[item.code] = next
                    updated += 1
                } else {
                    unchanged += 1
                }
            } else {
                merged[item.code] = mergeItem(existing: nil, incoming: item)
                added += 1
            }
        }

        var removedCodes: [String] = []
        if let authoritative = authoritativeCodes {
            for code in merged.keys where !authoritative.contains(code) {
                removedCodes.append(code)
            }
            for code in removedCodes {
                merged.removeValue(forKey: code)
            }
            removedCodes.sort()
        }
        return LTXReconcileResult(
            merged: merged,
            added: added,
            updated: updated,
            unchanged: unchanged,
            removedCodes: removedCodes
        )
    }

    static func mergeItem(existing: LTXItem?, incoming: LTXItem) -> LTXItem {
        guard var old = existing else {
            var normalized = incoming
            if normalized.cover.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                normalized.cover = LTXDMMCover.firstCandidate(for: normalized.code) ?? ""
            }
            normalized.syncPrimaryLink()
            return normalized
        }
        var next = incoming
        if next.title.isEmpty { next.title = old.title }
        if next.titleZh.isEmpty { next.titleZh = old.titleZh }
        if next.actors.isEmpty { next.actors = old.actors }
        if next.date.isEmpty { next.date = old.date }
        if next.maker.isEmpty { next.maker = old.maker }
        if next.cover.isEmpty { next.cover = old.cover }
        if next.cover.isEmpty { next.cover = LTXDMMCover.firstCandidate(for: next.code) ?? "" }
        if next.shot.isEmpty { next.shot = old.shot }
        if next.url.isEmpty { next.url = old.url }
        if next.score <= 0 { next.score = old.score }
        if next.size <= 0 { next.size = old.size }
        if next.genres.isEmpty { next.genres = old.genres }
        if next.addedAt <= 0 { next.addedAt = old.addedAt }

        let incomingResources = next.resources.filter(\.isPlayable)
        if !incomingResources.isEmpty {
            var mergedResources = incomingResources
            for resource in old.allResources where !mergedResources.contains(where: { $0.link == resource.link }) {
                mergedResources.append(resource)
            }
            next.resources = mergedResources
        } else if next.hasPlayableLink {
            // 只有旧式单一 link 字段：保留旧资源并确保新主链接优先。
            var mergedResources = old.allResources
            if !mergedResources.contains(where: { $0.link == next.link }) {
                mergedResources.insert(LTXResource(link: next.link, type: next.linkType, size: next.size > 0 ? next.size : 0), at: 0)
            }
            next.resources = mergedResources
        } else if old.hasPlayableLink {
            next.link = old.link
            next.linkType = old.linkType
            next.resources = old.allResources
        }
        if next.resources.isEmpty { next.resources = old.resources }
        next.syncPrimaryLink()
        old = next
        return old
    }

    static func ordered(_ map: [String: LTXItem]) -> [LTXItem] {
        map.values.sorted { lhs, rhs in
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.code < rhs.code
        }
    }

    static func page(items: [LTXItem], offset: Int, limit: Int, snapshotPrefix: String) -> LTXCatalogPage {
        let safeOffset = max(0, min(offset, items.count))
        let safeLimit = max(0, limit)
        let end = min(items.count, safeOffset + safeLimit)
        let slice = safeOffset < end ? Array(items[safeOffset..<end]) : []
        return LTXCatalogPage(
            items: slice,
            total: items.count,
            offset: safeOffset,
            limit: safeLimit,
            catalogTotal: items.count,
            snapshot: "\(snapshotPrefix)-\(items.count)"
        )
    }
}
