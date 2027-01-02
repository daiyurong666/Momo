import Foundation

/// JavRanking 官方搜索索引的内存表示。
/// 原始 JSON 约 20MB，旧实现每次搜索都重新 `JSONSerialization` 解析并逐行 normalize；
/// 这里在首次下载/读盘时解析一次，把检索字段、演员、片商和导演下标预先 normalize，
/// 后续每次搜索只做内存字符串匹配，不再重复解析大 JSON。
final class JavRankingSearchIndex: @unchecked Sendable {
    private struct Entity {
        let kind: String
        let slug: String
        let names: [String]
    }

    private struct ActorRef {
        let slug: String
        let name: String
        let normalizedName: String
        let isFemale: Bool
    }

    private struct Row {
        let identifier: String
        let code: String
        let normalizedCode: String
        let title: String
        let normalizedTitle: String
        let score: Double
        let scoreText: String
        let cover: String
        let date: String
        let actors: [ActorRef]
        let makerIndex: Int?
        let directorIndexes: [Int]
    }

    private let entities: [Entity]
    private let rows: [Row]

    init?(data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let videos = root["videos"] as? [Any] else { return nil }
        let cols = root["cols"] as? [String] ?? []
        func colIndex(_ name: String) -> Int? { cols.firstIndex(of: name) }

        var parsedEntities: [Entity] = []
        if let rawEntities = root["entities"] as? [Any] {
            parsedEntities.reserveCapacity(rawEntities.count)
            for raw in rawEntities {
                guard let dict = raw as? [String: Any],
                      let kind = dict["kind"] as? String else {
                    parsedEntities.append(Entity(kind: "", slug: "", names: []))
                    continue
                }
                var names: [String] = []
                if let name = Self.stringValue(dict["name"]), !name.isEmpty {
                    names.append(Self.normalize(name))
                }
                if let aliases = dict["aliases"] as? [Any] {
                    for alias in aliases {
                        if let text = Self.stringValue(alias), !text.isEmpty {
                            names.append(Self.normalize(text))
                        }
                    }
                }
                parsedEntities.append(Entity(
                    kind: kind,
                    slug: (dict["slug"] as? String) ?? "",
                    names: names
                ))
            }
        }
        self.entities = parsedEntities

        let idIdx = colIndex("id")
        let codeIdx = colIndex("code")
        let titleIdx = colIndex("title")
        let scoreIdx = colIndex("score")
        let coverIdx = colIndex("cover")
        let dateIdx = colIndex("date")
        let actorsIdx = colIndex("actors")
        let makerIdx = colIndex("maker")
        let directorsIdx = colIndex("directors")

        var parsedRows: [Row] = []
        parsedRows.reserveCapacity(min(videos.count, 120_000))
        for raw in videos {
            guard let row = raw as? [Any] else { continue }
            func value(_ idx: Int?) -> Any? {
                guard let idx, idx >= 0, idx < row.count else { return nil }
                return row[idx]
            }
            let identifier = Self.stringValue(value(idIdx)) ?? ""
            guard !identifier.isEmpty else { continue }
            let code = JavHTMLParser.normalizeCode(Self.stringValue(value(codeIdx)) ?? "")
            let title = Self.stringValue(value(titleIdx)) ?? ""
            let rawCoverValue = value(coverIdx)
            var cover = Self.stringValue(rawCoverValue) ?? ""
            let trimmedCover = cover.trimmingCharacters(in: .whitespacesAndNewlines)
            let isNumericFlag = (rawCoverValue as? NSNumber)?.intValue == 1 || trimmedCover == "1"
            if isNumericFlag || trimmedCover.isEmpty || !(trimmedCover.hasPrefix("http") || trimmedCover.hasPrefix("//")) {
                cover = "https://static.javranking.cc/video/cover/\(identifier).webp"
            } else if cover.hasPrefix("//") {
                cover = "https:" + cover
            }
            let date = Self.stringValue(value(dateIdx)) ?? ""
            let scoreValue = value(scoreIdx)
            let score = (scoreValue as? NSNumber)?.doubleValue ?? 0
            let scoreText = Self.stringValue(scoreValue) ?? ""

            var actors: [ActorRef] = []
            if let rawActors = value(actorsIdx) as? [Any] {
                for actor in rawActors {
                    if let arr = actor as? [Any], arr.count >= 2 {
                        let genderFlag = arr.count > 2 ? (arr[2] as? NSNumber)?.intValue : nil
                        let slug = Self.stringValue(arr[0]) ?? ""
                        let name = Self.stringValue(arr[1]) ?? ""
                        actors.append(ActorRef(
                            slug: slug,
                            name: name,
                            normalizedName: Self.normalize(name),
                            isFemale: genderFlag == 1
                        ))
                    } else if let dict = actor as? [String: Any] {
                        let gender = (Self.stringValue(dict["gender"]) ?? "").lowercased()
                        let genderFlag = (dict["gender"] as? NSNumber)?.intValue
                        let slug = Self.stringValue(dict["slug"]) ?? ""
                        let name = Self.stringValue(dict["name"]) ?? Self.stringValue(dict["alias"]) ?? ""
                        actors.append(ActorRef(
                            slug: slug,
                            name: name,
                            normalizedName: Self.normalize(name),
                            isFemale: gender == "female" || genderFlag == 1
                        ))
                    }
                }
            }
            let makerIndex = (value(makerIdx) as? NSNumber)?.intValue
            var directorIndexes: [Int] = []
            if let directors = value(directorsIdx) as? [Any] {
                for director in directors {
                    if let number = director as? NSNumber {
                        directorIndexes.append(number.intValue)
                    }
                }
            }
            parsedRows.append(Row(
                identifier: identifier,
                code: code,
                normalizedCode: Self.normalize(code),
                title: title,
                normalizedTitle: Self.normalize(title),
                score: score,
                scoreText: scoreText,
                cover: cover,
                date: date,
                actors: actors,
                makerIndex: makerIndex,
                directorIndexes: directorIndexes
            ))
        }
        // 与原实现逐条遍历顺序一致，rows 保持官方索引顺序。
        self.rows = parsedRows
    }

    func search(query: String, page: Int = 1, pageSize: Int = 20) -> JavPage {
        let normalizedQuery = Self.normalize(query)
        let safePage = max(1, page)
        guard !normalizedQuery.isEmpty else {
            return JavPage(items: [], page: safePage, hasMore: false)
        }

        var matchedActors = Set<String>()
        var matchedMakers = Set<Int>()
        var matchedDirectors = Set<Int>()
        for (index, entity) in entities.enumerated() where !entity.names.isEmpty {
            guard entity.names.contains(where: { $0.contains(normalizedQuery) }) else { continue }
            switch entity.kind {
            case "actor":
                if !entity.slug.isEmpty { matchedActors.insert(entity.slug) }
            case "maker":
                matchedMakers.insert(index)
            case "director":
                matchedDirectors.insert(index)
            default:
                break
            }
        }

        struct SearchHit {
            let tier: Int
            let score: Double
            let order: Int
            let item: JavItem
        }
        var hits: [SearchHit] = []
        for (order, row) in rows.enumerated() {
            var tier = 0
            if !row.normalizedCode.isEmpty && row.normalizedCode == normalizedQuery {
                tier = 3
            } else if !row.normalizedCode.isEmpty && row.normalizedCode.contains(normalizedQuery) {
                tier = 2
            } else {
                var matched = row.normalizedTitle.contains(normalizedQuery)
                if !matched {
                    for actor in row.actors {
                        if (!actor.slug.isEmpty && matchedActors.contains(actor.slug))
                            || actor.normalizedName.contains(normalizedQuery) {
                            matched = true
                            break
                        }
                    }
                }
                if !matched, let makerIndex = row.makerIndex, matchedMakers.contains(makerIndex) {
                    matched = true
                }
                if !matched, row.directorIndexes.contains(where: { matchedDirectors.contains($0) }) {
                    matched = true
                }
                if matched { tier = 1 }
            }
            guard tier > 0 else { continue }

            var actorNames: [String] = []
            for actor in row.actors where actor.isFemale {
                if !actor.name.isEmpty, !actorNames.contains(actor.name) {
                    actorNames.append(actor.name)
                }
            }
            let item = JavItem(
                source: .javranking,
                identifier: row.identifier,
                title: row.title.isEmpty ? row.code : row.title,
                code: row.code,
                detailURLString: "https://javranking.cc/zh-hans/videos/\(row.identifier)/",
                coverURLString: row.cover,
                releaseDate: row.date,
                score: row.scoreText,
                actors: actorNames,
                synopsis: row.title,
                previewOnly: true,
                detailLoaded: false
            )
            hits.append(SearchHit(tier: tier, score: row.score, order: order, item: item))
        }

        hits.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier > rhs.tier }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.order < rhs.order
        }

        // 与原实现相同的去重顺序：先按 tier/score/order 排序，再按番号与 identifier 去重。
        var unique: [JavItem] = []
        var seenCodes = Set<String>()
        var seenIDs = Set<String>()
        for hit in hits {
            let codeKey = hit.item.code.uppercased()
            if !codeKey.isEmpty {
                guard seenCodes.insert(codeKey).inserted else { continue }
            }
            guard seenIDs.insert(hit.item.id).inserted else { continue }
            unique.append(hit.item)
        }

        let size = max(1, pageSize)
        let start = (safePage - 1) * size
        guard start < unique.count else {
            return JavPage(items: [], page: safePage, hasMore: false)
        }
        let end = min(unique.count, start + size)
        return JavPage(
            items: Array(unique[start..<end]),
            page: safePage,
            hasMore: end < unique.count
        )
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func normalize(_ raw: String) -> String {
        let folded = raw.precomposedStringWithCompatibilityMapping.lowercased()
        let joined = folded.components(separatedBy: .whitespacesAndNewlines).joined()
        return joined
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
    }
}
