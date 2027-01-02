import Foundation
import CryptoKit
import MOMCloud
import MOMDesign

/// MOM-Cloud 返回的通用 JSON 值；用于承接 payload 中不固定结构的数据。
enum JavCloudJSONValue: Decodable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JavCloudJSONValue])
    case object([String: JavCloudJSONValue])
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
        } else if let value = try? container.decode([JavCloudJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JavCloudJSONValue].self) {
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

    var arrayValue: [JavCloudJSONValue]? {
        guard case .array(let values) = self else { return nil }
        return values
    }

    var objectValue: [String: JavCloudJSONValue]? {
        guard case .object(let values) = self else { return nil }
        return values
    }
}

struct JavCloudWork: Decodable, Sendable {
    let code: String
    let title: String
    let actresses: [String]
    let genres: [String]
    let studio: String
    let releaseDate: String
    let coverURL: String
    let stills: [String]
    let reviews: [JavReview]
    let sourceID: String
    let primarySource: String
    let sources: [JavCloudSource]
    let playback: [JavCloudPlayback]
    let payload: [String: JavCloudJSONValue]

    enum CodingKeys: String, CodingKey {
        case code, title, actresses, genres, studio, sources, playback, payload, stills, reviews
        case releaseDate = "release_date"
        case coverURL = "cover_url"
        case sourceID = "source_id"
        case primarySource = "primary_source"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = (try? c.decode(String.self, forKey: .code)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        actresses = (try? c.decode([String].self, forKey: .actresses)) ?? []
        genres = (try? c.decode([String].self, forKey: .genres)) ?? []
        studio = (try? c.decode(String.self, forKey: .studio)) ?? ""
        releaseDate = (try? c.decode(String.self, forKey: .releaseDate)) ?? ""
        coverURL = (try? c.decode(String.self, forKey: .coverURL)) ?? ""
        stills = (try? c.decode([String].self, forKey: .stills)) ?? []
        reviews = (try? c.decode([JavReview].self, forKey: .reviews)) ?? []
        sourceID = (try? c.decode(String.self, forKey: .sourceID)) ?? ""
        primarySource = (try? c.decode(String.self, forKey: .primarySource)) ?? sourceID
        sources = (try? c.decode([JavCloudSource].self, forKey: .sources)) ?? []
        playback = (try? c.decode([JavCloudPlayback].self, forKey: .playback)) ?? []
        payload = (try? c.decode([String: JavCloudJSONValue].self, forKey: .payload)) ?? [:]
    }
}

struct JavCloudSource: Decodable, Sendable {
    let sourceID: String
    let title: String
    let coverURL: String
    let releaseDate: String
    let playURL: String
    let playback: JavCloudPlayback?

    enum CodingKeys: String, CodingKey {
        case title, playback
        case sourceID = "source_id"
        case coverURL = "cover_url"
        case releaseDate = "release_date"
        case playURL = "play_url"
    }
}

struct JavCloudStreamVariant: Decodable, Sendable {
    let url: String
    let quality: String?
    let resolution: String?
    let bandwidth: Double?
}

struct JavCloudPlayback: Decodable, Sendable {
    let sourceID: String
    let playURL: String?
    let provider: String?
    let url: String?
    let kind: String?
    let container: String?
    let quality: String?
    let headers: [String: String]?
    let playlistURL: String?
    let streams: [JavCloudStreamVariant]?

    enum CodingKeys: String, CodingKey {
        case sourceID = "source_id"
        case playURL = "play_url"
        case provider, url, kind, container, quality, headers, streams
        case playlistURL = "playlist_url"
    }
}

private struct JavCloudResolveEnvelope: Decodable {
    let ok: Bool?
    let error: String?
    let refreshError: String?
    let item: JavCloudWork?

    enum CodingKeys: String, CodingKey {
        case ok, error, item
        case refreshError = "refresh_error"
    }
}

/// JAV 云端接入：首页/榜单/搜索索引经云端中转，详情与 JavPlayPro / 123AV / JavDay / Jable 播放地址经云端解析。
/// 开启 MOM-Cloud 时不会调用本机过门器，也不会回退到本机抓取；四个线路均由云端提供解析结果。
/// 持久化：解析原始响应按 `source|code` 落盘到 `JavCloudCache`，冷启动/切模块/重进详情先秒开缓存，再后台刷新。
@MainActor
public final class JavCloudService {
    public static let shared = JavCloudService()

    private var cache: [String: (work: JavCloudWork, at: Date)] = [:]
    private var inFlight: [String: Task<JavCloudWork, Error>] = [:]
    private var inFlightTokens: [String: UUID] = [:]
    private let cacheTTL: TimeInterval = 90
    private let memoryFreshTTL: TimeInterval = 10 * 60
    private let metadataDiskFreshTTL: TimeInterval = 24 * 60 * 60
    private let playbackDiskFreshTTL: TimeInterval = 2 * 60 * 60
    private let maxDiskAge: TimeInterval = 7 * 24 * 60 * 60

    private static let diskFolder: URL = MOMCacheNamespace.supportDirectory("JavCloudCache")

    private init() {}

    // MARK: - 原始中转

    public func relayData(cloudPath: String, timeout: TimeInterval = 45) async throws -> Data {
        let normalized = cloudPath.hasPrefix("/") ? cloudPath : "/" + cloudPath
        do {
            return try await MOMCloudClient.getData(
                path: "/api/jav/relay",
                queryItems: [URLQueryItem(name: "path", value: normalized)],
                timeout: timeout
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as MOMCloudError {
            throw JavError.network(error.localizedDescription)
        }
    }

    public func relayText(url: URL, timeout: TimeInterval = 45) async throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == "javranking.cc" else {
            throw JavError.invalidURL
        }
        var path = components.percentEncodedPath
        if path.isEmpty { path = "/zh-hans/" }
        if let query = components.percentEncodedQuery, !query.isEmpty {
            path += "?" + query
        }
        let data = try await relayData(cloudPath: path, timeout: timeout)
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            throw JavError.parse("MOM-Cloud 中转返回为空")
        }
        return text
    }

    public func fetchSearchIndexData() async throws -> Data {
        let data = try await relayData(cloudPath: "/zh-hans/search-index.json", timeout: 95)
        guard data.count > 1024 else {
            throw JavError.parse("MOM-Cloud JavRanking 搜索索引返回为空")
        }
        return data
    }

    // MARK: - 详情与播放

    public func clearCache() {
        cache.removeAll()
        inFlight.removeAll()
        inFlightTokens.removeAll()
    }

    /// 详情元数据请求：只让云端返回 JavRanking 主元数据，不再等待四个播放源全部抓完。
    func resolve(code: String, refresh: Bool = false) async throws -> JavCloudWork {
        try await resolveWork(code: code, source: "metadata", refresh: refresh)
    }

    /// 单个播放源解析请求：只等待目标源，JavPlayPro 的响应不再被 123AV 浏览器任务拖慢。
    private func resolveSource(code: String, sourceID: String, refresh: Bool) async throws -> JavCloudWork {
        try await resolveWork(code: code, source: sourceID, refresh: refresh)
    }

    private func resolveWork(code: String, source: String, refresh: Bool) async throws -> JavCloudWork {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty else { throw JavError.noPlayback("JavRanking 影片缺少番号，无法向 MOM-Cloud 请求") }
        let key = "\(source)|\(normalized)"
        let memoryTTL = max(cacheTTL, memoryFreshTTL)
        if !refresh, let entry = cache[key], Date().timeIntervalSince(entry.at) <= memoryTTL {
            return entry.work
        }
        var staleWork: JavCloudWork?
        if !refresh, let disk = Self.readDisk(key: key, maxAge: maxDiskAge) {
            staleWork = disk.work
            let freshWindow = source == "metadata" ? metadataDiskFreshTTL : playbackDiskFreshTTL
            let age = Date().timeIntervalSince(disk.savedAt)
            cache[key] = (disk.work, Date())
            if age <= freshWindow {
                MOMRuntimeLog.log("[Jav][Cloud] 命中磁盘缓存 source=\(source) code=\(normalized) age=\(Int(age))s")
                return disk.work
            }
            MOMRuntimeLog.log("[Jav][Cloud] 命中过期磁盘缓存先展示 source=\(source) code=\(normalized) age=\(Int(age))s")
            scheduleBackgroundRefresh(key: key, code: normalized, source: source)
            return disk.work
        }
        let encodedCode = normalized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? normalized
        do {
            let work = try await awaitInFlight(key: key) {
                Task {
                    try await Self.fetchResolve(
                        code: normalized,
                        encodedCode: encodedCode,
                        source: source,
                        refresh: refresh,
                        cacheKey: key
                    )
                }
            }
            cache[key] = (work, Date())
            return work
        } catch {
            if let stale = staleWork {
                MOMRuntimeLog.log("[Jav][Cloud] 云端刷新失败，回退过期磁盘缓存 source=\(source) code=\(normalized) error=\(error.localizedDescription)")
                return stale
            }
            throw error
        }
    }

    private func awaitInFlight(key: String, start: () -> Task<JavCloudWork, Error>) async throws -> JavCloudWork {
        if let task = inFlight[key] {
            MOMRuntimeLog.log("[Jav][Cloud] 合并进行中的解析 key=\(key)")
            return try await task.value
        }
        let task = start()
        let token = UUID()
        inFlight[key] = task
        inFlightTokens[key] = token
        defer {
            if inFlightTokens[key] == token {
                inFlight[key] = nil
                inFlightTokens[key] = nil
            }
        }
        return try await task.value
    }

    private func scheduleBackgroundRefresh(key: String, code: String, source: String) {
        guard inFlight[key] == nil else { return }
        let encodedCode = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        Task { [weak self] in
            guard let self else { return }
            let task = Task {
                try await Self.fetchResolve(
                    code: code,
                    encodedCode: encodedCode,
                    source: source,
                    refresh: true,
                    cacheKey: key
                )
            }
            let token = UUID()
            self.inFlight[key] = task
            self.inFlightTokens[key] = token
            defer {
                if self.inFlightTokens[key] == token {
                    self.inFlight[key] = nil
                    self.inFlightTokens[key] = nil
                }
            }
            if let work = try? await task.value {
                self.cache[key] = (work, Date())
                MOMRuntimeLog.log("[Jav][Cloud] 后台刷新完成 source=\(source) code=\(code)")
            }
        }
    }

    private static func fetchResolve(
        code: String,
        encodedCode: String,
        source: String,
        refresh: Bool,
        cacheKey: String
    ) async throws -> JavCloudWork {
        let data: Data
        var queryItems = [URLQueryItem(name: "source", value: source)]
        if refresh {
            queryItems.append(URLQueryItem(name: "refresh", value: "1"))
        }
        do {
            data = try await MOMCloudClient.getData(
                path: "/api/jav/resolve/\(encodedCode)",
                queryItems: queryItems,
                timeout: 80
            )
        } catch let error as MOMCloudError {
            if error.status == 404 || error.code == "JAV_NOT_FOUND" {
                let detail = error.detail.isEmpty ? "JavRanking 未收录，JavPlayPro 与 123AV 也没有可用结果" : error.detail
                throw JavError.noPlayback("MOM-Cloud 未找到 \(code)：\(detail)")
            }
            throw JavError.network(error.localizedDescription)
        }
        let envelope: JavCloudResolveEnvelope
        do {
            envelope = try JSONDecoder().decode(JavCloudResolveEnvelope.self, from: data)
        } catch {
            throw JavError.parse("MOM-Cloud 详情响应无法解析：\(error.localizedDescription)")
        }
        guard let work = envelope.item else {
            let detail = envelope.refreshError?.isEmpty == false ? envelope.refreshError ?? "" : (envelope.error ?? "JAV_NOT_FOUND")
            throw JavError.noPlayback("MOM-Cloud 未返回 \(code) 的详情：\(detail)")
        }
        writeDisk(key: cacheKey, data: data)
        return work
    }

    // MARK: - 云端解析磁盘缓存

    private static func diskFileURL(key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return diskFolder.appendingPathComponent(name + ".json")
    }

    private static func readDisk(key: String, maxAge: TimeInterval) -> (work: JavCloudWork, savedAt: Date)? {
        let url = diskFileURL(key: key)
        guard let data = try? Data(contentsOf: url),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let savedAt = attrs[.modificationDate] as? Date,
              Date().timeIntervalSince(savedAt) <= maxAge,
              let envelope = try? JSONDecoder().decode(JavCloudResolveEnvelope.self, from: data),
              let work = envelope.item else { return nil }
        return (work, savedAt)
    }

    private static func writeDisk(key: String, data: Data) {
        try? data.write(to: diskFileURL(key: key), options: .atomic)
    }

    func makeJavItem(from work: JavCloudWork, fallback: JavItem? = nil) -> JavItem {
        let resolvedCode = work.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (fallback?.code ?? "")
            : work.code
        let videoID = work.payload["video_id"]?.stringValue ?? ""
        let identifier: String
        if !videoID.isEmpty {
            identifier = videoID
        } else if let fallback, !fallback.identifier.isEmpty {
            identifier = fallback.identifier
        } else {
            identifier = resolvedCode
        }
        let payloadURL = work.payload["url"]?.stringValue ?? ""
        let detailURL: String
        if !payloadURL.isEmpty {
            detailURL = payloadURL
        } else if let fallback, !fallback.detailURLString.isEmpty {
            detailURL = fallback.detailURLString
        } else {
            detailURL = "https://javranking.cc/zh-hans/videos/\(identifier)/"
        }
        let title = work.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (fallback?.title ?? resolvedCode)
            : work.title
        let listCover = fallback?.coverURLString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cloudCover = work.coverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cover = !listCover.isEmpty ? listCover : (!cloudCover.isEmpty ? cloudCover : (fallback?.coverURLString ?? ""))
        let release = work.releaseDate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (work.payload["date"]?.stringValue ?? fallback?.releaseDate ?? "")
            : work.releaseDate
        let actors = work.actresses.isEmpty ? (fallback?.actors ?? []) : work.actresses
        let score: String
        if let value = work.payload["score"]?.doubleValue, value > 0 {
            score = value.rounded() == value ? String(Int64(value)) : String(format: "%.1f", value)
        } else {
            score = fallback?.score ?? ""
        }
        let magnets = work.payload["magnets"]?.stringArray.filter {
            let lower = $0.lowercased()
            return lower.hasPrefix("magnet:") || lower.hasPrefix("ed2k://")
        } ?? []
        let finalMagnets = magnets.isEmpty ? (fallback?.magnets ?? []) : magnets
        var parsedMagnetTags: [String: [String]] = [:]
        if let rawTags = work.payload["magnet_tags"]?.objectValue {
            for (link, value) in rawTags {
                let tags = value.stringArray
                if !tags.isEmpty { parsedMagnetTags[link] = tags }
            }
        }
        let finalMagnetTags: [String: [String]]? = parsedMagnetTags.isEmpty
            ? (fallback?.magnetTags)
            : parsedMagnetTags
        let cloudStills = work.stills.filter { url in
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && (trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://"))
        }
        let finalStills: [String]? = cloudStills.isEmpty ? fallback?.stills : cloudStills
        var payloadReviews: [JavReview] = []
        if let rawReviews = work.payload["reviews"]?.arrayValue {
            for raw in rawReviews {
                guard let object = raw.objectValue,
                      let content = object["content"]?.stringValue, !content.isEmpty else { continue }
                let id = object["id"]?.stringValue ?? object["reviewId"]?.stringValue ?? ""
                let author = object["author"]?.stringValue ?? "匿名用户"
                let rating = object["rating"]?.doubleValue
                let likes = Int(object["likes"]?.doubleValue ?? object["likeCount"]?.doubleValue ?? 0)
                let date = object["date"]?.stringValue ?? ""
                payloadReviews.append(JavReview(
                    id: id.isEmpty ? "\(author)-\(date)-\(String(content.prefix(24)))" : id,
                    author: author,
                    rating: rating,
                    likes: max(0, likes),
                    content: content,
                    date: date
                ))
            }
        }
        let cloudReviews = work.reviews.isEmpty ? payloadReviews : work.reviews
        let finalReviews: [JavReview]? = cloudReviews.isEmpty ? fallback?.reviews : cloudReviews
        return JavItem(
            source: .javranking,
            identifier: identifier,
            title: title,
            code: resolvedCode,
            detailURLString: detailURL,
            coverURLString: cover,
            stills: finalStills,
            reviews: finalReviews,
            releaseDate: release,
            score: score,
            actors: actors,
            synopsis: title,
            magnets: finalMagnets,
            magnetTags: finalMagnetTags,
            streams: [],
            previewOnly: true,
            detailLoaded: true
        )
    }

    public func playbackStreams(
        for source: JavPlaybackSource,
        item: JavItem,
        forceRefresh: Bool = false
    ) async throws -> [JavStream] {
        let targetID: String
        switch source {
        case .javPlayPro: targetID = "javplaypro"
        case .av123: targetID = "123av"
        case .javDay: targetID = "javday"
        case .jable: targetID = "jable"
        default:
            throw JavError.noPlayback("MOM-Cloud 不提供 \(source.displayName) 播放地址")
        }
        let work = try await resolveSource(code: item.code, sourceID: targetID, refresh: forceRefresh)
        let entries = work.playback.filter { $0.sourceID.lowercased() == targetID }
        var streams: [JavStream] = []
        var seen = Set<String>()
        for (entryIndex, entry) in entries.enumerated() {
            let headers = entry.headers ?? [:]
            let variants = entry.streams ?? []
            if !variants.isEmpty {
                for (variantIndex, variant) in variants.enumerated() {
                    let urlString = variant.url.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !urlString.isEmpty, seen.insert(urlString).inserted else { continue }
                    let quality = normalizedCloudQuality(variant.quality)
                    let ext = URL(string: urlString)?.pathExtension.lowercased() ?? ""
                    let kind = (source == .av123 || ext.isEmpty) ? "m3u8" : ext
                    streams.append(JavStream(
                        id: "cloud-\(targetID)-\(entryIndex)-\(variantIndex)-\(urlString.hashValue)",
                        title: "MOM-Cloud · \(source.displayName) · \(quality)",
                        urlString: urlString,
                        kind: kind,
                        container: "",
                        headers: headers,
                        preview: false,
                        playbackSource: source,
                        quality: quality
                    ))
                    if streams.count >= 16 { break }
                }
                if streams.count >= 16 { break }
                continue
            }
            let urlString = (entry.playURL ?? entry.url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !urlString.isEmpty, seen.insert(urlString).inserted else { continue }
            let quality = normalizedCloudQuality(entry.quality)
            let ext = URL(string: urlString)?.pathExtension.lowercased() ?? ""
            let container: String
            let kind: String
            if source == .javPlayPro {
                if ext == "png" || ext == "jplp" || ext == "jpvr" || entry.container?.lowercased() == "jplp" {
                    container = "jplp"
                } else {
                    container = entry.container ?? ""
                }
                kind = ext.isEmpty ? (entry.kind ?? "m3u8") : ext
            } else {
                container = ""
                kind = ext.isEmpty ? "m3u8" : ext
            }
            streams.append(JavStream(
                id: "cloud-\(targetID)-\(entryIndex)-\(urlString.hashValue)",
                title: "MOM-Cloud · \(source.displayName) · \(quality)",
                urlString: urlString,
                kind: kind,
                container: container,
                headers: headers,
                preview: false,
                playbackSource: source,
                quality: quality
            ))
            if streams.count >= 16 { break }
        }
        guard !streams.isEmpty else {
            throw JavError.noPlayback("MOM-Cloud 未返回 \(source.displayName) 播放地址；请稍后重试或关闭 MOM-Cloud 开关使用本机代码")
        }
        MOMRuntimeLog.log("[Jav][Cloud] 播放源就绪 code=\(item.code) source=\(source.displayName) streams=\(streams.count)")
        return streams
    }

    private func normalizedCloudQuality(_ raw: String?) -> String {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty || value == "自动" { return "未知" }
        return value
    }
}
