import Foundation
import MOMCloud
import MOMSecurity

// MARK: - 广场凭据

public enum HubCredentials {
    private static let storageKey = "mom.subscription.hubKey"

    /// 首次启动从 Info.plist 读取随包配置；用户也可以在广场页覆盖。
    public static var accessKey: String {
        get {
            if let saved = UserDefaults.standard.string(forKey: storageKey), !saved.isEmpty {
                return saved
            }
            return bundledKey
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: storageKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: storageKey)
            }
        }
    }

    public static var bundledKey: String {
        MOMSecureConfig.hubAccessKey()
    }

    /// 是否正在使用用户自定义密钥（否则使用随包内置密钥）。
    public static var hasCustomKey: Bool {
        let saved = UserDefaults.standard.string(forKey: storageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !saved.isEmpty
    }

    /// 按优先级返回可用密钥：显式传入 / 当前生效密钥在前，内置密钥兜底（去重）。
    public static func candidateKeys(preferring explicit: String? = nil) -> [String] {
        let first = (explicit ?? accessKey).trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [String] = []
        if !first.isEmpty { result.append(first) }
        let bundled = bundledKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !bundled.isEmpty, !result.contains(bundled) { result.append(bundled) }
        return result
    }
}

extension HubCatalogClient {
    /// 清空当前登录会话缓存（Cookie / authorID），用于“重新登录”按键后强制走新密钥登录。
    public func clearSession() {
        invalidateSession()
    }
}

// MARK: - 广场客户端

/// 源广场真实接口（2026-12 实测）：
/// - 登录：`POST /api/authors/login`，body `{"key":"hgak_..."}`，返回 `author.id` 并下发 `hgplaza_author` Cookie。
/// - 目录：`GET /api/catalog`，返回 `items`。目录可匿名读取，但下载必须登录。
/// - 下载：`POST /api/download-link`，body `{path, account, importHit}`，返回带 `ticket` 的同源 URL。
/// - 包：`GET /s/<slug>.json?ticket=...`，返回 HGhubX `schemaVersion: 1` 订阅包。
public actor HubCatalogClient {
    public static let shared = HubCatalogClient()

    private let baseURL: URL
    private let session: URLSession
    private let decoder = JSONDecoder()

    private var cookieHeader: String?
    private var authorID: String?
    private var loggedInKey: String?
    private var cachedUnlockCost: Int = 10

    public init(baseURL: URL = URL(string: MOMSecureConfig.hubBaseURL()) ?? URL(string: "https://localhost")!) {
        self.baseURL = baseURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = false
        self.session = URLSession(configuration: configuration, delegate: MOMTrustedSessionDelegate.shared, delegateQueue: nil)
    }

    // MARK: 列表

    public func fetchSources(key: String = HubCredentials.accessKey) async throws -> [HubSource] {
        let requested = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = HubCredentials.candidateKeys(preferring: requested)
        let keys = candidates.isEmpty ? [""] : candidates
        let cloudKey = "hub:catalog"
        var lastError: Error?
        var sawUnauthorized = false

        if MOMCloudFeatureFlags.isEnabled(.hub), !MOMCloudCircuitBreaker.shouldSkip(cloudKey) {
            for candidate in keys where !candidate.isEmpty {
                do {
                    let sources = try await fetchSourcesFromCloud(key: candidate)
                    MOMCloudCircuitBreaker.recordSuccess(cloudKey)
                    acceptFallbackIfNeeded(candidate: candidate, requested: requested)
                    return sources
                } catch is CancellationError {
                    throw CancellationError()
                } catch SubscriptionError.hubUnauthorized {
                    // 自定义密钥过期时继续尝试内置密钥，不再一次失败就阻断整个广场。
                    sawUnauthorized = true
                    lastError = SubscriptionError.hubUnauthorized
                    invalidateSession()
                    continue
                } catch {
                    lastError = error
                    MOMCloudCircuitBreaker.recordFailure(cloudKey, cooldown: 120, threshold: 1)
                    // 云端源广场不可用时回退本机直连。
                    break
                }
            }
        }

        for candidate in keys {
            do {
                let sources = try await fetchSourcesDirect(key: candidate)
                acceptFallbackIfNeeded(candidate: candidate, requested: requested)
                return sources
            } catch is CancellationError {
                throw CancellationError()
            } catch SubscriptionError.hubUnauthorized {
                sawUnauthorized = true
                lastError = SubscriptionError.hubUnauthorized
                invalidateSession()
                continue
            } catch {
                lastError = error
                continue
            }
        }

        if sawUnauthorized { throw SubscriptionError.hubUnauthorized }
        if let lastError { throw lastError }
        throw SubscriptionError.hubUnauthorized
    }

    /// 自定义密钥失效、内置密钥成功时清掉失效覆盖，避免之后每次都先撞一次失效密钥。
    private func acceptFallbackIfNeeded(candidate: String, requested: String) {
        let bundled = HubCredentials.bundledKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !requested.isEmpty, candidate == bundled, requested != bundled, HubCredentials.hasCustomKey {
            HubCredentials.accessKey = ""
        }
    }

    private func fetchSourcesDirect(key: String) async throws -> [HubSource] {
        if !key.isEmpty {
            do {
                try await ensureLogin(key: key)
            } catch SubscriptionError.hubUnauthorized {
                // 目录接口本身允许匿名读取：密钥失效不应阻断浏览，清会话后匿名重试。
                invalidateSession()
            }
        }

        var (data, response) = try await perform(path: "/api/catalog", method: "GET", body: nil, authenticated: cookieHeader != nil)
        guard let http = response as? HTTPURLResponse else {
            throw SubscriptionError.invalidResponse
        }
        if http.statusCode == 401 || (http.statusCode == 403 && cookieHeader != nil) {
            invalidateSession()
            (data, response) = try await perform(path: "/api/catalog", method: "GET", body: nil, authenticated: false)
            guard let retryHTTP = response as? HTTPURLResponse else {
                throw SubscriptionError.invalidResponse
            }
            if retryHTTP.statusCode == 401 || retryHTTP.statusCode == 403 {
                if Self.looksRegionBlocked(data) { throw SubscriptionError.regionBlocked }
                throw SubscriptionError.hubUnauthorized
            }
            guard (200...299).contains(retryHTTP.statusCode) else {
                throw SubscriptionError.hubUnavailable("目录接口 HTTP \(retryHTTP.statusCode)")
            }
            let sources = try parseSources(data)
            guard !sources.isEmpty else { throw SubscriptionError.hubUnavailable("目录接口返回空列表") }
            return sources
        }
        if http.statusCode == 403 {
            if Self.looksRegionBlocked(data) { throw SubscriptionError.regionBlocked }
            throw SubscriptionError.hubUnavailable("目录接口 HTTP 403")
        }
        guard (200...299).contains(http.statusCode) else {
            throw SubscriptionError.hubUnavailable("目录接口 HTTP \(http.statusCode)")
        }

        let sources = try parseSources(data)
        guard !sources.isEmpty else {
            throw SubscriptionError.hubUnavailable("目录接口返回空列表")
        }
        return sources
    }

    // MARK: MOM-Cloud 目录 / 订阅包 / 搜索

    private func mapCloudError(_ error: Error) -> Error {
        if let cloud = error as? MOMCloudError {
            switch cloud.code {
            case "HUB_UNAUTHORIZED", "MISSING_HUB_KEY":
                return SubscriptionError.hubUnauthorized
            case "HUB_CATALOG_FAILED", "HUB_PACKAGE_FAILED":
                return SubscriptionError.hubUnavailable(cloud.localizedDescription)
            default:
                break
            }
        }
        if let urlError = error as? URLError, urlError.code == .cancelled { return CancellationError() }
        return SubscriptionError.network("MOM-Cloud：\(error.localizedDescription)")
    }

    private func fetchSourcesFromCloud(key: String) async throws -> [HubSource] {
        do {
            let data = try await MOMCloudClient.getData(
                path: "/api/hub/catalog",
                timeout: 35,
                headers: ["X-MOM-Hub-Key": key]
            )
            let sources = try parseSources(data)
            guard !sources.isEmpty else {
                throw SubscriptionError.hubUnavailable("云端目录接口返回空列表")
            }
            return sources
        } catch let error as SubscriptionError {
            throw error
        } catch {
            throw mapCloudError(error)
        }
    }

    private func downloadPackageFromCloud(slug: String, key: String) async throws -> Data {
        do {
            let data = try await MOMCloudClient.getData(
                path: "/api/hub/package",
                queryItems: [URLQueryItem(name: "slug", value: slug)],
                timeout: 60,
                headers: ["X-MOM-Hub-Key": key]
            )
            guard (try? JSONSerialization.jsonObject(with: data)) != nil else {
                throw SubscriptionError.notJSON
            }
            return data
        } catch let error as SubscriptionError {
            throw error
        } catch {
            throw mapCloudError(error)
        }
    }

    /// 源广场目录搜索：开启云端时由 `/api/hub/search` 过滤并返回；关闭或密钥失效时回退本机目录过滤。
    public func searchSources(query: String, key: String = HubCredentials.accessKey) async throws -> [HubSource] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let requested = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let keys = HubCredentials.candidateKeys(preferring: requested)
        if MOMCloudFeatureFlags.isEnabled(.hub), !MOMCloudCircuitBreaker.shouldSkip("hub:catalog") {
            for candidate in keys where !candidate.isEmpty {
                do {
                    let data = try await MOMCloudClient.getData(
                        path: "/api/hub/search",
                        queryItems: [URLQueryItem(name: "q", value: trimmed)],
                        timeout: 35,
                        headers: ["X-MOM-Hub-Key": candidate]
                    )
                    let parsed = try parseSources(data)
                    MOMCloudCircuitBreaker.recordSuccess("hub:catalog")
                    acceptFallbackIfNeeded(candidate: candidate, requested: requested)
                    return parsed
                } catch is CancellationError {
                    throw CancellationError()
                } catch SubscriptionError.hubUnauthorized {
                    invalidateSession()
                    continue
                } catch {
                    MOMCloudCircuitBreaker.recordFailure("hub:catalog", cooldown: 120, threshold: 1)
                    break
                }
            }
        }
        let all = try await fetchSources(key: requested)
        return filterSources(all, query: trimmed)
    }

    private func filterSources(_ all: [HubSource], query: String) -> [HubSource] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return all }
        let lower = trimmed.lowercased()
        return all.filter { source in
            source.name.lowercased().contains(lower)
                || source.summary.lowercased().contains(lower)
                || source.id.lowercased().contains(lower)
                || source.tags.contains { $0.lowercased().contains(lower) }
        }
    }

    // MARK: 下载订阅包

    public func downloadPackage(for source: HubSource) async throws -> Data {
        let requested = HubCredentials.accessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let keys = HubCredentials.candidateKeys(preferring: requested)
        let slug = source.id
        guard !slug.isEmpty else { throw SubscriptionError.invalidResponse }
        guard !keys.isEmpty else { throw SubscriptionError.hubUnauthorized }

        let cloudKey = "hub:package"
        if MOMCloudFeatureFlags.isEnabled(.hub), !MOMCloudCircuitBreaker.shouldSkip(cloudKey) {
            for candidate in keys {
                do {
                    let data = try await downloadPackageFromCloud(slug: slug, key: candidate)
                    MOMCloudCircuitBreaker.recordSuccess(cloudKey)
                    acceptFallbackIfNeeded(candidate: candidate, requested: requested)
                    return data
                } catch is CancellationError {
                    throw CancellationError()
                } catch SubscriptionError.hubUnauthorized {
                    continue
                } catch {
                    MOMCloudCircuitBreaker.recordFailure(cloudKey, cooldown: 120, threshold: 1)
                    break
                }
            }
        }

        var key = keys[0]
        var sawUnauthorized = false
        for candidate in keys {
            do {
                try await ensureLogin(key: candidate)
                key = candidate
                acceptFallbackIfNeeded(candidate: candidate, requested: requested)
                break
            } catch SubscriptionError.hubUnauthorized {
                sawUnauthorized = true
                invalidateSession()
                continue
            }
        }
        guard authorID != nil else { throw SubscriptionError.hubUnauthorized }

        let path = "/s/\(slug).json"

        var ticket = try await requestTicket(path: path)
        if ticket == nil {
            // 服务端在会话切换后会返回 409；重新登录一次再取。
            invalidateSession()
            try await ensureLogin(key: key, force: true)
            ticket = try await requestTicket(path: path)
        }
        guard let ticket else {
            if sawUnauthorized { throw SubscriptionError.hubUnauthorized }
            throw SubscriptionError.hubUnavailable("未能取得订阅包下载票据")
        }

        var request = URLRequest(url: ticket)
        request.httpMethod = "GET"
        request.timeoutInterval = 45
        request.setValue("MOM/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, */*", forHTTPHeaderField: "Accept")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        if let cookieHeader {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SubscriptionError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw SubscriptionError.hubUnauthorized
            }
            throw SubscriptionError.network("订阅包下载失败（HTTP \(http.statusCode)）")
        }
        guard (try? JSONSerialization.jsonObject(with: data)) != nil else {
            throw SubscriptionError.notJSON
        }
        return data
    }

    // MARK: 登录

    private func ensureLogin(key: String, force: Bool = false) async throws {
        if !force, authorID != nil, loggedInKey == key, cookieHeader != nil {
            return
        }
        invalidateSession()

        let body = try JSONSerialization.data(withJSONObject: ["key": key])
        let (data, response) = try await perform(
            path: "/api/authors/login",
            method: "POST",
            body: body,
            authenticated: false
        )
        guard let http = response as? HTTPURLResponse else {
            throw SubscriptionError.invalidResponse
        }
        if http.statusCode == 403, Self.looksRegionBlocked(data) {
            throw SubscriptionError.regionBlocked
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw SubscriptionError.hubUnauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            throw SubscriptionError.hubUnavailable("登录接口 HTTP \(http.statusCode)")
        }

        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let author = object["author"] as? [String: Any],
            let id = string(author["id"]),
            !id.isEmpty
        else {
            throw SubscriptionError.hubUnauthorized
        }

        authorID = id
        loggedInKey = key

        let cookies = HTTPCookie.cookies(
            withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:],
            for: baseURL
        )
        if let cookie = cookies.first(where: { $0.name == "hgplaza_author" }) {
            cookieHeader = "\(cookie.name)=\(cookie.value)"
        } else if let raw = http.value(forHTTPHeaderField: "Set-Cookie"),
                  let piece = raw.split(separator: ";").first,
                  piece.contains("hgplaza_author=") {
            cookieHeader = String(piece)
        }

        guard cookieHeader != nil else {
            throw SubscriptionError.hubUnauthorized
        }
    }

    private func invalidateSession() {
        cookieHeader = nil
        authorID = nil
        loggedInKey = nil
    }

    // MARK: 积分解锁

    private struct HubTicketErrorPayload {
        let code: String?
        let message: String?
        let cost: Int?
        let balance: Int?
        let missingSlugs: [String]
    }

    private struct HubAccountSummary {
        let points: Int?
        let unlockedSlugs: Set<String>
    }

    /// 读取当前登录账号的积分余额与已解锁源列表，用于 402 响应未带余额时补齐确认信息。
    private func fetchAccountSummary() async -> HubAccountSummary? {
        guard cookieHeader != nil else { return nil }
        do {
            let (data, response) = try await perform(
                path: "/api/authors/me",
                method: "GET",
                body: nil,
                authenticated: true
            )
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            let points = integer(object["points"]) ?? integer(object["balance"])
            let unlocked = (object["unlockedSlugs"] as? [String]) ?? []
            return HubAccountSummary(points: points, unlockedSlugs: Set(unlocked))
        } catch {
            return nil
        }
    }

    private func parseTicketError(_ data: Data) -> HubTicketErrorPayload {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let rawMessage = string(object["error"])
            ?? string(object["message"])
            ?? String(data: data, encoding: .utf8)
        let message = rawMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        let missing = (object["missingSlugs"] as? [String]) ?? []
        return HubTicketErrorPayload(
            code: string(object["code"]),
            message: (message?.isEmpty ?? true) ? nil : message,
            cost: integer(object["cost"]),
            balance: integer(object["balance"]),
            missingSlugs: missing
        )
    }

    /// 确认消耗积分后解锁源（对应站点 `/api/points/unlock`），返回解锁后的积分余额。
    public func unlockSource(slug: String, expectedCost: Int) async throws -> Int {
        let trimmed = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SubscriptionError.invalidResponse }
        guard authorID != nil else { throw SubscriptionError.hubUnauthorized }
        let payload: [String: Any] = [
            "slugs": [trimmed],
            "expectedCost": expectedCost,
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await perform(
            path: "/api/points/unlock",
            method: "POST",
            body: body,
            authenticated: true
        )
        guard let http = response as? HTTPURLResponse else {
            throw SubscriptionError.invalidResponse
        }
        if http.statusCode == 401 { throw SubscriptionError.hubUnauthorized }
        if http.statusCode == 403 {
            if Self.looksRegionBlocked(data) { throw SubscriptionError.regionBlocked }
            throw SubscriptionError.hubUnauthorized
        }
        if http.statusCode == 402 {
            let failure = parseTicketError(data)
            throw SubscriptionError.hubPointsInsufficient(
                cost: failure.cost ?? expectedCost,
                balance: failure.balance
            )
        }
        guard (200...299).contains(http.statusCode) else {
            let failure = parseTicketError(data)
            throw SubscriptionError.hubUnavailable(failure.message ?? "积分解锁接口 HTTP \(http.statusCode)")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SubscriptionError.invalidResponse
        }
        let unlocked = (object["unlockedSlugs"] as? [String]) ?? []
        if !unlocked.isEmpty, !unlocked.contains(trimmed) {
            throw SubscriptionError.hubUnavailable("积分解锁未生效")
        }
        return integer(object["balance"]) ?? 0
    }

    // MARK: 下载票据

    /// 返回 nil 表示服务端要求重新登录（HTTP 409）。
    private func requestTicket(path: String) async throws -> URL? {
        guard let authorID else { throw SubscriptionError.hubUnauthorized }
        let payload: [String: Any] = [
            "path": path,
            "account": authorID,
            "importHit": false,
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await perform(
            path: "/api/download-link",
            method: "POST",
            body: body,
            authenticated: true
        )
        guard let http = response as? HTTPURLResponse else {
            throw SubscriptionError.invalidResponse
        }
        if http.statusCode == 409 { return nil }
        if http.statusCode == 401 { throw SubscriptionError.hubUnauthorized }
        if http.statusCode == 403 {
            if Self.looksRegionBlocked(data) { throw SubscriptionError.regionBlocked }
            throw SubscriptionError.hubUnauthorized
        }
        if http.statusCode == 402 {
            let payload = parseTicketError(data)
            var cost = payload.cost
            var balance = payload.balance
            if cost == nil || balance == nil {
                let account = await fetchAccountSummary()
                if balance == nil { balance = account?.points }
                if cost == nil { cost = cachedUnlockCost }
            }
            if let cost, cost > 0 {
                throw SubscriptionError.hubPointsRequired(cost: cost, balance: balance)
            }
            throw SubscriptionError.hubUnavailable(payload.message ?? "该源需要积分解锁")
        }
        if http.statusCode == 428 {
            let payload = parseTicketError(data)
            throw SubscriptionError.hubChannelRequired(payload.message)
        }
        guard (200...299).contains(http.statusCode) else {
            throw SubscriptionError.hubUnavailable("下载票据接口 HTTP \(http.statusCode)")
        }
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let text = string(object["url"]),
            let url = URL(string: text)
        else {
            throw SubscriptionError.invalidResponse
        }
        return url
    }

    // MARK: 请求

    private var referer: String {
        baseURL.absoluteString.hasSuffix("/") ? baseURL.absoluteString : baseURL.absoluteString + "/"
    }

    private var origin: String {
        var components = URLComponents()
        components.scheme = baseURL.scheme
        components.host = baseURL.host
        components.port = baseURL.port
        return components.string ?? baseURL.absoluteString
    }

    private func perform(
        path: String,
        method: String,
        body: Data?,
        authenticated: Bool
    ) async throws -> (Data, URLResponse) {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw SubscriptionError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.httpBody = body
        request.setValue("MOM/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if authenticated, let cookieHeader {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        return try await session.data(for: request)
    }

    // MARK: 解析

    private func parseSources(_ data: Data) throws -> [HubSource] {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw SubscriptionError.invalidResponse
        }
        if let dictionary = object as? [String: Any],
           let site = dictionary["site"] as? [String: Any],
           let points = site["points"] as? [String: Any],
           let cost = integer(points["unlockCost"]), cost > 0 {
            cachedUnlockCost = cost
        }
        guard let array = Self.findArray(in: object) else { return [] }
        var result: [HubSource] = []
        for raw in array {
            if let item = raw as? [String: Any], let source = makeSource(item) {
                result.append(source)
            }
        }
        return result.sorted { lhs, rhs in
            let l = lhs.updatedAt ?? .distantPast
            let r = rhs.updatedAt ?? .distantPast
            if l != r { return l > r }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func findArray(in object: Any, depth: Int = 0) -> [Any]? {
        if let array = object as? [Any] { return array }
        guard depth < 3, let dictionary = object as? [String: Any] else { return nil }
        let preferred = ["items", "sources", "list", "data", "plugins", "results", "records", "rows"]
        for key in preferred {
            if let value = dictionary[key], let array = value as? [Any] { return array }
        }
        for key in preferred {
            if let value = dictionary[key], let nested = findArray(in: value, depth: depth + 1) {
                return nested
            }
        }
        return nil
    }

    private func makeSource(_ item: [String: Any]) -> HubSource? {
        let slug = string(item["slug"]) ?? string(item["id"]) ?? string(item["baseManifestId"])
        guard let slug, !slug.isEmpty else { return nil }

        let name = string(item["name"]) ?? string(item["groupName"]) ?? slug
        let manifestID = string(item["baseManifestId"]) ?? string(item["manifest_id"]) ?? slug

        let summary = string(item["description"])
            ?? string(item["summary"])
            ?? string(item["intro"])
            ?? "HGhubX 订阅源"

        var tags: [String] = []
        if let topics = item["topics"] as? [String] {
            tags.append(contentsOf: topics)
        } else if let topics = item["topics"] as? [[String: Any]] {
            tags.append(contentsOf: topics.compactMap { string($0["name"]) ?? string($0["label"]) })
        }
        if let group = string(item["groupName"]), !group.isEmpty, group != name {
            tags.append(group)
        }
        if let capabilities = item["capabilities"] as? [String: Any] {
            if capabilities["home"] as? Bool == true { tags.append("首页") }
            if capabilities["categories"] as? Bool == true { tags.append("分类") }
            if capabilities["search"] as? Bool == true { tags.append("搜索") }
            if capabilities["rankings"] as? Bool == true { tags.append("排行") }
            if capabilities["account"] as? Bool == true { tags.append("账号") }
            if capabilities["lines"] as? Bool == true { tags.append("线路") }
            if capabilities["hls"] as? Bool == true { tags.append("HLS") }
            if capabilities["mp4"] as? Bool == true { tags.append("MP4") }
        }
        if let mode = string(item["networkMode"]) {
            tags.append(mode == "browser" ? "浏览器模式" : "HTTP 模式")
        }

        let updated = date(from: item["contentUpdatedAt"])
            ?? date(from: item["updatedAt"])
            ?? date(from: item["updated_at"])
            ?? date(from: item["createdAt"])
            ?? date(from: item["created_at"])

        let count = integer(item["importCount"])
            ?? integer(item["import_count"])
            ?? integer(item["imports"])
            ?? integer(item["downloads"])
            ?? integer(item["installCount"])

        let packageURL = URL(string: "/s/\(slug).json", relativeTo: baseURL)?.absoluteURL

        return HubSource(
            id: slug,
            name: name,
            summary: summary,
            tags: Self.uniqueTags(tags),
            updatedAt: updated,
            importCount: count,
            packageURL: packageURL,
            manifestID: manifestID,
            version: string(item["version"]),
            author: string(item["authorNickname"]) ?? string(item["author"])
        )
    }

    private static func uniqueTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for tag in tags {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            result.append(trimmed)
            if result.count == 6 { break }
        }
        return result
    }

    private func string(_ value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private func integer(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String {
            let cleaned = text.replacingOccurrences(of: ",", with: "")
            if let value = Int(cleaned) { return value }
            if let double = Double(cleaned) { return Int(double) }
        }
        return nil
    }

    private func date(from value: Any?) -> Date? {
        if let number = value as? NSNumber {
            let raw = number.doubleValue
            if raw > 10_000_000_000 { return Date(timeIntervalSince1970: raw / 1000) }
            if raw > 1_000_000_000 { return Date(timeIntervalSince1970: raw) }
        }
        guard let text = string(value) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        let fallback = DateFormatter()
        fallback.locale = Locale(identifier: "en_US_POSIX")
        fallback.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return fallback.date(from: text)
    }

    private static func looksRegionBlocked(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8)?.lowercased() else { return false }
        return text.contains("region-blocked")
            || text.contains("当前网络被识别为来自中国大陆")
            || text.contains("当前地区暂不可用")
            || text.contains("access restricted")
    }
}