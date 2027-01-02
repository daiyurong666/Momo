import Foundation
import MOMCloud
#if canImport(MOMGate)
import MOMGate
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct PeachHTTPResponse: Sendable {
    public let data: Data
    public let statusCode: Int
    public let headers: [String: String]
    public let finalURL: URL?
    public let text: String
    public let encoding: String
    public let retryCount: Int
    public let usedBrowserFallback: Bool
    public let cacheStatus: PeachHTTPCacheStatus

    public init(
        data: Data,
        statusCode: Int,
        headers: [String: String],
        finalURL: URL?,
        text: String? = nil,
        encoding: String? = nil,
        retryCount: Int = 0,
        usedBrowserFallback: Bool = false,
        cacheStatus: PeachHTTPCacheStatus = .miss
    ) {
        self.data = data
        self.statusCode = statusCode
        self.headers = headers
        self.finalURL = finalURL
        self.retryCount = retryCount
        self.usedBrowserFallback = usedBrowserFallback
        self.cacheStatus = cacheStatus
        if let text {
            self.text = text
            if let encoding {
                self.encoding = encoding
            } else {
                self.encoding = PeachHTTPTextDecoder.decode(
                    data: data,
                    contentType: PeachHTTPHeaders.value("Content-Type", in: headers)
                ).encoding
            }
        } else {
            let decoded = PeachHTTPTextDecoder.decode(
                data: data,
                contentType: PeachHTTPHeaders.value("Content-Type", in: headers)
            )
            self.text = decoded.text
            self.encoding = encoding ?? decoded.encoding
        }
    }

    public var contentType: String? {
        PeachHTTPHeaders.value("Content-Type", in: headers)
    }

    public var fromCache: Bool {
        cacheStatus != .miss
    }
}

public enum PeachHTTPRequestCacheMode: Sendable, Equatable {
    case automatic
    case reloadIgnoringCache
}

/// 刮削抓取客户端：内存/持久 Cookie、代理池轮询与失败冷却、robots.txt 与爬取延迟、
/// 每域名自适应限速、可重试状态识别、Retry-After 退避、HTTP 响应缓存与 304 重验证、
/// 字符集解码与响应体上限、桌面浏览器请求头画像，并保留 MOMGate 浏览器通道挑战回退。
public final class PeachHTTPClient {
    public static let shared = PeachHTTPClient()
    /// 任务局部开关：自动批量刮削设 false 跳过 MOMGate 浏览器回退；手动搜索默认 true 保留过门能力。
    @TaskLocal public static var allowBrowserFallback: Bool = true
    /// 任务局部开关：自动批量刮削开启后单源只请求一次、常规请求超时压到 8s；手动搜索保持原重试。
    @TaskLocal public static var fastBatchMode: Bool = false

    public static let desktopUA = PeachBrowserProfile.desktop.userAgent
    public static let mobileUA = PeachBrowserProfile.mobile.userAgent

    public typealias ProxySessionFactory = @Sendable (PeachProxyEndpoint) -> URLSession

    public struct Configuration: Sendable, Equatable {
        public var maxAttempts: Int
        public var maxResponseBytes: Int
        public var respectRobotsTxt: Bool
        public var robotsCacheTTL: TimeInterval
        public var robotsFailureCacheTTL: TimeInterval
        public var responseCacheEnabled: Bool
        public var responseCacheConfiguration: PeachResponseCacheConfiguration
        public var headerProfileEnabled: Bool

        public init(
            maxAttempts: Int = 3,
            maxResponseBytes: Int = PeachHTTPBodyPolicy.defaultMaxResponseBytes,
            respectRobotsTxt: Bool = false,
            robotsCacheTTL: TimeInterval = 3600,
            robotsFailureCacheTTL: TimeInterval = 300,
            responseCacheEnabled: Bool = true,
            responseCacheConfiguration: PeachResponseCacheConfiguration = PeachResponseCacheConfiguration(),
            headerProfileEnabled: Bool = true
        ) {
            self.maxAttempts = max(1, maxAttempts)
            self.maxResponseBytes = max(1, maxResponseBytes)
            self.respectRobotsTxt = respectRobotsTxt
            self.robotsCacheTTL = max(0.001, robotsCacheTTL)
            self.robotsFailureCacheTTL = max(0.001, robotsFailureCacheTTL)
            self.responseCacheEnabled = responseCacheEnabled
            self.responseCacheConfiguration = responseCacheConfiguration
            self.headerProfileEnabled = headerProfileEnabled
        }
    }

    private struct RobotsRecord {
        let policy: PeachRobotsTxt
        let expiresAt: TimeInterval
    }

    private struct RobotsTaskBox {
        let id: UUID
        let task: Task<RobotsRecord, Never>
    }

    private struct RobotsCheck {
        let allowed: Bool
        let crawlDelay: TimeInterval
    }

    private let session: URLSession
    private let jar: PeachHTTPCookieJar
    private let throttle: PeachDomainThrottle
    private let jarURL: URL?
    private let responseCache: PeachHTTPResponseCache?
    private let proxySessionFactory: ProxySessionFactory?
    private let crawlDelayGate = PeachCrawlDelayGate()

    private let stateLock = PeachLock()
    private var proxyPool: PeachProxyPool?
    private var proxySessions: [String: URLSession] = [:]
    private var robotsEnabled: Bool
    private var robotsRecords: [String: RobotsRecord] = [:]
    private var robotsTasks: [String: RobotsTaskBox] = [:]

    public let configuration: Configuration

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 35
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 8
        let sharedJar = PeachHTTPCookieJar.shared
        let path = PeachPaths.supportFile("http-cookies.json")
        var defaultConfiguration = Configuration()
        defaultConfiguration.responseCacheConfiguration.diskDirectory = PeachPaths.supportFile("http-cache")
        self.session = URLSession(configuration: config)
        self.jar = sharedJar
        self.throttle = PeachDomainThrottle.shared
        self.jarURL = path
        self.configuration = defaultConfiguration
        self.responseCache = PeachHTTPResponseCache(configuration: defaultConfiguration.responseCacheConfiguration)
        self.proxySessionFactory = nil
        self.proxyPool = PeachProxyPool.load(
            fileURL: PeachPaths.supportFile("http-proxies.json"),
            environment: ProcessInfo.processInfo.environment
        )
        self.robotsEnabled = defaultConfiguration.respectRobotsTxt
        sharedJar.load(from: path)
    }

    init(
        session: URLSession,
        jar: PeachHTTPCookieJar,
        throttle: PeachDomainThrottle,
        jarURL: URL? = nil,
        configuration: Configuration = Configuration(),
        proxyPool: PeachProxyPool? = nil,
        proxySessionFactory: ProxySessionFactory? = nil
    ) {
        self.session = session
        self.jar = jar
        self.throttle = throttle
        self.jarURL = jarURL
        self.configuration = configuration
        self.proxyPool = proxyPool
        self.proxySessionFactory = proxySessionFactory
        self.responseCache = configuration.responseCacheEnabled
            ? PeachHTTPResponseCache(configuration: configuration.responseCacheConfiguration)
            : nil
        self.robotsEnabled = configuration.respectRobotsTxt
        if let jarURL { jar.load(from: jarURL) }
    }

    private static func makeDirectSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 35
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 8
        return config
    }

    // MARK: - 运行时配置（代理池 / robots / 缓存 / 请求画像）

    public func configureProxyPool(_ pool: PeachProxyPool?) {
        stateLock.lock()
        proxyPool = pool
        proxySessions.removeAll()
        stateLock.unlock()
    }

    public func configureProxies(urlStrings: [String]) {
        configureProxyPool(PeachProxyPool(urlStrings: urlStrings))
    }

    public func proxyPoolSnapshot(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [PeachProxySnapshot] {
        currentProxyPool()?.snapshot(now: now) ?? []
    }

    public func setRespectRobotsTxt(_ enabled: Bool) {
        stateLock.lock()
        robotsEnabled = enabled
        stateLock.unlock()
    }

    public func isRespectingRobotsTxt() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return robotsEnabled
    }

    public func clearResponseCache() {
        responseCache?.clear()
    }

    public func responseCacheStats() -> PeachResponseCacheStats {
        if let responseCache { return responseCache.stats() }
        return PeachResponseCacheStats(hits: 0, misses: 0, revalidated: 0, stores: 0, evictions: 0, entries: 0, totalBytes: 0)
    }

    public func clearRobotsCache() {
        stateLock.lock()
        robotsRecords.removeAll()
        robotsTasks.removeAll()
        stateLock.unlock()
    }

    private func currentProxyPool() -> PeachProxyPool? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return proxyPool
    }

    private func session(for endpoint: PeachProxyEndpoint?) -> URLSession {
        guard let endpoint else { return session }
        stateLock.lock()
        if let cached = proxySessions[endpoint.key] {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()
        let created: URLSession
        if let proxySessionFactory {
            created = proxySessionFactory(endpoint)
        } else {
            created = PeachProxySessionBuilder.makeSession(endpoint: endpoint, baseConfiguration: Self.makeDirectSessionConfiguration())
        }
        stateLock.lock()
        if let existing = proxySessions[endpoint.key] {
            stateLock.unlock()
            return existing
        }
        proxySessions[endpoint.key] = created
        stateLock.unlock()
        return created
    }

    // MARK: - Fetch

    public func fetch(
        urlString: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 20,
        allowBrowserFallback: Bool = true,
        maxAttempts: Int? = nil,
        cacheMode: PeachHTTPRequestCacheMode = .automatic
    ) async throws -> PeachHTTPResponse {
        let methodUpper = method.uppercased()
        if MOMCloudFeatureFlags.isEnabled(.peach),
           methodUpper == "GET" || methodUpper == "HEAD",
           let targetURL = URL(string: urlString),
           !PeachAdHostFilter.isAdURL(targetURL) {
            let cloudKey = "peach:\((targetURL.host ?? "").lowercased())"
            if !MOMCloudCircuitBreaker.shouldSkip(cloudKey) {
                do {
                    let response = try await fetchViaCloud(
                        urlString: urlString,
                        headers: headers,
                        timeout: timeout,
                        cacheMode: cacheMode
                    )
                    MOMCloudCircuitBreaker.recordSuccess(cloudKey)
                    return response
                } catch let error as PeachError {
                    if error.isCancellation { throw error }
                    MOMCloudCircuitBreaker.recordFailure(cloudKey, cooldown: 120, threshold: 1)
                    PeachLog("云端抓取失败，回退本机通道 host=\(targetURL.host ?? "") reason=\(error.localizedDescription)")
                } catch is CancellationError {
                    throw PeachError.cancelled
                } catch {
                    MOMCloudCircuitBreaker.recordFailure(cloudKey, cooldown: 120, threshold: 1)
                    PeachLog("云端抓取失败，回退本机通道 host=\(targetURL.host ?? "") reason=\(error.localizedDescription)")
                }
            } else {
                PeachLog("云端抓取熔断中，直接走本机通道 host=\(targetURL.host ?? "")")
            }
        }
        return try await fetchInternal(
            urlString: urlString,
            method: method,
            headers: headers,
            body: body,
            timeout: timeout,
            allowBrowserFallback: allowBrowserFallback,
            maxAttempts: maxAttempts,
            cacheMode: cacheMode,
            bypassRobots: false,
            bypassCache: false
        )
    }

    private struct PeachCloudEnvelope: Decodable {
        let ok: Bool?
        let status: Int?
        let content_type: String?
        let final_url: String?
        let text: String?
        let used_browser: Bool?
        let cached: Bool?
    }

    /// 开启 MOM-Cloud 后，Peach 的 GET/HEAD 请求统一走云端 `/api/peach/fetch`：
    /// 由 Worker 直连、遇到 Cloudflare 挑战时自动走 Browser Rendering 过门并缓存结果。
    private func fetchViaCloud(
        urlString: String,
        headers: [String: String],
        timeout: TimeInterval,
        cacheMode: PeachHTTPRequestCacheMode
    ) async throws -> PeachHTTPResponse {
        if Task.isCancelled { throw PeachError.cancelled }
        let accept = PeachHTTPHeaders.value("Accept", in: headers)
            ?? "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8"
        let referer = PeachHTTPHeaders.value("Referer", in: headers) ?? ""
        var items: [URLQueryItem] = [
            URLQueryItem(name: "url", value: urlString),
            URLQueryItem(name: "accept", value: accept),
        ]
        if !referer.isEmpty { items.append(URLQueryItem(name: "referer", value: referer)) }
        if cacheMode == .reloadIgnoringCache { items.append(URLQueryItem(name: "fresh", value: "1")) }
        do {
            let envelope = try await MOMCloudClient.getJSON(
                PeachCloudEnvelope.self,
                path: "/api/peach/fetch",
                queryItems: items,
                timeout: min(max(timeout, 12), 24)
            )
            guard let status = envelope.status else {
                throw PeachError.message("MOM-Cloud 未返回上游状态码")
            }
            let text = envelope.text ?? ""
            let contentType = envelope.content_type ?? "text/html; charset=utf-8"
            let finalURLString = envelope.final_url ?? urlString
            let finalURL = URL(string: finalURLString) ?? URL(string: urlString)
            return PeachHTTPResponse(
                data: Data(text.utf8),
                statusCode: status,
                headers: ["Content-Type": contentType],
                finalURL: finalURL,
                text: text,
                encoding: "utf-8",
                retryCount: 0,
                usedBrowserFallback: envelope.used_browser == true,
                cacheStatus: envelope.cached == true ? .hit : .miss
            )
        } catch is CancellationError {
            throw PeachError.cancelled
        } catch let error as MOMCloudError {
            if error.code == "PEACH_BROWSER_BUSY" || error.status == 429 {
                throw PeachError.network(429, error.localizedDescription)
            }
            if error.code == "PEACH_BROWSER_NOT_CONFIGURED" {
                throw PeachError.network(503, error.localizedDescription)
            }
            throw PeachError.message("MOM-Cloud：\(error.localizedDescription)")
        } catch {
            throw PeachError.message("MOM-Cloud：\(error.localizedDescription)")
        }
    }

    private func fetchInternal(
        urlString: String,
        method: String,
        headers: [String: String],
        body: Data?,
        timeout: TimeInterval,
        allowBrowserFallback: Bool,
        maxAttempts: Int?,
        cacheMode: PeachHTTPRequestCacheMode,
        bypassRobots: Bool,
        bypassCache: Bool
    ) async throws -> PeachHTTPResponse {
        if Task.isCancelled { throw PeachError.cancelled }
        guard let url = URL(string: urlString) else { throw PeachError.message("无效地址：\(urlString)") }
        if PeachAdHostFilter.isAdURL(url) {
            PeachLog("已拦截广告/跳板域名 host=\(url.host ?? "")")
            throw PeachError.network(0, "已拦截广告/跳板域名")
        }
        let host = (url.host ?? "").lowercased()
        let methodUpper = method.uppercased()
        let isIdempotent = methodUpper == "GET" || methodUpper == "HEAD"
        let fastBatch = PeachHTTPClient.fastBatchMode
        let effectiveTimeout = (fastBatch && timeout <= 20) ? min(timeout, 8) : timeout
        let configuredAttempts = fastBatch ? 1 : (maxAttempts ?? configuration.maxAttempts)
        let attempts = isIdempotent ? max(1, min(configuredAttempts, 5)) : 1

        let requestUserAgent = PeachHTTPHeaders.value("User-Agent", in: headers)
            ?? (configuration.headerProfileEnabled ? PeachBrowserProfile.desktop.userAgent : Self.desktopUA)
        var robotsDelay: TimeInterval = 0
        if !bypassRobots && isRespectingRobotsTxt() {
            let check = await robotsCheck(for: url, timeout: min(max(effectiveTimeout, 4), 8), userAgent: requestUserAgent)
            if Task.isCancelled { throw PeachError.cancelled }
            guard check.allowed else {
                PeachLog("robots.txt 禁止抓取 host=\(host) path=\(url.path)")
                throw PeachError.network(403, "robots.txt 禁止抓取 host=\(host) path=\(url.path)")
            }
            robotsDelay = check.crawlDelay
        }

        let profile = PeachBrowserProfile.desktop
        let acceptForCache = PeachHTTPHeaders.value("Accept", in: headers) ?? profile.accept
        let cacheKey = PeachHTTPResponseCache.cacheKey(url: url, acceptHeader: acceptForCache)
        let cacheRequestEligible = methodUpper == "GET"
            && !bypassCache
            && responseCache != nil
            && cacheableRequestHeaders(headers: headers, url: url)
        var revalidationEntry: PeachCachedHTTPResponse?
        if cacheRequestEligible, cacheMode == .automatic, let cache = responseCache {
            switch cache.lookup(key: cacheKey) {
            case .fresh(let entry):
                return responseFromCached(entry, status: .hit)
            case .stale(let entry):
                if entry.hasValidator {
                    revalidationEntry = entry
                } else {
                    cache.remove(key: cacheKey)
                }
            case .miss:
                break
            }
        }

        for attempt in 0..<attempts {
            if Task.isCancelled { throw PeachError.cancelled }
            do {
                try await throttle.waitForSlot(host: host)
            } catch is CancellationError {
                throw PeachError.cancelled
            }
            if robotsDelay > 0, robotsDelay > throttle.delay(for: host) {
                try await crawlDelayGate.waitIfNeeded(host: host, delay: robotsDelay)
            }
            if Task.isCancelled { throw PeachError.cancelled }

            let activePool = currentProxyPool()
            let endpoint = activePool?.next(forDomain: host)
            let requestSession = session(for: endpoint)

            var effectiveHeaders = headers
            if let revalidationEntry {
                if PeachHTTPHeaders.value("If-None-Match", in: effectiveHeaders) == nil,
                   let etag = revalidationEntry.etag {
                    effectiveHeaders["If-None-Match"] = etag
                }
                if PeachHTTPHeaders.value("If-Modified-Since", in: effectiveHeaders) == nil,
                   let lastModified = revalidationEntry.lastModified {
                    effectiveHeaders["If-Modified-Since"] = lastModified
                }
            }
            let request = makeRequest(
                url: url,
                host: host,
                method: methodUpper,
                headers: effectiveHeaders,
                body: body,
                timeout: effectiveTimeout
            )
            let startedAt = ProcessInfo.processInfo.systemUptime
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await requestSession.data(for: request)
            } catch let error as URLError where error.code == .cancelled {
                throw PeachError.cancelled
            } catch is CancellationError {
                throw PeachError.cancelled
            } catch {
                if Task.isCancelled { throw PeachError.cancelled }
                if let endpoint { activePool?.recordFailure(endpoint) }
                let latency = max(0, ProcessInfo.processInfo.systemUptime - startedAt)
                _ = throttle.record(host: host, latency: latency, kind: .networkError)
                if isIdempotent && attempt + 1 < attempts {
                    PeachLog("刮削抓取网络失败，重试 host=\(host) attempt=\(attempt + 2)/\(attempts): \(error.localizedDescription)")
                    continue
                }
                throw PeachError.message("网络请求失败：\(error.localizedDescription)")
            }
            let latency = max(0, ProcessInfo.processInfo.systemUptime - startedAt)
            guard let http = response as? HTTPURLResponse else {
                if let endpoint { activePool?.recordFailure(endpoint) }
                _ = throttle.record(host: host, latency: latency, kind: .serverError)
                if isIdempotent && attempt + 1 < attempts {
                    PeachLog("刮削抓取响应格式异常，重试 host=\(host) attempt=\(attempt + 2)/\(attempts)")
                    continue
                }
                throw PeachError.message("响应格式异常")
            }

            var headerMap: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                let name = (key as? String) ?? "\(key)"
                headerMap[name] = "\(value)"
            }
            jar.absorb(response: http, host: host, url: url, requestURL: url)

            if http.statusCode == 304, let cached = revalidationEntry {
                let mergedHeaders = PeachHTTPResponseCache.merge304Headers(
                    cachedHeaders: cached.headers,
                    responseHeaders: headerMap
                )
                let refreshed: PeachCachedHTTPResponse
                if let cache = responseCache {
                    refreshed = cache.refreshAfter304(
                        key: cacheKey,
                        cached: cached,
                        mergedHeaders: mergedHeaders
                    )
                } else {
                    refreshed = cached
                }
                _ = throttle.record(host: host, latency: latency, kind: .success)
                if let endpoint { activePool?.recordSuccess(endpoint, latency: latency) }
                return responseFromCached(refreshed, status: .revalidated, retryCount: attempt)
            }

            if PeachHTTPBodyPolicy.declaredLengthExceedsLimit(headers: headerMap, maxBytes: configuration.maxResponseBytes)
                || PeachHTTPBodyPolicy.exceedsLimit(byteCount: data.count, maxBytes: configuration.maxResponseBytes) {
                _ = throttle.record(host: host, latency: latency, kind: .clientError)
                PeachLog("刮削抓取响应体超过上限 host=\(host) bytes=\(data.count) limit=\(configuration.maxResponseBytes)")
                throw PeachError.network(413, "响应体超过上限 host=\(host) bytes=\(data.count) limit=\(configuration.maxResponseBytes)")
            }

            let contentType = PeachHTTPHeaders.value("Content-Type", in: headerMap)
            let decoded = PeachHTTPTextDecoder.decode(data: data, contentType: contentType)
            let bodyText = decoded.text
            let bodyLooksLikeChallenge = MOMCloudflareDetector.looksLikeChallenge(
                status: http.statusCode,
                headers: headerMap,
                body: bodyText
            )
            let bodyLooksLikeWAF = !bodyLooksLikeChallenge && MOMCloudflareDetector.looksLikeWAFBlock(
                status: http.statusCode,
                headers: headerMap,
                body: bodyText
            )
            let decision = PeachHTTPClassifier.classify(
                status: http.statusCode,
                headers: headerMap,
                bodyLooksLikeChallenge: bodyLooksLikeChallenge,
                bodyLooksLikeWAF: bodyLooksLikeWAF
            )

            if decision.kind == .challenge {
                // 自动批量刮削由任务局部开关关闭 MOMGate 浏览器回退：挑战页直接按 403 进入源冷却，
                // 避免一个验证码源把整条刮削队列拖到 15–60 秒；手动搜索仍允许回退过门。
                let browserFallbackAllowed = allowBrowserFallback && PeachHTTPClient.allowBrowserFallback
                if browserFallbackAllowed {
                    PeachLog("刮削抓取遇到挑战页，回退 MOMGate 浏览器通道 host=\(host) status=\(http.statusCode)")
                    let document: MOMBrowserDocument
                    do {
                        document = try await MOMCloudflareBypass.shared.loadFreshDocument(
                            url: url,
                            timeout: min(max(effectiveTimeout, 8), 15)
                        )
                    } catch is CancellationError {
                        throw PeachError.cancelled
                    } catch let error as URLError where error.code == .cancelled {
                        throw PeachError.cancelled
                    } catch let error as MOMGateError {
                        if Task.isCancelled { throw PeachError.cancelled }
                        // 过门失败/挑战/重任务暂停统一归为需要验证（403），不再伪装成用户取消。
                        throw PeachError.network(403, error.localizedDescription)
                    } catch {
                        if Task.isCancelled { throw PeachError.cancelled }
                        throw PeachError.network(403, error.localizedDescription)
                    }
                    let htmlData = Data(document.html.utf8)
                    if PeachHTTPBodyPolicy.exceedsLimit(byteCount: htmlData.count, maxBytes: configuration.maxResponseBytes) {
                        throw PeachError.network(413, "浏览器通道响应体超过上限 host=\(host) bytes=\(htmlData.count)")
                    }
                    _ = throttle.record(host: host, latency: latency, kind: .success)
                    if let endpoint { activePool?.recordSuccess(endpoint, latency: latency) }
                    return PeachHTTPResponse(
                        data: htmlData,
                        statusCode: document.statusCode == 0 ? 200 : document.statusCode,
                        headers: ["Content-Type": "text/html; charset=utf-8"],
                        finalURL: document.finalURL ?? url,
                        text: document.html,
                        encoding: "utf-8",
                        retryCount: attempt,
                        usedBrowserFallback: true
                    )
                }
                if allowBrowserFallback && !PeachHTTPClient.allowBrowserFallback {
                    PeachLog("刮削抓取遇到挑战页，自动批量跳过 MOMGate 浏览器回退 host=\(host) status=\(http.statusCode)")
                }
                _ = throttle.record(
                    host: host,
                    latency: latency,
                    kind: .challenge,
                    retryAfter: decision.retryAfter
                )
                if http.statusCode >= 200 && http.statusCode < 300 {
                    if let endpoint { activePool?.recordSuccess(endpoint, latency: latency) }
                    return makeResponse(
                        data: data,
                        statusCode: http.statusCode,
                        headerMap: headerMap,
                        finalURL: http.url ?? url,
                        decoded: decoded,
                        contentType: contentType,
                        retryCount: attempt
                    )
                }
                if let endpoint { activePool?.recordFailure(endpoint) }
                throw PeachError.network(http.statusCode, "请求失败 host=\(host)")
            }

            if decision.kind == .success {
                _ = throttle.record(host: host, latency: latency, kind: .success)
                if let endpoint { activePool?.recordSuccess(endpoint, latency: latency) }
                let result = makeResponse(
                    data: data,
                    statusCode: http.statusCode,
                    headerMap: headerMap,
                    finalURL: http.url ?? url,
                    decoded: decoded,
                    contentType: contentType,
                    retryCount: attempt
                )
                if cacheRequestEligible, let cache = responseCache {
                    cache.store(
                        key: cacheKey,
                        statusCode: result.statusCode,
                        headers: result.headers,
                        data: result.data,
                        finalURL: result.finalURL,
                        text: result.text,
                        encoding: result.encoding
                    )
                }
                return result
            }

            if decision.kind == .rateLimited || decision.kind == .serverError || decision.kind == .blocked {
                if let endpoint { activePool?.recordFailure(endpoint) }
            }
            _ = throttle.record(
                host: host,
                latency: latency,
                kind: decision.kind,
                retryAfter: decision.retryAfter
            )
            if decision.retryable && isIdempotent && attempt + 1 < attempts {
                PeachLog("刮削抓取重试 host=\(host) status=\(http.statusCode) kind=\(decision.kind.rawValue) attempt=\(attempt + 2)/\(attempts)")
                continue
            }
            throw PeachError.network(http.statusCode, "请求失败 host=\(host)")
        }
        throw PeachError.message("网络请求失败：重试次数已用尽 host=\(host)")
    }

    // MARK: - Robots.txt 缓存与拉取

    private func robotsCheck(for url: URL, timeout: TimeInterval, userAgent: String = "*") async -> RobotsCheck {
        let origin = originKey(for: url)
        let record = await robotsRecord(for: url, origin: origin, timeout: timeout)
        let allowed = record.policy.allows(url, userAgent: userAgent)
        let delay = record.policy.effectiveCrawlDelay(userAgent: userAgent)
        return RobotsCheck(allowed: allowed, crawlDelay: delay)
    }

    private func robotsRecord(for url: URL, origin: String, timeout: TimeInterval) async -> RobotsRecord {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        if let existing = robotsRecords[origin], existing.expiresAt > now {
            stateLock.unlock()
            return existing
        }
        if let running = robotsTasks[origin] {
            stateLock.unlock()
            return await running.task.value
        }
        let taskID = UUID()
        let task = Task { [weak self] () -> RobotsRecord in
            guard let self else {
                return RobotsRecord(policy: .disallowAll, expiresAt: ProcessInfo.processInfo.systemUptime + 300)
            }
            return await self.loadRobotsRecord(for: url, timeout: timeout)
        }
        robotsTasks[origin] = RobotsTaskBox(id: taskID, task: task)
        stateLock.unlock()

        let record = await task.value
        stateLock.lock()
        if robotsTasks[origin]?.id == taskID {
            robotsTasks.removeValue(forKey: origin)
        }
        robotsRecords[origin] = record
        stateLock.unlock()
        return record
    }

    private func loadRobotsRecord(for url: URL, timeout: TimeInterval) async -> RobotsRecord {
        guard let robotsURL = robotsURL(for: url) else {
            return RobotsRecord(policy: .disallowAll, expiresAt: ProcessInfo.processInfo.systemUptime + configuration.robotsFailureCacheTTL)
        }
        let now = ProcessInfo.processInfo.systemUptime
        do {
            let response = try await fetchInternal(
                urlString: robotsURL.absoluteString,
                method: "GET",
                headers: [:],
                body: nil,
                timeout: timeout,
                allowBrowserFallback: false,
                maxAttempts: 1,
                cacheMode: .reloadIgnoringCache,
                bypassRobots: true,
                bypassCache: true
            )
            if response.statusCode == 200 {
                return RobotsRecord(
                    policy: PeachRobotsTxt.parse(response.text),
                    expiresAt: now + configuration.robotsCacheTTL
                )
            }
            if response.statusCode >= 400 && response.statusCode < 500 {
                return RobotsRecord(
                    policy: .allowAll,
                    expiresAt: now + configuration.robotsCacheTTL
                )
            }
            PeachLog("robots.txt 拉取异常 host=\(url.host ?? "") status=\(response.statusCode)，按全禁止处理")
            return RobotsRecord(
                policy: .disallowAll,
                expiresAt: now + configuration.robotsFailureCacheTTL
            )
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                return RobotsRecord(policy: .disallowAll, expiresAt: ProcessInfo.processInfo.systemUptime)
            }
            if case PeachError.network(let status, _) = error, status >= 400, status < 500 {
                return RobotsRecord(
                    policy: .allowAll,
                    expiresAt: now + configuration.robotsCacheTTL
                )
            }
            PeachLog("robots.txt 拉取失败 host=\(url.host ?? "")，按全禁止处理")
            return RobotsRecord(
                policy: .disallowAll,
                expiresAt: now + configuration.robotsFailureCacheTTL
            )
        }
    }

    private func robotsURL(for url: URL) -> URL? {
        var components = URLComponents()
        components.scheme = url.scheme ?? "https"
        components.host = url.host
        components.port = url.port
        components.path = "/robots.txt"
        return components.url
    }

    private func originKey(for url: URL) -> String {
        let scheme = (url.scheme ?? "https").lowercased()
        let host = (url.host ?? "").lowercased()
        if let port = url.port { return "\(scheme)://\(host):\(port)" }
        return "\(scheme)://\(host)"
    }

    // MARK: - 缓存辅助

    private func cacheableRequestHeaders(headers: [String: String], url: URL) -> Bool {
        if PeachHTTPHeaders.value("Authorization", in: headers) != nil { return false }
        if PeachHTTPHeaders.value("Cookie", in: headers) != nil { return false }
        if let cacheControl = PeachHTTPHeaders.value("Cache-Control", in: headers)?.lowercased(), cacheControl.contains("no-store") {
            return false
        }
        if !jar.cookieHeader(for: url).isEmpty { return false }
        return true
    }

    private func responseFromCached(
        _ entry: PeachCachedHTTPResponse,
        status: PeachHTTPCacheStatus,
        retryCount: Int = 0
    ) -> PeachHTTPResponse {
        PeachHTTPResponse(
            data: entry.data,
            statusCode: entry.statusCode,
            headers: entry.headers,
            finalURL: entry.finalURL,
            text: entry.text,
            encoding: entry.encoding,
            retryCount: retryCount,
            usedBrowserFallback: false,
            cacheStatus: status
        )
    }

    // MARK: - 请求构建 / 响应构建

    private func makeRequest(
        url: URL,
        host: String,
        method: String,
        headers: [String: String],
        body: Data?,
        timeout: TimeInterval
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if configuration.headerProfileEnabled {
            let profileHeaders = PeachBrowserProfile.desktop.headers(method: method, explicitHeaders: headers)
            for (key, value) in profileHeaders {
                request.setValue(value, forHTTPHeaderField: key)
            }
        } else {
            request.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")
            request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,application/json;q=0.8,*/*;q=0.7", forHTTPHeaderField: "Accept")
            request.setValue("zh-CN,zh;q=0.9,en;q=0.8,ja;q=0.7", forHTTPHeaderField: "Accept-Language")
        }
        if method != "GET" && method != "HEAD" {
            request.setValue("https://\(url.host ?? "")/", forHTTPHeaderField: "Origin")
        }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if request.value(forHTTPHeaderField: "Cookie") == nil {
            let cookie = jar.cookieHeader(for: url)
            if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        }
        request.httpBody = body
        return request
    }

    private func makeResponse(
        data: Data,
        statusCode: Int,
        headerMap: [String: String],
        finalURL: URL,
        decoded: PeachDecodedText,
        contentType: String?,
        retryCount: Int
    ) -> PeachHTTPResponse {
        var responseData = data
        var responseHeaders = headerMap
        let htmlLike = (contentType?.lowercased().contains("html") ?? false)
            || (contentType == nil && PeachHTTPTextDecoder.looksLikeHTML(data: data))
        if decoded.encoding != "utf-8" && htmlLike {
            responseData = Data(decoded.text.utf8)
            let baseType = contentType?.split(separator: ";").first.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let finalType = (baseType?.isEmpty == false ? baseType! : "text/html") + "; charset=utf-8"
            PeachHTTPHeaders.setting("Content-Type", value: finalType, in: &responseHeaders)
        }
        return PeachHTTPResponse(
            data: responseData,
            statusCode: statusCode,
            headers: responseHeaders,
            finalURL: finalURL,
            text: decoded.text,
            encoding: decoded.encoding,
            retryCount: retryCount
        )
    }

    public func fetchText(
        urlString: String,
        headers: [String: String] = [:],
        timeout: TimeInterval = 20,
        allowBrowserFallback: Bool = true,
        cacheMode: PeachHTTPRequestCacheMode = .automatic
    ) async throws -> String {
        try await fetch(
            urlString: urlString,
            headers: headers,
            timeout: timeout,
            allowBrowserFallback: allowBrowserFallback,
            cacheMode: cacheMode
        ).text
    }

    public func fetchJSON(
        urlString: String,
        headers: [String: String] = [:],
        timeout: TimeInterval = 20,
        allowBrowserFallback: Bool = true,
        cacheMode: PeachHTTPRequestCacheMode = .automatic
    ) async throws -> Any {
        let response = try await fetch(
            urlString: urlString,
            headers: headers,
            timeout: timeout,
            allowBrowserFallback: allowBrowserFallback,
            cacheMode: cacheMode
        )
        guard let object = try? JSONSerialization.jsonObject(with: response.data) else {
            throw PeachError.message("JSON 解析失败：\(URL(string: urlString)?.host ?? urlString)")
        }
        return object
    }

    public func setCookie(host: String, name: String, value: String) {
        jar.set(host: host, name: name, value: value)
    }

    public func cookieHeader(host: String) -> String {
        jar.cookieHeader(for: host)
    }

    public func persistCookies() {
        guard let jarURL else { return }
        jar.save(to: jarURL)
    }
}

// MARK: - 完整 Cookie 模型与 Jar（兼容旧 http-cookies.json）

public struct PeachStoredCookie: Codable, Equatable, Sendable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expiresAt: Date?
    public var secure: Bool
    public var httpOnly: Bool
    public var hostOnly: Bool

    public init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expiresAt: Date? = nil,
        secure: Bool = false,
        httpOnly: Bool = false,
        hostOnly: Bool = true
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresAt = expiresAt
        self.secure = secure
        self.httpOnly = httpOnly
        self.hostOnly = hostOnly
    }
}

public final class PeachHTTPCookieJar: @unchecked Sendable {
    public static let shared = PeachHTTPCookieJar()
    public let maxCookies: Int

    private let lock = PeachLock()
    private var cookies: [PeachStoredCookie] = []
    private var loaded = false

    public init(maxCookies: Int = 300) {
        self.maxCookies = max(1, maxCookies)
    }

    private func normalizeHost(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }

    private func normalizeDomain(_ domain: String) -> String {
        var value = normalizeHost(domain)
        while value.hasPrefix(".") { value.removeFirst() }
        return value
    }

    private func normalizePath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/" }
        return trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
    }

    public func load(from url: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return }
        if let decoded = try? JSONDecoder().decode([PeachStoredCookie].self, from: data) {
            cookies = decoded
        } else if let legacy = try? JSONSerialization.jsonObject(with: data) as? [String: [String: String]] {
            var migrated: [PeachStoredCookie] = []
            for (host, values) in legacy {
                let domain = normalizeHost(host)
                for (name, value) in values where !name.isEmpty {
                    migrated.append(PeachStoredCookie(
                        name: name,
                        value: value,
                        domain: domain,
                        path: "/",
                        expiresAt: nil,
                        secure: false,
                        httpOnly: false,
                        hostOnly: true
                    ))
                }
            }
            cookies = migrated
        } else {
            return
        }
        pruneExpiredLocked(now: Date())
        trimLocked()
    }

    public func save(to url: URL) {
        lock.lock()
        let snapshot = cookies
        lock.unlock()
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    public func set(host: String, name: String, value: String) {
        let domain = normalizeHost(host)
        guard !domain.isEmpty, !name.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let cookie = PeachStoredCookie(
            name: name,
            value: value,
            domain: domain,
            path: "/",
            expiresAt: nil,
            secure: false,
            httpOnly: false,
            hostOnly: true
        )
        upsertLocked(cookie, now: Date())
    }

    public func set(_ cookie: PeachStoredCookie) {
        let name = cookie.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var normalized = cookie
        normalized.name = name
        normalized.domain = normalizeDomain(cookie.domain)
        guard !normalized.domain.isEmpty else { return }
        normalized.path = normalizePath(cookie.path)
        lock.lock()
        defer { lock.unlock() }
        upsertLocked(normalized, now: Date())
    }

    public func cookieHeader(for host: String) -> String {
        cookieHeader(host: host, path: "/", secure: nil)
    }

    public func cookieHeader(for url: URL) -> String {
        let host = url.host ?? ""
        let path = url.path.isEmpty ? "/" : url.path
        let secure: Bool? = url.scheme?.lowercased() == "https" ? true : url.scheme?.lowercased() == "http" ? false : nil
        return cookieHeader(host: host, path: path, secure: secure)
    }

    private func cookieHeader(host: String, path: String, secure: Bool?) -> String {
        let hostKey = normalizeHost(host)
        let requestPath = path.isEmpty ? "/" : path
        let now = Date()
        lock.lock()
        pruneExpiredLocked(now: now)
        let selected = cookies.filter { cookie in
            guard domainMatches(cookie: cookie, host: hostKey) else { return false }
            if let secure, cookie.secure && !secure { return false }
            return pathMatches(cookiePath: cookie.path, requestPath: requestPath)
        }
        lock.unlock()
        let sorted = selected.sorted { lhs, rhs in
            if lhs.path.count != rhs.path.count { return lhs.path.count > rhs.path.count }
            if lhs.domain.count != rhs.domain.count { return lhs.domain.count > rhs.domain.count }
            return lhs.name < rhs.name
        }
        return sorted.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    public func absorb(response: HTTPURLResponse, host: String, url: URL, requestURL: URL) {
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            let name = (key as? String) ?? "\(key)"
            if let list = value as? [String] {
                headers[name] = list.joined(separator: ", ")
            } else {
                headers[name] = "\(value)"
            }
        }
        let now = Date()
        let parsed = PeachSetCookieParser.parse(headers: headers, requestURL: requestURL, now: now)
        guard !parsed.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        for cookie in parsed where !cookie.name.isEmpty {
            let stored = PeachStoredCookie(
                name: cookie.name,
                value: cookie.value,
                domain: cookie.domain,
                path: normalizePath(cookie.path),
                expiresAt: cookie.expiresAt,
                secure: cookie.secure,
                httpOnly: cookie.httpOnly,
                hostOnly: cookie.hostOnly
            )
            if cookie.isDeletion {
                removeLocked(name: stored.name, domain: stored.domain, path: stored.path)
            } else {
                upsertLocked(stored, now: now)
            }
        }
    }

    public func allCookies() -> [PeachStoredCookie] {
        lock.lock()
        pruneExpiredLocked(now: Date())
        let copy = cookies
        lock.unlock()
        return copy.sorted {
            if $0.domain != $1.domain { return $0.domain < $1.domain }
            if $0.path != $1.path { return $0.path < $1.path }
            return $0.name < $1.name
        }
    }

    public func clear() {
        lock.lock()
        cookies.removeAll()
        lock.unlock()
    }

    private func upsertLocked(_ cookie: PeachStoredCookie, now: Date) {
        pruneExpiredLocked(now: now)
        cookies.removeAll {
            $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path
        }
        cookies.append(cookie)
        trimLocked()
    }

    private func removeLocked(name: String, domain: String, path: String) {
        cookies.removeAll { $0.name == name && $0.domain == domain && $0.path == path }
    }

    private func pruneExpiredLocked(now: Date) {
        cookies.removeAll { cookie in
            if let expiry = cookie.expiresAt { return expiry <= now }
            return false
        }
    }

    private func trimLocked() {
        if cookies.count > maxCookies {
            cookies.removeFirst(cookies.count - maxCookies)
        }
    }

    private func domainMatches(cookie: PeachStoredCookie, host: String) -> Bool {
        let domain = normalizeDomain(cookie.domain)
        guard !domain.isEmpty, !host.isEmpty else { return false }
        if cookie.hostOnly { return host == domain }
        return host == domain || host.hasSuffix("." + domain)
    }

    private func pathMatches(cookiePath: String, requestPath: String) -> Bool {
        let path = normalizePath(cookiePath)
        let request = requestPath.isEmpty ? "/" : requestPath
        if path == "/" { return true }
        if request == path { return true }
        guard request.hasPrefix(path) else { return false }
        if path.hasSuffix("/") { return true }
        let index = request.index(request.startIndex, offsetBy: path.count)
        return index < request.endIndex && request[index] == "/"
    }
}