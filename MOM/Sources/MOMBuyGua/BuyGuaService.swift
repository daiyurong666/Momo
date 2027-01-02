import Foundation
import MOMCloud
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct BuyGuaCloudPage: Decodable {
    let ok: Bool?
    let html: String?
    let home: String?
    let final_url: String?
    let cached: Bool?
}

// MARK: - 日志
public enum BuyGuaLog {
    private static let lock = NSLock()

    public static func write(_ message: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] [BuyGua] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let folder = documents.appendingPathComponent("MOM", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("app.log")
        lock.lock()
        defer { lock.unlock() }
        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - 服务
/// 5.1 `PeachBuyGuaService` 的 Swift 移植与当前可用镜像适配：
/// - 基线域名按可用性回退（5.1 的 51cg1/2/9 当前均 503；实测 51cg5.com 301 → 51cg5.crodbjgy.cc 可用）
/// - 列表/搜索/翻页、详情正文、点播现解析、图片/密钥/分片数据请求
/// - 瞬时 TLS/连接失败自动重试；解析地址成功后记忆实际生效域名 10 分钟
public final class BuyGuaService: @unchecked Sendable {
    public static let shared = BuyGuaService()

    /// 5.1 基线域名在前，其后为当前实测可用镜像与备用。
    public static let homes: [String] = [
        "https://51cg5.com",
        "https://51cg5.crodbjgy.cc",
        "https://51cg5.jqxjdqms.cc",
        "https://51cg1.com",
        "https://51cg2.com",
        "https://51cg9.com"
    ]

    public static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
    private static let homeTTL: TimeInterval = 600
    private static let videoCacheTTL: TimeInterval = 20

    private let lock = NSLock()
    private var resolvedHome: String?
    private var resolvedAt: Date?
    private var blockCache: [String: BuyGuaDetailResult] = [:]
    private var videoCache: [String: (video: BuyGuaResolvedVideo, at: Date)] = [:]
    private let session: URLSession

    public init(configuration: URLSessionConfiguration? = nil) {
        let config = configuration ?? URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 35
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        self.session = URLSession(configuration: config)
    }

    // MARK: 当前基线

    public var currentHome: String {
        lock.lock()
        defer { lock.unlock() }
        if let resolvedHome, let resolvedAt, Date().timeIntervalSince(resolvedAt) < Self.homeTTL {
            return resolvedHome
        }
        return Self.homes[0]
    }

    public var currentReferer: String {
        currentHome.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
    }

    public func mediaHeaders() -> [String: String] {
        [
            "Referer": currentReferer,
            "User-Agent": Self.userAgent,
            "Accept": "*/*"
        ]
    }

    private func candidateHomes() -> [String] {
        var list: [String] = []
        lock.lock()
        if let resolvedHome, let resolvedAt, Date().timeIntervalSince(resolvedAt) < Self.homeTTL {
            list.append(resolvedHome)
        }
        lock.unlock()
        for home in Self.homes where !list.contains(home) {
            list.append(home)
        }
        return list
    }

    private func markResolved(_ home: String) {
        lock.lock()
        resolvedHome = home
        resolvedAt = Date()
        lock.unlock()
    }

    private func cachedDetailIfPresent(_ id: String) -> BuyGuaDetailResult? {
        lock.lock()
        defer { lock.unlock() }
        return blockCache[id]
    }

    private func storeDetail(_ result: BuyGuaDetailResult, id: String) {
        lock.lock()
        blockCache[id] = result
        lock.unlock()
    }

    private func cachedVideoIfFresh(_ key: String) -> BuyGuaResolvedVideo? {
        lock.lock()
        defer { lock.unlock() }
        guard let cached = videoCache[key],
              Date().timeIntervalSince(cached.at) < Self.videoCacheTTL else { return nil }
        return cached.video
    }

    private func storeVideo(_ video: BuyGuaResolvedVideo, key: String) {
        lock.lock()
        videoCache[key] = (video, Date())
        lock.unlock()
    }

    private static func origin(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme, let host = url.host else { return nil }
        if let port = url.port { return "\(scheme)://\(host):\(port)" }
        return "\(scheme)://\(host)"
    }

    // MARK: 页面请求

    /// 5.1 `fetchPath:`：按候选基线逐条容灾；单个基线失败立即换下一条（镜像/重定向域已并列，避免单条超时拖慢首屏）。
    public func fetchHTML(path: String) async throws -> (html: String, home: String) {
        let normalizedPath = path.hasPrefix("/") ? path : "/" + path
        let cloudKey = "buygua:page"
        if MOMCloudFeatureFlags.isEnabled(.buygua), !MOMCloudCircuitBreaker.shouldSkip(cloudKey) {
            do {
                let page = try await MOMCloudClient.getJSON(
                    BuyGuaCloudPage.self,
                    path: "/api/buygua/page",
                    queryItems: [URLQueryItem(name: "path", value: normalizedPath)],
                    timeout: 35
                )
                guard let html = page.html, html.count >= 256 else {
                    throw BuyGuaError.noAvailableLine
                }
                let home = (page.home?.isEmpty == false) ? page.home! : (Self.origin(of: URL(string: normalizedPath)) ?? "")
                if !home.isEmpty { markResolved(home) }
                MOMCloudCircuitBreaker.recordSuccess(cloudKey)
                return (html, home)
            } catch let error as BuyGuaError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                MOMCloudCircuitBreaker.recordFailure(cloudKey, cooldown: 120, threshold: 1)
                BuyGuaLog.write("云端页面请求失败，回退本机线路 path=\(normalizedPath) reason=\(error.localizedDescription)")
            }
        }
        let candidates = candidateHomes()
        var lastReason = "无可用线路"

        for home in candidates {
            if Task.isCancelled { throw CancellationError() }
            guard let url = URL(string: home + normalizedPath) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 15
            request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue(home + "/", forHTTPHeaderField: "Referer")
            request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    lastReason = "HTTP \(status)"
                    continue
                }
                guard data.count >= 256 else {
                    lastReason = "页面内容过短"
                    continue
                }
                let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                guard !html.isEmpty else {
                    lastReason = "页面为空"
                    continue
                }
                let effectiveHome = Self.origin(of: response.url) ?? home
                markResolved(effectiveHome)
                return (html, effectiveHome)
            } catch {
                if Task.isCancelled || (error as? CancellationError) != nil { throw error }
                lastReason = error.localizedDescription
            }
        }
        BuyGuaLog.write("页面请求失败 path=\(normalizedPath) reason=\(lastReason)")
        throw BuyGuaError.noAvailableLine
    }

    // MARK: 列表

    public func loadList(route: String, query: String, page: Int) async throws -> BuyGuaListPage {
        let path = BuyGuaHTMLParser.routePath(route: route, query: query, page: page)
        let (html, home) = try await fetchHTML(path: path)
        let sortByTime = BuyGuaHTMLParser.isRecommendFeed(route: route, query: query)
        let items = BuyGuaHTMLParser.cards(fromHTML: html, home: home, sortByTime: sortByTime)
        BuyGuaLog.write("列表 path=\(path) home=\(home) cards=\(items.count)")
        guard !items.isEmpty else { throw BuyGuaError.emptyList }
        return BuyGuaListPage(
            items: items,
            page: page,
            hasMore: BuyGuaHTMLParser.hasNextPage(html: html, page: page),
            home: home,
            rawCardCount: items.count
        )
    }

    // MARK: 详情

    private func detailPath(for item: BuyGuaItem) -> String {
        if let components = URLComponents(string: item.detailURLString), !components.path.isEmpty {
            let query = components.query.map { "?\($0)" } ?? ""
            return components.path + query
        }
        if !item.detailPath.isEmpty { return item.detailPath }
        return "/archives/\(item.id)/"
    }

    public func cachedDetail(for item: BuyGuaItem) -> BuyGuaDetailResult? {
        cachedDetailIfPresent(item.id)
    }

    public func loadDetail(item: BuyGuaItem) async throws -> BuyGuaDetailResult {
        if let cached = cachedDetailIfPresent(item.id) { return cached }
        let path = detailPath(for: item)
        let (html, home) = try await fetchHTML(path: path)
        let result = BuyGuaHTMLParser.detail(fromHTML: html, home: home)
        BuyGuaLog.write("详情 id=\(item.id) home=\(home) blocks=\(result.blocks.count) body=\(result.rawBodyLength) hasVideo=\(result.hasVideoBlock)")
        guard !result.blocks.isEmpty else { throw BuyGuaError.emptyDetail }
        storeDetail(result, id: item.id)
        return result
    }

    private func freshDetailHTML(for item: BuyGuaItem) async throws -> (html: String, home: String) {
        let path = detailPath(for: item)
        return try await fetchHTML(path: path)
    }

    // MARK: 点播现解析

    /// 点播时现取详情页 HTML，解析指定 video id 的 `data-config.video.url`；20 秒缓存应对同一条目重复播放。
    public func resolveVideo(item: BuyGuaItem, videoID: String) async throws -> BuyGuaResolvedVideo {
        let key = "\(item.id)|\(videoID)"
        if let cached = cachedVideoIfFresh(key) { return cached }

        let (html, home) = try await freshDetailHTML(for: item)
        guard let resolved = BuyGuaHTMLParser.resolveVideo(inHTML: html, videoID: videoID, home: home) else {
            BuyGuaLog.write("现解析失败 id=\(item.id) videoID=\(videoID) home=\(home)")
            throw BuyGuaError.videoUnavailable
        }
        storeVideo(resolved, key: key)
        BuyGuaLog.write("现解析成功 id=\(item.id) videoID=\(videoID) host=\(resolved.url.host ?? "-") format=\(resolved.format)")
        return resolved
    }

    public func clearPlaybackCache() {
        lock.lock()
        videoCache.removeAll()
        lock.unlock()
    }

    public func clearAllCaches() {
        lock.lock()
        blockCache.removeAll()
        videoCache.removeAll()
        resolvedHome = nil
        resolvedAt = nil
        lock.unlock()
    }

    // MARK: 图片 / 下载原始数据

    public func imageData(remoteURL: String) async throws -> Data {
        guard let url = URL(string: remoteURL) else { throw BuyGuaError.imageUnavailable }
        let requestURL: URL
        if MOMCloudFeatureFlags.isEnabled(.images),
           let proxy = MOMCloudImage.proxyURL(
                for: remoteURL,
                maxPixel: nil,
                rawData: true,
                referer: currentReferer
           ) {
            requestURL = proxy
        } else {
            requestURL = url
        }
        var request = URLRequest(url: requestURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 25
        request.setValue("image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if requestURL == url {
            request.setValue(currentReferer, forHTTPHeaderField: "Referer")
        }
        var lastStatus = 0
        for attempt in 0..<3 {
            if Task.isCancelled { throw CancellationError() }
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                lastStatus = status
                if status == 200, !data.isEmpty { return data }
            } catch {
                if Task.isCancelled || (error as? CancellationError) != nil { throw error }
            }
            if attempt < 2 { try? await Task.sleep(nanoseconds: 250_000_000) }
        }
        BuyGuaLog.write("图片请求失败 host=\(url.host ?? "-") status=\(lastStatus) pathLen=\(url.path.count)")
        throw BuyGuaError.imageUnavailable
    }

    public func rawData(url: URL, headers: [String: String] = [:], tries: Int = 3) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        var merged = mediaHeaders()
        for (key, value) in headers { merged[key] = value }
        for (key, value) in merged { request.setValue(value, forHTTPHeaderField: key) }
        var lastStatus = 0
        for attempt in 0..<max(1, tries) {
            if Task.isCancelled { throw CancellationError() }
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                lastStatus = status
                if status == 200, !data.isEmpty { return data }
            } catch {
                if Task.isCancelled || (error as? CancellationError) != nil { throw error }
            }
            if attempt < tries - 1 { try? await Task.sleep(nanoseconds: 300_000_000) }
        }
        throw BuyGuaError.downloadFailed("HTTP \(lastStatus)")
    }
}

// MARK: - 点播解析器
/// 5.1 `PeachBuyGuaPlaybackResolver`：点播时现解析 m3u8，20 秒缓存与强制刷新。
public final class BuyGuaPlaybackResolver: @unchecked Sendable {
    private let service: BuyGuaService

    public init(service: BuyGuaService = .shared) {
        self.service = service
    }

    public func resolve(item: BuyGuaItem, videoID: String, forceFresh: Bool = false) async throws -> BuyGuaResolvedVideo {
        if forceFresh { service.clearPlaybackCache() }
        return try await service.resolveVideo(item: item, videoID: videoID)
    }

    public func cancel() {
        service.clearPlaybackCache()
    }

    public func clearCache() {
        service.clearPlaybackCache()
    }
}