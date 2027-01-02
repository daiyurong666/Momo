import Foundation
import MOMCloud
import MOMDesign

/// MOM-Cloud 返回的通用 JSON 值，用于读取 LTX payload 中结构不固定的字段。
enum LTXCloudJSONValue: Decodable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([LTXCloudJSONValue])
    case object([String: LTXCloudJSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .number(Double(value))
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([LTXCloudJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: LTXCloudJSONValue].self) {
            self = .object(value)
        } else {
            self = .null
        }
    }

    var stringValue: String? {
        switch self {
        case .string(let value): return value
        case .number(let value):
            if value.rounded() == value { return String(Int64(value)) }
            return String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .number(let value): return value
        case .string(let value): return Double(value)
        default: return nil
        }
    }

    var stringArray: [String] {
        guard case .array(let values) = self else { return [] }
        return values.compactMap(\.stringValue).filter { !$0.isEmpty }
    }

    var objectValue: [String: LTXCloudJSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var arrayValue: [LTXCloudJSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }
}

struct LTXCloudRawItem: Decodable, Sendable {
    let itemID: String
    let code: String
    let title: String
    let category: String
    let actresses: [String]
    let tags: [String]
    let coverURL: String
    let detailURL: String
    let magnet: String
    let ed2k: String
    let publishedAt: Int64
    let payload: [String: LTXCloudJSONValue]

    enum CodingKeys: String, CodingKey {
        case code, title, category, actresses, tags, magnet, ed2k, payload
        case itemID = "item_id"
        case coverURL = "cover_url"
        case detailURL = "detail_url"
        case publishedAt = "published_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemID = (try? c.decode(String.self, forKey: .itemID)) ?? ""
        code = (try? c.decode(String.self, forKey: .code)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        category = (try? c.decode(String.self, forKey: .category)) ?? ""
        actresses = (try? c.decode([String].self, forKey: .actresses)) ?? []
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        coverURL = (try? c.decode(String.self, forKey: .coverURL)) ?? ""
        detailURL = (try? c.decode(String.self, forKey: .detailURL)) ?? ""
        magnet = (try? c.decode(String.self, forKey: .magnet)) ?? ""
        ed2k = (try? c.decode(String.self, forKey: .ed2k)) ?? ""
        if let value = try? c.decode(Int64.self, forKey: .publishedAt) {
            publishedAt = value
        } else if let text = try? c.decode(String.self, forKey: .publishedAt), let value = Int64(text) {
            publishedAt = value
        } else {
            publishedAt = 0
        }
        payload = (try? c.decode([String: LTXCloudJSONValue].self, forKey: .payload)) ?? [:]
    }
}

private struct LTXCloudListEnvelope: Decodable {
    let ok: Bool?
    let items: [LTXCloudRawItem]
    let total: Int
    let limit: Int
    let offset: Int
    let error: String?
}

private struct LTXCloudItemEnvelope: Decodable {
    let ok: Bool?
    let item: LTXCloudRawItem?
    let fetched: Bool?
    let stale: Bool?
    let fetchError: String?
    let linkError: String?
    let linkClaimError: String?
    let linkPending: Bool?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, item, fetched, stale, error
        case fetchError = "fetch_error"
        case linkError = "link_error"
        case linkClaimError = "link_claim_error"
        case linkPending = "link_pending"
    }
}

public struct LTXCloudItemResult: Sendable {
    public let item: LTXItem
    public let fetched: Bool
    public let stale: Bool
    public let refreshError: String?
    public let linkClaimError: String?
    public let linkPending: Bool

    public init(item: LTXItem, fetched: Bool, stale: Bool, refreshError: String?, linkClaimError: String? = nil, linkPending: Bool = false) {
        self.item = item
        self.fetched = fetched
        self.stale = stale
        self.refreshError = refreshError
        self.linkClaimError = linkClaimError
        self.linkPending = linkPending
    }
}

public struct LTXCloudServiceError: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

/// LTX 云端接入：目录分页、全字段搜索与详情刷新均走 MOM-Cloud。
/// 云模式不会触发本机 LTXCatalogStore 同步，也不会调用本机 LTX 过门或隐藏浏览器。
@MainActor
public final class LTXCloudService {
    public static let shared = LTXCloudService()

    private let pageLimit = 100
    private let searchCap = 200

    private init() {}

    public func catalog(offset: Int = 0, limit: Int = 60) async throws -> LTXCatalogPage {
        let safeLimit = max(1, min(limit, pageLimit))
        let safeOffset = max(0, offset)
        let data: Data
        do {
            data = try await MOMCloudClient.getData(
                path: "/api/ltx/items",
                queryItems: [
                    URLQueryItem(name: "limit", value: String(safeLimit)),
                    URLQueryItem(name: "offset", value: String(safeOffset)),
                ],
                timeout: 45
            )
        } catch let error as MOMCloudError {
            throw LTXCloudServiceError(error.localizedDescription)
        }
        let envelope: LTXCloudListEnvelope
        do {
            envelope = try JSONDecoder().decode(LTXCloudListEnvelope.self, from: data)
        } catch {
            throw LTXCloudServiceError("MOM-Cloud LTX 目录响应无法解析：\(error.localizedDescription)")
        }
        let items = envelope.items.map { Self.mapItem($0) }
        let total = envelope.total
        MOMRuntimeLog.log("[LTX][Cloud] 目录分页 offset=\(safeOffset) 收到=\(items.count) total=\(total)")
        return LTXCatalogPage(
            items: items,
            total: total,
            offset: safeOffset,
            limit: max(1, envelope.limit),
            catalogTotal: total,
            snapshot: "mom-cloud",
            sourceUpdatedAt: 0
        )
    }

    public func search(_ query: String, limit: Int = 200) async throws -> [LTXItem] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return [] }
        let target = max(1, min(limit, searchCap))
        // 云端 /api/ltx/items 已支持单页最多 200 条；一次请求拿齐，不再固定 100 条翻两页。
        let data: Data
        do {
            data = try await MOMCloudClient.getData(
                path: "/api/ltx/items",
                queryItems: [
                    URLQueryItem(name: "q", value: keyword),
                    URLQueryItem(name: "limit", value: String(target)),
                    URLQueryItem(name: "offset", value: "0"),
                ],
                timeout: 45
            )
        } catch let error as MOMCloudError {
            throw LTXCloudServiceError(error.localizedDescription)
        }
        let envelope: LTXCloudListEnvelope
        do {
            envelope = try JSONDecoder().decode(LTXCloudListEnvelope.self, from: data)
        } catch {
            throw LTXCloudServiceError("MOM-Cloud LTX 搜索响应无法解析：\(error.localizedDescription)")
        }
        var collected: [LTXItem] = []
        var seen = Set<String>()
        for raw in envelope.items {
            let item = Self.mapItem(raw)
            guard !item.code.isEmpty, seen.insert(item.code).inserted else { continue }
            collected.append(item)
            if collected.count >= target { break }
        }
        MOMRuntimeLog.log("[LTX][Cloud] 搜索完成 q=\(keyword) 收到=\(collected.count) total=\(envelope.total)")
        return collected
    }

    public func item(code: String, refresh: Bool = false) async throws -> LTXCloudItemResult {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty else { throw LTXCloudServiceError("LTX 番号为空，无法向 MOM-Cloud 请求") }
        let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? normalized
        let data: Data
        var queryItems: [URLQueryItem] = []
        if refresh {
            queryItems.append(URLQueryItem(name: "refresh", value: "1"))
        } else {
            // fast=1：详情页秒开，云端口径为立即返回缓存并后台领取链接。
            queryItems.append(URLQueryItem(name: "fast", value: "1"))
        }
        do {
            data = try await MOMCloudClient.getData(
                path: "/api/ltx/items/\(encoded)",
                queryItems: queryItems,
                timeout: refresh ? 75 : 20
            )
        } catch let error as MOMCloudError {
            if error.status == 404 {
                throw LTXCloudServiceError("MOM-Cloud 未收录 LTX 番号 \(normalized)")
            }
            throw LTXCloudServiceError(error.localizedDescription)
        }
        let envelope: LTXCloudItemEnvelope
        do {
            envelope = try JSONDecoder().decode(LTXCloudItemEnvelope.self, from: data)
        } catch {
            throw LTXCloudServiceError("MOM-Cloud LTX 详情响应无法解析：\(error.localizedDescription)")
        }
        guard let raw = envelope.item else {
            throw LTXCloudServiceError(envelope.error?.isEmpty == false ? envelope.error ?? "" : "MOM-Cloud 未返回 LTX 详情")
        }
        let mapped = Self.mapItem(raw)
        let message = envelope.fetchError?.trimmingCharacters(in: .whitespacesAndNewlines)
        let linkMessage = envelope.linkClaimError?.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedLinkError = envelope.linkError?.trimmingCharacters(in: .whitespacesAndNewlines)
        MOMRuntimeLog.log("[LTX][Cloud] 详情成功 code=\(mapped.code) resources=\(mapped.allResources.count) refresh=\(refresh) fetchError=\(message?.isEmpty == false ? "yes" : "no") linkError=\((linkMessage?.isEmpty == false || storedLinkError?.isEmpty == false) ? "yes" : "no")")
        let pending = envelope.linkPending ?? false
        MOMRuntimeLog.log("[LTX][Cloud] 详情 fast=\(!refresh) pending=\(pending) resources=\(mapped.allResources.count)")
        return LTXCloudItemResult(
            item: mapped,
            fetched: envelope.fetched ?? false,
            stale: envelope.stale ?? false,
            refreshError: (message?.isEmpty == false) ? message : nil,
            linkClaimError: (linkMessage?.isEmpty == false ? linkMessage : (storedLinkError?.isEmpty == false ? storedLinkError : nil)),
            linkPending: pending
        )
    }

    /// 仅读取云端缓存详情，不触发远端刷新；云模式进入详情时使用。
    public func cachedItem(code: String) async -> LTXItem? {
        (try? await item(code: code, refresh: false))?.item
    }

    static func mapItem(_ raw: LTXCloudRawItem) -> LTXItem {
        let payload = raw.payload
        let rawCode = raw.code.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = rawCode.isEmpty ? raw.itemID : rawCode
        let payloadTitle = payload["title"]?.stringValue ?? ""
        let payloadTitleZh = payload["title_zh"]?.stringValue ?? ""
        let title = payloadTitle.isEmpty ? raw.title : payloadTitle
        let titleZh = payloadTitleZh.isEmpty ? raw.title : payloadTitleZh
        let payloadActors = payload["actors"]?.stringArray ?? []
        let actors = raw.actresses.isEmpty ? payloadActors : raw.actresses
        let payloadGenres = payload["genres"]?.stringArray ?? []
        let genres = raw.tags.isEmpty ? payloadGenres : raw.tags
        let payloadCover = payload["cover"]?.stringValue ?? ""
        let cover = !raw.coverURL.isEmpty ? raw.coverURL : payloadCover
        let shot = payload["shot"]?.stringValue ?? ""
        let payloadURL = payload["url"]?.stringValue ?? ""
        let url = !payloadURL.isEmpty ? payloadURL : raw.detailURL
        let date = payload["date"]?.stringValue ?? ""
        let maker = payload["maker"]?.stringValue ?? ""
        let score = payload["score"]?.doubleValue ?? 0
        let size = int64Value(payload["size"]) ?? 0
        var addedAt = int64Value(payload["added_at"]) ?? 0
        if addedAt == 0 { addedAt = raw.publishedAt }

        var resources: [LTXResource] = []
        var seenLinks = Set<String>()
        func appendResource(_ link: String, type: String, size: Int64) {
            let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenLinks.insert(trimmed).inserted else { return }
            let lower = trimmed.lowercased()
            let resolvedType: String
            if !type.isEmpty {
                resolvedType = type
            } else if lower.hasPrefix("magnet:") {
                resolvedType = "magnet"
            } else if lower.hasPrefix("ed2k:") {
                resolvedType = "ed2k"
            } else {
                resolvedType = "link"
            }
            resources.append(LTXResource(link: trimmed, type: resolvedType, size: size, pending: false, addedAt: addedAt))
        }
        if let payloadResources = payload["resources"]?.arrayValue {
            for value in payloadResources {
                guard let object = value.objectValue else {
                    if let link = value.stringValue { appendResource(link, type: "", size: 0) }
                    continue
                }
                let link = object["link"]?.stringValue ?? object["url"]?.stringValue ?? ""
                let type = object["type"]?.stringValue ?? ""
                let itemSize = int64Value(object["size"]) ?? 0
                appendResource(link, type: type, size: itemSize)
            }
        }
        if !raw.magnet.isEmpty { appendResource(raw.magnet, type: "magnet", size: size) }
        if !raw.ed2k.isEmpty { appendResource(raw.ed2k, type: "ed2k", size: size) }
        let first = resources.first
        return LTXItem(
            code: code,
            title: title,
            titleZh: titleZh,
            actors: actors,
            date: date,
            maker: maker,
            cover: cover,
            shot: shot,
            url: url,
            score: score,
            size: size,
            link: first?.link ?? "",
            linkType: first?.type ?? "",
            resources: resources,
            genres: genres,
            addedAt: addedAt
        )
    }

    private static func int64Value(_ value: LTXCloudJSONValue?) -> Int64? {
        guard let value else { return nil }
        switch value {
        case .number(let number): return Int64(number)
        case .string(let text): return Int64(text.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }
}
