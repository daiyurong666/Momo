import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum LTXError: LocalizedError, Sendable {
    case gateFailed(String)
    case network(String)
    case server(status: Int, message: String)
    case invalidResponse(String)
    case cryptoUnavailable
    case noLink
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .gateFailed(let message):
            return "LTX 专区过门未完成：\(message)"
        case .network(let message):
            return "LTX 网络请求失败：\(message)"
        case .server(let status, let message):
            if status == 403 { return "LTX 过门凭证已失效，请点击「过门」完成验证后重试（HTTP 403）" }
            if status == 428 { return "LTX 加密会话已过期，正在重试（HTTP 428）" }
            return "LTX 请求返回 HTTP \(status)\(message.isEmpty ? "" : "：\(message)")"
        case .invalidResponse(let message):
            return "LTX 响应解析失败：\(message)"
        case .cryptoUnavailable:
            return "当前平台不支持 LTX 加密会话"
        case .noLink:
            return "该资源暂未解析到磁力或 ed2k 链接"
        case .cancelled:
            return "已取消"
        }
    }
}

/// LTX 封面 URL 过滤：DMM / 目录同步偶尔给出 nowprinting、noimage 或 placeholder 空白占位图，
/// 这些不是有效封面，必须过滤掉并改走真实封面或应用内「暂无封面」占位。
public enum LTXCoverURL {
    public static func isPlaceholder(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("nowprinting") || lower.contains("noimage") || lower.contains("placeholder")
    }
}

// MARK: - LTX 站内 DMM 封面规则（与 ltxlib 前端 Zb() 完全一致）

public enum LTXDMMCover {
    private static let seriesOne = Set("AEGE.AKDL.DANDY.DLDSS.DRPT.DVDES.FNS.FSDSS.FSET.FTAV.HAWA.HBAD.HNAMH.IENF.INDI.KIRE.MSFH.MTALL.NAMH.NAMHVR.NHDTA.NHDTB.NHDTC.NOSKN.PFT.PIH.RCTD.SDAB.SDAM.SDDE.SDEN.SDJS.SDMT.SDMU.SDNM.SDSI.SGKI.STAR.STARS.START.SUN.SVDVD.SVFLA.SVMGM.SVVRT.SW.SYBI".split(separator: ".").map(String.init))
    private static let series118 = Set(["ABP", "ABS", "BGN", "CHN", "DOCP", "EDD", "EIKR", "EVO", "FRD", "GNAB", "INU", "JBS", "JOB", "MAS", "MEK", "PXH", "SGA", "SRS", "TEM", "WAT", "YRZ"])

    public static func candidateURLs(for code: String) -> [String] {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: "^([A-Za-z0-9]+)-?(\\d+)$"),
              let match = regex.firstMatch(in: normalized, range: NSRange(location: 0, length: (normalized as NSString).length)),
              match.numberOfRanges == 3 else { return [] }
        let ns = normalized as NSString
        let prefix = ns.substring(with: match.range(at: 1)).uppercased()
        let number = ns.substring(with: match.range(at: 2))
        let padded = String(repeating: "0", count: max(0, 5 - number.count)) + number
        let lower = prefix.lowercased() + padded
        let ids: [String]
        if seriesOne.contains(prefix) {
            ids = ["1" + lower]
        } else if series118.contains(prefix) {
            ids = ["118" + lower]
        } else {
            ids = [lower, "1" + lower, "118" + lower]
        }
        return ids.map { "https://pics.dmm.co.jp/digital/video/\($0)/\($0)pl.jpg" }
    }

    public static func firstCandidate(for code: String) -> String? {
        candidateURLs(for: code).first
    }
}

// MARK: - 资源链接

public struct LTXResource: Codable, Hashable, Sendable, Identifiable {
    public var link: String
    public var type: String
    public var size: Int64
    public var pending: Bool
    public var addedAt: Int64

    public var id: String { "\(type)|\(link)|\(size)|\(addedAt)" }

    public var isMagnet: Bool { link.lowercased().hasPrefix("magnet:") }
    public var isEd2k: Bool { link.lowercased().hasPrefix("ed2k:") }
    public var isPlayable: Bool { isMagnet || isEd2k }
    public var resolvedType: String {
        if isMagnet { return "magnet" }
        if isEd2k { return "ed2k" }
        let trimmed = type.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "link" : trimmed
    }
    public var typeLabel: String {
        let lower = resolvedType.lowercased()
        if lower.contains("magnet") || lower == "magnet" { return "磁力" }
        if lower.contains("ed2k") { return "ed2k" }
        return type.isEmpty ? "链接" : type
    }
    public var displaySize: String {
        let resolved = effectiveSize
        guard resolved > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: resolved, countStyle: .file)
    }
    public var effectiveSize: Int64 {
        if size > 0 { return size }
        return LTXResource.inferSize(from: link)
    }

    public init(link: String, type: String = "", size: Int64 = 0, pending: Bool = false, addedAt: Int64 = 0) {
        self.link = link
        self.type = type
        self.size = size
        self.pending = pending
        self.addedAt = addedAt
    }

    public init?(dictionary: [String: Any]) {
        let linkValue = LTXJSON.string(dictionary["link"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !linkValue.isEmpty else { return nil }
        self.init(
            link: linkValue,
            type: LTXJSON.string(dictionary["type"]),
            size: LTXJSON.int64(dictionary["size"]),
            pending: (dictionary["pending"] as? Bool) ?? false,
            addedAt: LTXJSON.int64(dictionary["added_at"])
        )
    }

    enum CodingKeys: String, CodingKey {
        case link, type, size, pending
        case addedAt = "added_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        link = (try? c.decode(String.self, forKey: .link)) ?? ""
        type = (try? c.decode(String.self, forKey: .type)) ?? ""
        if let v = try? c.decode(Int64.self, forKey: .size) { size = v }
        else if let s = try? c.decode(String.self, forKey: .size), let v = Int64(s) { size = v }
        else { size = 0 }
        pending = (try? c.decode(Bool.self, forKey: .pending)) ?? false
        if let v = try? c.decode(Int64.self, forKey: .addedAt) { addedAt = v }
        else if let s = try? c.decode(String.self, forKey: .addedAt), let v = Int64(s) { addedAt = v }
        else { addedAt = 0 }
    }

    private static func inferSize(from link: String) -> Int64 {
        if link.lowercased().hasPrefix("ed2k://") {
            let parts = link.split(separator: "|", omittingEmptySubsequences: false)
            if parts.count > 4, let bytes = Int64(parts[3].trimmingCharacters(in: .whitespaces)) { return bytes }
        }
        if link.lowercased().hasPrefix("magnet:?") {
            let query = String(link.dropFirst(8))
            for pair in query.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if kv.count == 2, kv[0].lowercased() == "xl", let bytes = Int64(kv[1]) { return bytes }
            }
        }
        return 0
    }
}

// MARK: - 目录条目

public struct LTXItem: Identifiable, Hashable, Sendable, Codable {
    public let code: String
    public var title: String
    public var titleZh: String
    public var actors: [String]
    public var date: String
    public var maker: String
    public var cover: String
    public var shot: String
    public var url: String
    public var score: Double
    public var size: Int64
    public var link: String
    public var linkType: String
    public var resources: [LTXResource]
    public var genres: [String]
    public var addedAt: Int64

    public var id: String { code }
    public var displayTitle: String {
        let zh = titleZh.trimmingCharacters(in: .whitespacesAndNewlines)
        if !zh.isEmpty { return zh }
        let raw = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? code : raw
    }
    public var originalTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// 只返回真实封面；永不把剧照 shot 当作封面。内置目录已按 LTX 站内 DMM 规则补齐，运行期新增条目沿用同一规则。
    public var coverURLString: String {
        let trimmed = cover.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !LTXCoverURL.isPlaceholder(trimmed) { return trimmed }
        let fallback = LTXDMMCover.firstCandidate(for: code) ?? ""
        return LTXCoverURL.isPlaceholder(fallback) ? "" : fallback
    }
    public var shotURLString: String { shot.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var allResources: [LTXResource] {
        var output = resources.filter { $0.isPlayable }
        if let first = output.first { _ = first }
        let legacy = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if !legacy.isEmpty, legacy.lowercased().hasPrefix("magnet:") || legacy.lowercased().hasPrefix("ed2k:"),
           !output.contains(where: { $0.link == legacy }) {
            output.insert(LTXResource(link: legacy, type: linkType, size: size > 0 ? size : 0), at: 0)
        }
        return output
    }
    public var primaryResource: LTXResource? { allResources.first }
    public var hasPlayableLink: Bool { primaryResource != nil }
    public var isMagnet: Bool { primaryResource?.isMagnet ?? false }
    public var isEd2k: Bool { primaryResource?.isEd2k ?? false }
    public var linkTypeLabel: String {
        if let res = primaryResource { return res.typeLabel }
        if linkType.isEmpty { return "链接" }
        return linkType
    }
    public var displaySize: String {
        let bytes = max(size, allResources.map(\.effectiveSize).max() ?? 0)
        guard bytes > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    public var scoreText: String {
        guard score > 0 else { return "" }
        return String(format: "%.2f", score)
    }
    public var coverAspect: CGFloat { 3.0 / 4.0 }

    enum CodingKeys: String, CodingKey {
        case code, title, titleZh = "title_zh", actors, date, maker, cover, shot, url, score, size, link, linkType, resources, genres
        case addedAt = "added_at"
    }

    public init(
        code: String,
        title: String = "",
        titleZh: String = "",
        actors: [String] = [],
        date: String = "",
        maker: String = "",
        cover: String = "",
        shot: String = "",
        url: String = "",
        score: Double = 0,
        size: Int64 = 0,
        link: String = "",
        linkType: String = "",
        resources: [LTXResource] = [],
        genres: [String] = [],
        addedAt: Int64 = 0
    ) {
        self.code = code
        self.title = title
        self.titleZh = titleZh
        self.actors = actors
        self.date = date
        self.maker = maker
        self.cover = cover
        self.shot = shot
        self.url = url
        self.score = score
        self.size = size
        self.link = link
        self.linkType = linkType
        self.resources = resources
        self.genres = genres
        self.addedAt = addedAt
        syncPrimaryLink()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = (try? c.decode(String.self, forKey: .code)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        titleZh = (try? c.decode(String.self, forKey: .titleZh)) ?? ""
        actors = (try? c.decode([String].self, forKey: .actors)) ?? []
        date = (try? c.decode(String.self, forKey: .date)) ?? ""
        maker = (try? c.decode(String.self, forKey: .maker)) ?? ""
        cover = (try? c.decode(String.self, forKey: .cover)) ?? ""
        shot = (try? c.decode(String.self, forKey: .shot)) ?? ""
        url = (try? c.decode(String.self, forKey: .url)) ?? ""
        if let d = try? c.decode(Double.self, forKey: .score) { score = d }
        else if let s = try? c.decode(String.self, forKey: .score), let d = Double(s) { score = d }
        else { score = 0 }
        if let v = try? c.decode(Int64.self, forKey: .size) { size = v }
        else if let s = try? c.decode(String.self, forKey: .size), let v = Int64(s) { size = v }
        else { size = 0 }
        link = (try? c.decode(String.self, forKey: .link)) ?? ""
        linkType = (try? c.decode(String.self, forKey: .linkType)) ?? ""
        resources = (try? c.decode([LTXResource].self, forKey: .resources)) ?? []
        genres = (try? c.decode([String].self, forKey: .genres)) ?? []
        if let v = try? c.decode(Int64.self, forKey: .addedAt) { addedAt = v }
        else if let d = try? c.decode(Double.self, forKey: .addedAt) { addedAt = Int64(d) }
        else if let s = try? c.decode(String.self, forKey: .addedAt), let v = Int64(s) { addedAt = v }
        else { addedAt = 0 }
        syncPrimaryLink()
    }

    public init?(dictionary: [String: Any]) {
        let codeValue = LTXJSON.string(dictionary["code"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !codeValue.isEmpty else { return nil }
        let parsedResources: [LTXResource]
        if let rawResources = dictionary["resources"] as? [[String: Any]] {
            parsedResources = rawResources.compactMap { LTXResource(dictionary: $0) }
        } else {
            parsedResources = []
        }
        self.init(
            code: codeValue,
            title: LTXJSON.string(dictionary["title"]),
            titleZh: LTXJSON.string(dictionary["title_zh"]),
            actors: dictionary["actors"] as? [String] ?? [],
            date: LTXJSON.string(dictionary["date"]),
            maker: LTXJSON.string(dictionary["maker"]),
            cover: LTXJSON.string(dictionary["cover"]),
            shot: LTXJSON.string(dictionary["shot"]),
            url: LTXJSON.string(dictionary["url"]),
            score: LTXJSON.double(dictionary["score"]),
            size: LTXJSON.int64(dictionary["size"]),
            link: LTXJSON.string(dictionary["link"]),
            linkType: LTXJSON.string(dictionary["linkType"]),
            resources: parsedResources,
            genres: dictionary["genres"] as? [String] ?? [],
            addedAt: LTXJSON.int64(dictionary["added_at"])
        )
    }

    public mutating func syncPrimaryLink() {
        if let first = resources.first(where: \.isPlayable) {
            if link.isEmpty || !(link.lowercased().hasPrefix("magnet:") || link.lowercased().hasPrefix("ed2k:")) {
                link = first.link
                linkType = first.resolvedType
            }
        }
    }

    public mutating func mergeResources(_ incoming: [LTXResource]) {
        let playable = incoming.filter(\.isPlayable)
        guard !playable.isEmpty else { return }
        var existing = resources.filter(\.isPlayable)
        for res in playable where !existing.contains(where: { $0.link == res.link }) {
            existing.append(res)
        }
        resources = existing
        link = existing[0].link
        linkType = existing[0].resolvedType
    }
}

public struct LTXCatalogPage: Sendable {
    public let items: [LTXItem]
    public let total: Int
    public let offset: Int
    public let limit: Int
    public let catalogTotal: Int
    public let snapshot: String
    public let sourceUpdatedAt: Int64

    public init(
        items: [LTXItem],
        total: Int,
        offset: Int,
        limit: Int,
        catalogTotal: Int,
        snapshot: String,
        sourceUpdatedAt: Int64 = 0
    ) {
        self.items = items
        self.total = total
        self.offset = offset
        self.limit = limit
        self.catalogTotal = catalogTotal
        self.snapshot = snapshot
        self.sourceUpdatedAt = sourceUpdatedAt
    }

    public var hasMore: Bool { offset + items.count < total && !items.isEmpty }
}

enum LTXJSON {
    static func string(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }
    static func double(_ value: Any?) -> Double {
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String, let d = Double(s) { return d }
        return 0
    }
    static func int(_ value: Any?, default def: Int = 0) -> Int {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let n = Int(s) { return n }
        return def
    }
    static func int64(_ value: Any?) -> Int64 {
        if let n = value as? Int64 { return n }
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String, let n = Int64(s) { return n }
        return 0
    }
}

enum LTXModels {
    static func page(from dictionary: [String: Any]) -> LTXCatalogPage? {
        guard let rawItems = dictionary["items"] as? [[String: Any]] else { return nil }
        let items = rawItems.compactMap { LTXItem(dictionary: $0) }
        let total = LTXJSON.int(dictionary["total"], default: items.count)
        let offset = LTXJSON.int(dictionary["offset"], default: 0)
        let limit = LTXJSON.int(dictionary["limit"], default: items.count)
        let catalogTotal = LTXJSON.int(dictionary["catalogTotal"], default: total)
        let snapshot = LTXJSON.string(dictionary["snapshot"])
        let sourceUpdatedAt = LTXJSON.int64(dictionary["updated_at"])
        return LTXCatalogPage(
            items: items,
            total: total,
            offset: offset,
            limit: limit,
            catalogTotal: catalogTotal,
            snapshot: snapshot,
            sourceUpdatedAt: sourceUpdatedAt
        )
    }

    static func item(from dictionary: [String: Any]) -> LTXItem? {
        LTXItem(dictionary: dictionary)
    }

    static func parseInit(html: String) -> LTXCatalogPage? {
        guard let range = html.range(of: "id=\"__LTX_INIT__\""),
              let start = html.range(of: ">", range: range.upperBound..<html.endIndex),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex) else { return nil }
        let jsonText = String(html[start.upperBound..<end.lowerBound])
        guard let data = jsonText.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let firstPage = root["firstPage"] as? [String: Any] else { return nil }
        return page(from: firstPage)
    }
}

// MARK: - LTX 请求代理支持（读取项目既有 http-proxies.json / MOM_HTTP_PROXIES）

enum LTXProxySupport {
    private struct Endpoint {
        let scheme: String
        let host: String
        let port: Int
        let username: String?
        let password: String?
    }

    private static func configuredStrings() -> [String] {
        if let raw = ProcessInfo.processInfo.environment["MOM_HTTP_PROXIES"], !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return raw.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline }).map(String.init)
        }
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return [] }
        let url = support.appendingPathComponent("MOM/http-proxies.json")
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        if let array = try? JSONDecoder().decode([String].self, from: data) { return array }
        if let object = try? JSONDecoder().decode([String: [String]].self, from: data) { return object["proxies"] ?? [] }
        return []
    }

    private static func endpoint() -> Endpoint? {
        for raw in configuredStrings() {
            var input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !input.isEmpty else { continue }
            if !input.contains("://") { input = "http://" + input }
            guard let components = URLComponents(string: input), let host = components.host, !host.isEmpty else { continue }
            let scheme = (components.scheme ?? "http").lowercased()
            guard scheme == "http" || scheme == "https" || scheme == "socks5" || scheme == "socks5h" || scheme == "socks" else { continue }
            let port = components.port ?? (scheme == "https" ? 443 : (scheme.hasPrefix("socks") ? 1080 : 80))
            guard port > 0, port <= 65535 else { continue }
            return Endpoint(
                scheme: scheme.hasPrefix("socks") ? "socks5" : "http",
                host: host.lowercased(),
                port: port,
                username: components.user?.removingPercentEncoding,
                password: components.password?.removingPercentEncoding
            )
        }
        return nil
    }

    static func apply(to configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        guard let endpoint = endpoint() else { return configuration }
        var dictionary: [AnyHashable: Any]
        if endpoint.scheme == "socks5" {
            dictionary = [
                AnyHashable("SOCKSEnable"): 1,
                AnyHashable("SOCKSProxy"): endpoint.host,
                AnyHashable("SOCKSPort"): endpoint.port
            ]
        } else {
            dictionary = [
                AnyHashable("HTTPEnable"): 1,
                AnyHashable("HTTPProxy"): endpoint.host,
                AnyHashable("HTTPPort"): endpoint.port,
                AnyHashable("HTTPSEnable"): 1,
                AnyHashable("HTTPSProxy"): endpoint.host,
                AnyHashable("HTTPSPort"): endpoint.port
            ]
        }
        if let username = endpoint.username, !username.isEmpty {
            dictionary[AnyHashable("ProxyUsername")] = username
            dictionary[AnyHashable("ProxyPassword")] = endpoint.password ?? ""
        }
        configuration.connectionProxyDictionary = dictionary
        return configuration
    }

    static func makeSession(configuration: URLSessionConfiguration) -> URLSession {
        URLSession(configuration: apply(to: configuration))
    }
}