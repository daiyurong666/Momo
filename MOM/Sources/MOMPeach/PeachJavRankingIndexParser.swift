import Foundation

// MARK: - 大 JSON 顶层数组流式枚举（避免 22MB JavRanking v3 索引全量 JSONSerialization 内存峰值）

public enum PeachJSONArrayScanner {
    public static func objects(in data: Data, key: String) -> [[String: Any]] {
        let pattern = Array("\"\(key)\"".utf8)
        let bytes = [UInt8](data)
        guard !bytes.isEmpty, bytes.count > pattern.count else { return [] }
        var searchIndex = 0
        var bracketStart: Int?
        while searchIndex < bytes.count - pattern.count {
            if let found = find(pattern, in: bytes, from: searchIndex) {
                var cursor = found + pattern.count
                while cursor < bytes.count && isWhitespace(bytes[cursor]) { cursor += 1 }
                if cursor < bytes.count && bytes[cursor] == 58 {
                    cursor += 1
                    while cursor < bytes.count && isWhitespace(bytes[cursor]) { cursor += 1 }
                    if cursor < bytes.count && bytes[cursor] == 91 {
                        bracketStart = cursor
                        break
                    }
                }
                searchIndex = found + pattern.count
            } else {
                break
            }
        }
        guard let start = bracketStart else { return [] }
        var objects: [[String: Any]] = []
        var index = start + 1
        var inString = false
        var escape = false
        var objectDepth = 0
        var objectStart = -1
        while index < bytes.count {
            let byte = bytes[index]
            if inString {
                if escape { escape = false }
                else if byte == 92 { escape = true }
                else if byte == 34 { inString = false }
                index += 1
                continue
            }
            if byte == 34 { inString = true; index += 1; continue }
            if objectDepth == 0 && byte == 93 { break }
            if byte == 123 {
                if objectDepth == 0 { objectStart = index }
                objectDepth += 1
            } else if byte == 125 {
                if objectDepth > 0 {
                    objectDepth -= 1
                    if objectDepth == 0 && objectStart >= 0 {
                        if let object = try? JSONSerialization.jsonObject(with: Data(bytes[objectStart...index])) as? [String: Any] {
                            objects.append(object)
                        }
                        objectStart = -1
                    }
                }
            }
            index += 1
        }
        return objects
    }

    /// 读取顶层数组 key 内的每个子数组（JavRanking schemaVersion 3 的 videos 是行数组）。
    public static func arrays(in data: Data, key: String) -> [[Any]] {
        let bytes = [UInt8](data)
        guard let start = arrayContentStart(in: bytes, key: key) else { return [] }
        var arrays: [[Any]] = []
        var index = start + 1
        var inString = false
        var escape = false
        var arrayDepth = 0
        var arrayStart = -1
        while index < bytes.count {
            let byte = bytes[index]
            if inString {
                if escape { escape = false }
                else if byte == 92 { escape = true }
                else if byte == 34 { inString = false }
                index += 1
                continue
            }
            if byte == 34 { inString = true; index += 1; continue }
            if arrayDepth == 0 && byte == 93 { break }
            if byte == 91 {
                if arrayDepth == 0 { arrayStart = index }
                arrayDepth += 1
            } else if byte == 93 {
                if arrayDepth > 0 {
                    arrayDepth -= 1
                    if arrayDepth == 0 && arrayStart >= 0 {
                        if let object = try? JSONSerialization.jsonObject(with: Data(bytes[arrayStart...index])) as? [Any] {
                            arrays.append(object)
                        }
                        arrayStart = -1
                    }
                }
            }
            index += 1
        }
        return arrays
    }

    /// 读取顶层字符串数组（schemaVersion 3 的 cols）。
    public static func stringArray(in data: Data, key: String) -> [String] {
        let bytes = [UInt8](data)
        guard let start = arrayContentStart(in: bytes, key: key) else { return [] }
        var index = start
        var inString = false
        var escape = false
        while index < bytes.count {
            let byte = bytes[index]
            if inString {
                if escape { escape = false }
                else if byte == 92 { escape = true }
                else if byte == 34 { inString = false }
            } else {
                if byte == 34 { inString = true }
                else if byte == 93 { break }
            }
            index += 1
        }
        guard index < bytes.count else { return [] }
        let slice = Data(bytes[start...index])
        return (try? JSONSerialization.jsonObject(with: slice) as? [String]) ?? []
    }

    private static func arrayContentStart(in bytes: [UInt8], key: String) -> Int? {
        let pattern = Array("\"\(key)\"".utf8)
        guard !bytes.isEmpty, bytes.count > pattern.count else { return nil }
        var searchIndex = 0
        while searchIndex < bytes.count - pattern.count {
            guard let found = find(pattern, in: bytes, from: searchIndex) else { return nil }
            var cursor = found + pattern.count
            while cursor < bytes.count && isWhitespace(bytes[cursor]) { cursor += 1 }
            if cursor < bytes.count && bytes[cursor] == 58 {
                cursor += 1
                while cursor < bytes.count && isWhitespace(bytes[cursor]) { cursor += 1 }
                if cursor < bytes.count && bytes[cursor] == 91 { return cursor }
            }
            searchIndex = found + pattern.count
        }
        return nil
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 10 || byte == 13 || byte == 9
    }

    private static func find(_ pattern: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard start >= 0, start + pattern.count <= bytes.count else { return nil }
        var index = start
        let limit = bytes.count - pattern.count
        while index <= limit {
            if bytes[index] == pattern[0] {
                var matched = true
                for offset in 1..<pattern.count where bytes[index + offset] != pattern[offset] {
                    matched = false
                    break
                }
                if matched { return index }
            }
            index += 1
        }
        return nil
    }
}

// MARK: - JavRanking 索引压缩（兼容 v2 对象数组与 v3 列式行数组）

public struct PeachJavRankingCompactIndex {
    public var videosByCode: [String: [[String: Any]]]
    public var entitiesBySlug: [String: [String: Any]]
    public var entities: [[String: Any]]
    public var femaleKeys: Set<String>
    public var maleKeys: Set<String>

    public init(
        videosByCode: [String: [[String: Any]]] = [:],
        entitiesBySlug: [String: [String: Any]] = [:],
        entities: [[String: Any]] = [],
        femaleKeys: Set<String> = [],
        maleKeys: Set<String> = []
    ) {
        self.videosByCode = videosByCode
        self.entitiesBySlug = entitiesBySlug
        self.entities = entities
        self.femaleKeys = femaleKeys
        self.maleKeys = maleKeys
    }
}

public enum PeachJavRankingIndexParser {
    /// schemaVersion 3：顶层 cols 描述列名，videos 每行是数组，actors 每项为 [slug, name, genderNumber]（1 女 / 2 男）。
    /// schemaVersion 2：videos 仍是对象数组，保留原解析路径，避免旧磁盘缓存升级瞬间不可用。
    public static func compact(rawData: Data) -> PeachJavRankingCompactIndex {
        let objectVideos = PeachJSONArrayScanner.objects(in: rawData, key: "videos")
        let videos: [[String: Any]]
        if objectVideos.isEmpty {
            let cols = PeachJSONArrayScanner.stringArray(in: rawData, key: "cols")
            if !cols.isEmpty {
                videos = columnVideos(rawData: rawData, cols: cols)
            } else {
                videos = []
            }
        } else {
            videos = objectVideos
        }
        let entities = PeachJSONArrayScanner.objects(in: rawData, key: "entities")
        return buildCompact(videos: videos, entities: entities)
    }

    private static func columnVideos(rawData: Data, cols: [String]) -> [[String: Any]] {
        var columnIndex: [String: Int] = [:]
        for (index, name) in cols.enumerated() { columnIndex[name] = index }
        let rows = PeachJSONArrayScanner.arrays(in: rawData, key: "videos")
        var videos: [[String: Any]] = []
        videos.reserveCapacity(rows.count)
        for row in rows {
            guard let codeIndex = columnIndex["code"], codeIndex < row.count,
                  let code = row[codeIndex] as? String, !code.isEmpty else { continue }
            var item: [String: Any] = ["code": code]
            if let idIndex = columnIndex["id"], idIndex < row.count, let id = numericString(row[idIndex]), !id.isEmpty {
                item["videoId"] = id
            }
            if let titleIndex = columnIndex["title"], titleIndex < row.count, let title = row[titleIndex] as? String {
                item["title"] = title
            }
            if let dateIndex = columnIndex["date"], dateIndex < row.count, let date = row[dateIndex] as? String, !date.isEmpty {
                item["releaseDate"] = date
            }
            if let coverIndex = columnIndex["cover"], coverIndex < row.count, let cover = row[coverIndex] as? String,
               cover.hasPrefix("http://") || cover.hasPrefix("https://") || cover.hasPrefix("/") {
                item["coverUrl"] = cover
            }
            if let actorsIndex = columnIndex["actors"], actorsIndex < row.count, let rawActors = row[actorsIndex] as? [Any] {
                var links: [[String: Any]] = []
                for rawActor in rawActors {
                    guard let actor = rawActor as? [Any], actor.count >= 2 else { continue }
                    var link: [String: Any] = [:]
                    if let slug = actor[0] as? String, !slug.isEmpty { link["slug"] = slug }
                    if let name = actor[1] as? String, !name.isEmpty { link["name"] = name }
                    let genderNumber = actor.count > 2 ? integerValue(actor[2]) : nil
                    if genderNumber == 1 { link["gender"] = "female" }
                    else if genderNumber == 2 { link["gender"] = "male" }
                    if !link.isEmpty { links.append(link) }
                }
                item["actorLinks"] = links
            } else {
                item["actorLinks"] = []
            }
            if let makerIndex = columnIndex["maker"], makerIndex < row.count, let maker = numericString(row[makerIndex]), !maker.isEmpty {
                item["maker"] = maker
            }
            videos.append(item)
        }
        return videos
    }

    private static func buildCompact(videos: [[String: Any]], entities: [[String: Any]]) -> PeachJavRankingCompactIndex {
        var byCode: [String: [[String: Any]]] = [:]
        var female = Set<String>()
        var male = Set<String>()
        var genderBySlug: [String: String] = [:]
        for video in videos {
            let code = (video["code"] as? String) ?? ""
            guard !code.isEmpty else { continue }
            var item: [String: Any] = [:]
            for key in ["code", "videoId", "title", "releaseDate", "coverUrl"] where video[key] != nil {
                item[key] = video[key]
            }
            var links: [[String: Any]] = []
            if let rawLinks = video["actorLinks"] as? [[String: Any]] {
                for link in rawLinks {
                    var compactLink: [String: Any] = [:]
                    for key in ["name", "slug", "gender"] {
                        if let value = link[key] as? String, !value.isEmpty { compactLink[key] = value }
                    }
                    if !compactLink.isEmpty {
                        links.append(compactLink)
                        let gender = (compactLink["gender"] as? String ?? "").lowercased()
                        if let slug = compactLink["slug"] as? String, !slug.isEmpty, !gender.isEmpty {
                            genderBySlug[slug] = gender
                        }
                        let names = [compactLink["name"] as? String ?? ""]
                        for name in names {
                            guard let key = PeachPerformerRules.identityKey(name), !key.isEmpty else { continue }
                            if gender == "female" { female.insert(key) }
                            else if gender == "male" { male.insert(key) }
                        }
                    }
                }
            }
            item["actorLinks"] = links
            let keys = Set([
                PeachCodeMatcher.key(code),
                code.uppercased(),
                code.uppercased().replacingOccurrences(of: "-", with: ""),
            ].filter { !$0.isEmpty })
            for key in keys {
                var matches = byCode[key] ?? []
                if let videoID = item["videoId"], let existingIndex = matches.firstIndex(where: { "\($0["videoId"] ?? "")" == "\(videoID)" }) {
                    matches[existingIndex] = item
                } else {
                    matches.append(item)
                }
                byCode[key] = matches
            }
        }
        var bySlug: [String: [String: Any]] = [:]
        var compactEntities: [[String: Any]] = []
        for entity in entities {
            var item: [String: Any] = [:]
            for key in ["kind", "name", "slug", "imageUrl", "gender"] {
                if let value = entity[key] as? String, !value.isEmpty { item[key] = value }
            }
            let aliases = (entity["aliases"] as? [String])?.filter { !$0.isEmpty } ?? []
            item["aliases"] = aliases
            if let slug = item["slug"] as? String, !slug.isEmpty {
                if (item["kind"] as? String) == "actor" {
                    if item["gender"] == nil, let inferred = genderBySlug[slug] {
                        item["gender"] = inferred
                    }
                    bySlug[slug] = item
                }
            }
            compactEntities.append(item)
            if (item["kind"] as? String) == "actor" {
                let gender = (item["gender"] as? String ?? "").lowercased()
                let names = [item["name"] as? String ?? ""] + aliases
                for name in names {
                    guard let key = PeachPerformerRules.identityKey(name), !key.isEmpty else { continue }
                    if gender == "female" { female.insert(key) }
                    else if gender == "male" { male.insert(key) }
                }
            }
        }
        return PeachJavRankingCompactIndex(
            videosByCode: byCode,
            entitiesBySlug: bySlug,
            entities: compactEntities,
            femaleKeys: female,
            maleKeys: male
        )
    }

    private static func integerValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private static func numericString(_ value: Any?) -> String? {
        if let number = value as? NSNumber { return number.stringValue }
        if let int = value as? Int { return String(int) }
        if let string = value as? String { return string }
        return nil
    }
}