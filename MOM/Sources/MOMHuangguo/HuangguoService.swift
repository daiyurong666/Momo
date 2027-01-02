import Foundation
import MOMCloud
import CommonCrypto
import Security

// MARK: - 通知
public extension Notification.Name {
    static let huangguoLineDidChange = Notification.Name("MOMHuangguoLineDidChange")
    static let huangguoPublishLinesDidUpdate = Notification.Name("MOMHuangguoPublishLinesDidUpdate")
}

// MARK: - 运行日志
enum HGLog {
    private static let lock = NSLock()

    static func write(_ message: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] [Huangguo] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let folder = documents
            .appendingPathComponent("MOM", isDirectory: true)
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

// MARK: - HTTP 结果
private struct HGHTTP {
    let status: Int
    let data: Data
    var text: String { String(data: data, encoding: .utf8) ?? "" }
}

// MARK: - Keychain
private enum HGKeychain {
    private static let service = "com.mom.huangguo"

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String?, account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return }
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

// MARK: - 黄果服务
/// 5.1 `PeachHuangguoService` 的 Swift 移植：
/// - 四作用域 dx150 加密网关、公开 JSON 快路径、legacy 信封回退
/// - SSR 分类/榜单/频道、API 分类/专题、详情/分集、评论/登录/互动
/// - 封面 AES-128-CBC 解密、线路发现（发布页 + 关键词 + 内置兜底）、测速与手动切线
public final class HGService: @unchecked Sendable {
    public static let shared = HGService()

    public static let defaultLine = "https://huangguoai.com"
    public static let landingLine = "https://huangguoai.ai"
    public static let publishPages = ["https://huangguoai.pages.dev/", "https://huang-guo.pages.dev/"]
    public static let staticMirrorFallbacks = [
        "https://fdu.zekpkeusp.cc",
        "https://pku.kplsifomz.cc",
        "https://hust.zekpkeusp.cc",
        "https://fdu.kplsifomz.cc",
        "https://pku.zekpkeusp.cc",
        "https://hust.kplsifomz.cc",
        "https://hust.uvtpxsjs.cc",
        "https://bnu.qdzsjtzsb.cc",
        "https://nku.uvtpxsjs.cc",
        "https://nju.qdzsjtzsb.cc",
        "https://thu.uvtpxsjs.cc",
        "https://whu.qdzsjtzsb.cc",
        "https://d2f1636icqru0f.cloudfront.net",
        "https://d2prlw64zv3q3a.cloudfront.net",
    ]

    private static let lineKey = "MOMHuangguo.line"
    private static let tokenAccount = "MOMHuangguo.token"
    private static let publishLinesKey = "MOMHuangguo.publishKeywordLines"
    private static let publishLastCheckKey = "MOMHuangguo.publishKeywordLastCheck"
    private static let removedLinesKey = "MOMHuangguo.removedLines"
    private static let publishKeywordNewest = "最新地址"
    private static let publishKeywordHighSpeed = "永久高速线路"
    private static let publishCheckInterval: TimeInterval = 86_400
    private static let coverKey = Data("f5d965df75336270".utf8)
    private static let coverIV = Data("97b60394abc2fbe1".utf8)

    private let lock = NSLock()
    private let edgeLock = NSLock()
    private let session: URLSession
    private var edgeSessions: [String: HGEdgeSession] = [:]
    private var _baseURLString: String
    private var _lineIsMirror: Bool
    private var _lastProbeStatus: [String: HGLineProbe]?
    private var autoLineInProgress = false
    private var autoLineLastAttempt: Date?
    private var autoLineGeneration = 0

    public var baseURLString: String { lock.withLock { _baseURLString } }
    public var lineIsMirror: Bool { lock.withLock { _lineIsMirror } }
    public var lastProbeStatus: [String: HGLineProbe]? { lock.withLock { _lastProbeStatus } }

    public var bearerToken: String? {
        get { HGKeychain.read(Self.tokenAccount) }
        set { HGKeychain.write(newValue, account: Self.tokenAccount) }
    }

    public var isLoggedIn: Bool { !(bearerToken ?? "").isEmpty }

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 45
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)

        let saved = UserDefaults.standard.string(forKey: Self.lineKey)
        var initial = (saved?.isEmpty == false) ? saved! : Self.defaultLine
        if initial == Self.landingLine {
            initial = Self.defaultLine
            UserDefaults.standard.removeObject(forKey: Self.lineKey)
        }
        _baseURLString = initial
        _lineIsMirror = initial != Self.defaultLine
    }

    // MARK: 基础请求

    public var userAgent: String {
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1 Momo/5.1"
    }

    private func baseHeaders(includeToken: Bool = true) -> [String: String] {
        var headers: [String: String] = [
            "Accept": "application/json",
            "User-Agent": userAgent,
            "Referer": "\(baseURLString)/",
        ]
        if includeToken, let token = bearerToken, !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        }
        return headers
    }

    private func postJSON(_ url: URL, payload: [String: Any], token: String?, publicJSON: Bool) async throws -> HGHTTP {
        if Task.isCancelled { throw CancellationError() }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])
        for (field, value) in baseHeaders(includeToken: false) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if publicJSON {
            request.setValue("1", forHTTPHeaderField: "X-HG-Public-JSON")
        }
        do {
            let cloudKey = "huangguo"
            if MOMCloudFeatureFlags.isEnabled(.huangguo), !MOMCloudCircuitBreaker.shouldSkip(cloudKey) {
                do {
                    let result = try await MOMCloudRelay.send(
                        module: "huangguo",
                        url: url,
                        method: "POST",
                        headers: request.allHTTPHeaderFields ?? [:],
                        body: request.httpBody,
                        timeout: 25
                    )
                    MOMCloudCircuitBreaker.recordSuccess(cloudKey)
                    return HGHTTP(status: result.statusCode, data: result.data)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    MOMCloudCircuitBreaker.recordFailure(cloudKey, cooldown: 120, threshold: 1)
                    // 云端中转不可达时回退本机请求。
                }
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw HGError.invalidResponse("来源没有返回 HTTP 响应")
            }
            return HGHTTP(status: http.statusCode, data: data)
        } catch let error as HGError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw HGError.network("MOM-Cloud 线路不可达：\(error.localizedDescription)")
        }
    }

    private func getText(_ url: URL, accept: String) async throws -> HGHTTP {
        if Task.isCancelled { throw CancellationError() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("\(baseURLString)/", forHTTPHeaderField: "Referer")
        let cloudKey = "huangguo"
        if MOMCloudFeatureFlags.isEnabled(.huangguo), !MOMCloudCircuitBreaker.shouldSkip(cloudKey) {
            do {
                let result = try await MOMCloudRelay.send(
                    module: "huangguo",
                    url: url,
                    method: "GET",
                    headers: request.allHTTPHeaderFields ?? [:],
                    timeout: 25
                )
                MOMCloudCircuitBreaker.recordSuccess(cloudKey)
                return HGHTTP(status: result.statusCode, data: result.data)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                MOMCloudCircuitBreaker.recordFailure(cloudKey, cooldown: 120, threshold: 1)
                // 云端中转不可达时回退本机请求。
            }
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HGError.invalidResponse("来源没有返回 HTTP 响应")
        }
        return HGHTTP(status: http.statusCode, data: data)
    }

    // MARK: 四作用域网关

    private func parseBusiness(_ text: String) throws -> Any {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HGError.invalidResponse("来源返回内容不是可解析的业务响应")
        }
        if HGValue.int(object["status"]) == 1 {
            return object["data"] ?? [:]
        }
        let message = HGValue.trim(object["msg"])
        throw HGError.business(message.isEmpty ? "接口返回失败" : message)
    }

    private func sessionKey(base: String, scope: HGEdgeScope) -> String {
        "\(base):\(scope.rawValue)"
    }

    private func cachedSession(base: String, scope: HGEdgeScope) -> HGEdgeSession? {
        edgeLock.lock()
        defer { edgeLock.unlock() }
        guard let value = edgeSessions[sessionKey(base: base, scope: scope)], value.isFresh else { return nil }
        return value
    }

    private func clearSession(base: String, scope: HGEdgeScope) {
        edgeLock.lock()
        edgeSessions.removeValue(forKey: sessionKey(base: base, scope: scope))
        edgeLock.unlock()
    }

    private func storeSession(_ session: HGEdgeSession, base: String, scope: HGEdgeScope) {
        edgeLock.lock()
        edgeSessions[sessionKey(base: base, scope: scope)] = session
        edgeLock.unlock()
    }

    /// 同步加锁完成「取最新 session → 加密 → 写回序号」，避免在 async 上下文直接 lock/unlock。
    private func encryptSession(_ session: HGEdgeSession, base: String, scope: HGEdgeScope, envelope: [String: Any]) throws -> (payload: [String: Any], seq: UInt32, ts: Int64) {
        let key = sessionKey(base: base, scope: scope)
        edgeLock.lock()
        defer { edgeLock.unlock() }
        var mutable = edgeSessions[key] ?? session
        let result = try mutable.encrypt(envelope: envelope, token: bearerToken)
        edgeSessions[key] = mutable
        return result
    }

    private func setAutoLineInProgress(_ value: Bool) {
        lock.lock()
        autoLineInProgress = value
        lock.unlock()
    }

    private func storeProbeStatus(_ probes: [HGLineProbe]) {
        var map: [String: HGLineProbe] = [:]
        for probe in probes { map[probe.line] = probe }
        lock.lock()
        _lastProbeStatus = map
        lock.unlock()
    }

    private enum EdgeAttemptMode {
        case cached
        case refresh
        case ephemeral
    }

    private func ensureSession(
        base: String,
        scope: HGEdgeScope,
        scopeURL: URL,
        persist: Bool = true
    ) async throws -> HGEdgeSession {
        if persist, let cached = cachedSession(base: base, scope: scope) { return cached }
        let handshake = HGEdgeHandshake()
        let response = try await postJSON(scopeURL, payload: handshake.hello, token: nil, publicJSON: false)
        if response.status == 404 || response.status == 405 {
            throw HGError.http(response.status, "镜像未迁移加密网关")
        }
        guard (200...299).contains(response.status) else {
            throw HGError.http(response.status, "握手失败")
        }
        let session = try HGEdgeSession(responseText: response.text, scope: scope, handshake: handshake)
        if persist { storeSession(session, base: base, scope: scope) }
        return session
    }

    private static func edgeErrorCode(from text: String) -> String {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return (object["error"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func isSessionDeadCode(_ code: String) -> Bool {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return false }
        return [
            "session_expired", "expired_session", "unknown_session", "session_not_found",
            "invalid_session", "session_invalid", "invalid_sid", "unknown_sid",
            "sid_not_found", "invalid_kid", "unknown_kid", "key_expired",
        ].contains(value)
    }

    private static func isReplayEdgeCode(_ code: String) -> Bool {
        code.contains("replay") || code.contains("seq")
    }

    private static func isNonRetryableEdgeCode(_ code: String) -> Bool {
        [
            "rate_limited", "too_many_requests", "internal_error",
            "service_unavailable", "bad_gateway", "gateway_timeout",
        ].contains(code)
    }

    private func encryptedCall(
        base: String,
        scope: HGEdgeScope,
        scopeURL: URL,
        envelope: [String: Any],
        method: String,
        path: String,
        body: [String: Any]?
    ) async throws -> Any {
        // 与 HGhubX 黄果完整移植插件 1.0.13 rawEdgeCall 对齐：
        // 最多 3 次尝试；协议类 400/401/403、409 replay 或 seq 冲突时，
        // 会话失效走 refresh，否则改 ephemeral 会话重试，避免并发序号碰撞导致播放地址解析失败。
        var mode: EdgeAttemptMode = .cached
        var lastError: Error?
        for attempt in 0..<3 {
            if mode == .refresh {
                clearSession(base: base, scope: scope)
            }
            let persist = mode != .ephemeral
            let session: HGEdgeSession
            do {
                session = try await ensureSession(base: base, scope: scope, scopeURL: scopeURL, persist: persist)
            } catch let error as HGError {
                if case .http(let status, _) = error, status == 404 || status == 405 {
                    return try await legacyCall(base: base, envelope: envelope)
                }
                scheduleAutoLineSelection()
                throw error
            }
            let encrypted: (payload: [String: Any], seq: UInt32, ts: Int64)
            do {
                if persist {
                    encrypted = try encryptSession(session, base: base, scope: scope, envelope: envelope)
                } else {
                    var localSession = session
                    encrypted = try localSession.encrypt(envelope: envelope, token: bearerToken)
                }
            } catch {
                if attempt < 2 {
                    clearSession(base: base, scope: scope)
                    mode = .refresh
                    lastError = error
                    continue
                }
                throw error
            }
            let response: HGHTTP
            do {
                response = try await postJSON(scopeURL, payload: encrypted.payload, token: nil, publicJSON: false)
            } catch {
                scheduleAutoLineSelection()
                throw error
            }
            if response.status == 404 || response.status == 405 {
                return try await legacyCall(base: base, envelope: envelope)
            }
            if !(200...299).contains(response.status) {
                let code = Self.edgeErrorCode(from: response.text)
                let replay = response.status == 409 && Self.isReplayEdgeCode(code)
                let protocolFailure = [400, 401, 403].contains(response.status)
                if attempt < 2, !Self.isNonRetryableEdgeCode(code), protocolFailure || replay {
                    if Self.isSessionDeadCode(code) || HGEdgeCrypto.isSessionExpired(body: response.text) {
                        mode = .refresh
                    } else {
                        mode = .ephemeral
                    }
                    lastError = HGError.http(response.status, code.isEmpty ? "加密接口重试" : code)
                    continue
                }
                scheduleAutoLineSelection()
                let detail = code.isEmpty
                    ? "已自动尝试选线，请重试或手动切换线路"
                    : "\(code)，已自动尝试选线，请重试或手动切换线路"
                throw HGError.http(response.status, detail)
            }
            let envelopeCode = Self.edgeErrorCode(from: response.text)
            if !envelopeCode.isEmpty {
                if attempt < 2, !Self.isNonRetryableEdgeCode(envelopeCode) {
                    mode = Self.isSessionDeadCode(envelopeCode) ? .refresh : .ephemeral
                    lastError = HGError.http(400, envelopeCode)
                    continue
                }
                throw HGError.http(400, envelopeCode)
            }
            let inner: [String: Any]
            do {
                inner = try session.decrypt(responseText: response.text, seq: encrypted.seq, ts: encrypted.ts)
            } catch {
                if attempt < 2 {
                    mode = .ephemeral
                    lastError = error
                    continue
                }
                if persist { clearSession(base: base, scope: scope) }
                throw error
            }
            let innerStatus = (inner["status"] as? NSNumber)?.intValue ?? 0
            let bodyText = inner["body"] as? String ?? ""
            if innerStatus == 401 {
                throw HGError.http(401, "未登录或会话已失效")
            }
            if innerStatus < 200 || innerStatus >= 300 {
                throw HGError.http(innerStatus, "")
            }
            return try parseBusiness(bodyText)
        }
        throw lastError ?? HGError.invalidResponse("加密接口重试失败")
    }

    private func legacyCall(base: String, envelope: [String: Any]) async throws -> Any {
        guard let url = URL(string: "\(base)/api/edge/request") else {
            throw HGError.invalidResponse("来源线路地址无效")
        }
        let response = try await postJSON(url, payload: envelope, token: bearerToken, publicJSON: false)
        guard (200...299).contains(response.status) else {
            scheduleAutoLineSelection()
            throw HGError.http(response.status, "已自动尝试选线，请重试或手动切换线路")
        }
        return try parseBusiness(response.text)
    }

    public func request(method: String, path: String, body: [String: Any]? = nil) async throws -> Any {
        let verb = method.uppercased()
        let envelope = HGEdgeCrypto.envelope(method: verb, path: path, body: body)
        let scope = HGEdgeCrypto.scope(method: verb, path: path)
        let base = baseURLString
        guard let scopeURL = URL(string: base + HGEdgeCrypto.endpoint(scope: scope)) else {
            throw HGError.invalidResponse("来源线路地址无效")
        }

        if scope == .public {
            let publicEnvelope: [String: Any] = [
                "method": verb,
                "path": HGEdgeCrypto.sortPublicPath(path),
                "body": envelope["body"] ?? "",
                "content_type": envelope["content_type"] ?? "",
            ]
            let response = try await postJSON(scopeURL, payload: publicEnvelope, token: nil, publicJSON: true)
            if response.status == 404 || response.status == 405 {
                return try await legacyCall(base: base, envelope: envelope)
            }
            let invalid = response.status == 400 && response.text.contains("invalid_request")
            if (200...299).contains(response.status), !invalid,
               let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
               HGValue.int(object["status"]) == 1 {
                return object["data"] ?? [:]
            }
        }

        return try await encryptedCall(
            base: base, scope: scope, scopeURL: scopeURL, envelope: envelope,
            method: verb, path: path, body: body
        )
    }

    // MARK: 分类列表

    public func loadItems(route: String, query: String? = nil) async throws -> [HGItem] {
        let trimmed = (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let components = URLComponents(string: route)
        let host = components?.host?.lowercased() ?? ""
        if trimmed.isEmpty, ["latest", "rank", "channel"].contains(host) {
            return try await loadSSRItems(route: route)
        }
        let isPosts = trimmed.isEmpty && host == "posts"
        let path: String
        if !trimmed.isEmpty {
            path = "/api/search?q=\(Self.percentEncode(trimmed))&page=1&size=30"
        } else {
            guard let value = apiPath(route: route) else {
                throw HGError.invalidResponse("黄果短剧分类地址无效")
            }
            path = value
        }
        let data = try await request(method: "GET", path: path)
        let cards = cardsFromListData(data)
        let items = cards.map { isPosts ? itemFromPost($0) : itemFromCard($0) }
        guard !items.isEmpty else {
            throw HGError.empty("该分类当前没有返回可展示的剧集卡片；请切换分类或检查线路")
        }
        HGLog.write("列表读取完成 path=\(path) items=\(items.count)")
        return items
    }

    public func loadSSRItems(route: String) async throws -> [HGItem] {
        let components = URLComponents(string: route)
        let host = components?.host?.lowercased() ?? ""
        let path = components?.path ?? ""
        var page = 1
        for item in components?.queryItems ?? [] where item.name == "page" {
            page = max(1, Int(item.value ?? "1") ?? 1)
        }
        let ranking = host == "rank"
        var kind = "hot"
        if ranking {
            let parsed = path.split(separator: "/").last.map(String.init) ?? ""
            if ["hot", "recommend", "potential"].contains(parsed) { kind = parsed }
        }
        var channelSlug: String?
        if host == "channel" {
            let parsed = path.split(separator: "/").last.map(String.init) ?? ""
            if ["original", "recommend", "ai-duanju", "ai-manju"].contains(parsed) { channelSlug = parsed }
        }
        let ssrPath: String
        if ranking {
            ssrPath = "/ranks/\(kind)/"
        } else if let channelSlug {
            ssrPath = page > 1 ? "/\(channelSlug)/\(page)/" : "/\(channelSlug)/"
        } else {
            ssrPath = page > 1 ? "/newest/\(page)/" : "/newest/"
        }
        guard let url = URL(string: baseURLString + ssrPath) else {
            throw HGError.invalidResponse("黄果短剧最新地址无效")
        }
        let response = try await getText(url, accept: "text/html")
        guard response.status == 200 else {
            throw HGError.http(response.status, "最新内容读取失败")
        }
        let html = response.text
        let cards = Self.cardsFromSSRHTML(html, ranking: ranking)
        let items = cards.map { itemFromCard($0) }
        guard !items.isEmpty else {
            throw HGError.empty("最新内容当前没有可展示的卡片；请切换分类或线路")
        }
        HGLog.write("SSR 读取完成 path=\(ssrPath) items=\(items.count)")
        return items
    }

    private func apiPath(route: String) -> String? {
        let components = URLComponents(string: route)
        let host = components?.host?.lowercased() ?? ""
        let path = components?.path ?? ""
        let query = (components?.queryItems ?? []).compactMap { item -> String? in
            guard !item.name.isEmpty else { return nil }
            return "\(item.name)=\(item.value ?? "")"
        }.joined(separator: "&")
        let queryString = query.isEmpty ? "page=1&size=30" : query
        switch host {
        case "feed":
            return "/api/videos?\(queryString)"
        case "original":
            return "/api/videos?is_original=1&\(queryString)"
        case "category":
            let cate = path.split(separator: "/").last.map(String.init) ?? ""
            return cate.isEmpty ? nil : "/api/videos/category/\(Self.percentEncode(cate))?\(queryString)"
        case "rank":
            let kind = path.split(separator: "/").last.map(String.init) ?? "hot"
            return "/api/ranks/\(Self.percentEncode(kind))"
        case "topic":
            let slug = path.split(separator: "/").last.map(String.init) ?? ""
            return slug.isEmpty ? nil : "/api/topics/\(Self.percentEncode(slug))"
        case "posts":
            return "/api/posts?\(queryString)"
        default:
            return nil
        }
    }

    private func cardsFromListData(_ data: Any) -> [[String: Any]] {
        if let array = data as? [[String: Any]] { return array }
        let root = HGValue.dictionary(data)
        var items = HGValue.array(root["items"])
        if items.isEmpty {
            items = HGValue.array(HGValue.dictionary(root["videos"])["items"])
        }
        return items.compactMap { entry in
            let card = HGValue.dictionary(entry)
            guard !card.isEmpty else { return nil }
            var copy = card
            if HGValue.trim(copy["id"]).isEmpty, !HGValue.trim(copy["video_id"]).isEmpty {
                copy["id"] = copy["video_id"]
            }
            if HGValue.trim(copy["cover"]).isEmpty, !HGValue.trim(copy["poster"]).isEmpty {
                copy["cover"] = copy["poster"]
            }
            return copy
        }
    }

    // MARK: 专题 / 排行

    public func loadTopics() async throws -> [HGTopic] {
        let data = try await request(method: "GET", path: "/api/topics?size=100")
        let root = HGValue.dictionary(data)
        return HGValue.array(root["items"]).compactMap { entry in
            let card = HGValue.dictionary(entry)
            let title = HGValue.trim(card["title"])
            let slug = HGValue.trim(card["slug"])
            guard !title.isEmpty, !slug.isEmpty else { return nil }
            let cover = HGValue.trim(card["cover"]).isEmpty ? HGValue.trim(card["poster"]) : HGValue.trim(card["cover"])
            return HGTopic(
                slug: slug,
                title: title,
                countText: "\(HGValue.int(card["video_count"])) 部",
                intro: HGValue.trim(card["intro"]),
                coverRemote: cover.isEmpty ? "" : resolveCover(cover)
            )
        }
    }

    public func rankItems(kind: HGRankKind) async throws -> [HGItem] {
        var ssrError: Error?
        do {
            let items = try await loadSSRItems(route: kind.route)
            if !items.isEmpty { return items }
        } catch {
            ssrError = error
        }
        // SSR 偶发 503/Cloudflare 挑战或榜单页结构变化时，再用公开 JSON 接口兜底。
        do {
            let data = try await request(method: "GET", path: "/api/ranks/\(Self.percentEncode(kind.rawValue))")
            let cards = cardsFromListData(data)
            let items = cards.map { itemFromCard($0) }
            if !items.isEmpty {
                HGLog.write("排行 API 兜底完成 kind=\(kind.rawValue) items=\(items.count)")
                return items
            }
        } catch {
            if ssrError == nil { ssrError = error }
        }
        if let ssrError { throw ssrError }
        throw HGError.empty("该榜单当前没有返回可展示的内容；请切换榜单或稍后重试")
    }

    public func topicItems(slug: String) async throws -> [HGItem] {
        try await loadItems(route: "peachhg://topic/\(slug)", query: nil)
    }

    // MARK: 详情 / 分集

    public func loadDetail(item: HGItem) async throws -> HGDetail {
        guard !item.id.isEmpty, Int(item.id) ?? 0 > 0 else {
            throw HGError.invalidResponse("该条目缺少有效剧集编号")
        }
        let data = try await request(method: "GET", path: "/api/videos/\(Self.percentEncode(item.id))")
        let detail = HGValue.dictionary(data)
        var resolved = item
        let synopsis = HGValue.trim(detail["description"])
        if !synopsis.isEmpty { resolved.synopsis = synopsis }
        let tags = HGValue.joinTags(detail["tags"])
        if !tags.isEmpty { resolved.tags = tags }
        if detail["score"] != nil { resolved.score = HGValue.double(detail["score"]) }
        resolved.isFinished = HGValue.int(detail["is_finished"]) == 1
        let releaseDate = HGValue.releaseDate(detail["created_at"])
        if !releaseDate.isEmpty { resolved.releaseDate = releaseDate }
        let duration = HGValue.durationText(detail["duration"])
        if !duration.isEmpty { resolved.durationText = duration }
        let authorID = {
            let userID = HGValue.trim(detail["user_id"])
            if !userID.isEmpty { return userID }
            let authorID = HGValue.trim(detail["author_id"])
            if !authorID.isEmpty { return authorID }
            return HGValue.trim(HGValue.dictionary(detail["user"])["id"])
        }()
        var episodes: [HGEpisode] = []
        for entry in HGValue.array(detail["episodes"]) {
            let episode = HGValue.dictionary(entry)
            let number = HGValue.int(episode["ep_num"])
            guard number > 0 else { continue }
            let title = "第 \(number) 集"
            var brief = Self.briefFromEpisodeTitle(HGValue.trim(episode["title"]))
            if brief.isEmpty || brief == title || brief == "第\(number)集" {
                brief = Self.briefFromEpisodeTitle(synopsis)
            }
            episodes.append(HGEpisode(number: number, title: title, brief: brief))
        }
        resolved.episodeCount = max(resolved.episodeCount, episodes.count)
        HGLog.write("详情读取完成 id=\(item.id) episodes=\(episodes.count)")
        return HGDetail(item: resolved, episodes: episodes, authorID: authorID)
    }

    // MARK: 播放地址

    public func resolvePlayback(videoID: String, episode: Int) async throws -> URL {
        guard !videoID.isEmpty, episode > 0 else {
            throw HGError.invalidResponse("缺少有效的剧集与分集编号")
        }
        let encoded = Self.percentEncode(videoID)
        let primaryPath = "/api/videos/\(encoded)/episodes/\(episode)/playback"
        var primaryError: Error?
        var lockedMessage: String?
        do {
            let data = try await request(method: "POST", path: primaryPath, body: [:])
            let info = HGValue.dictionary(data)
            if let url = Self.playbackURL(from: info) { return url }
            if Self.isExplicitLockedPlayback(info) {
                lockedMessage = Self.playbackLockMessage(info)
            }
        } catch let error as HGError {
            if case .http(let status, _) = error, status == 401 { throw error }
            primaryError = error
        } catch {
            primaryError = error
        }
        if let lockedMessage {
            throw HGError.business(lockedMessage)
        }
        // HGhubX 黄果完整移植插件 1.0.13 的兜底：旧版 GET /api/videos/{id}/play?ep=&page_texts=0。
        let legacyPath = "/api/videos/\(encoded)/play?ep=\(episode)&page_texts=0"
        do {
            let legacyData = try await request(method: "GET", path: legacyPath)
            let legacyInfo = HGValue.dictionary(legacyData)
            if let url = Self.playbackURL(from: legacyInfo) { return url }
        } catch {
            if let primaryError { throw primaryError }
            throw error
        }
        if let primaryError { throw primaryError }
        throw HGError.invalidResponse("该分集未返回可播放的 HTTP/HTTPS 视频地址；可能需要站点登录或线路不可用")
    }

    private static func playbackURL(from info: [String: Any]) -> URL? {
        let streams = HGValue.dictionary(info["streams"])
        var candidates: [String] = []
        func append(_ raw: Any?) {
            let text = HGValue.trim(raw)
            guard !text.isEmpty else { return }
            if text.hasPrefix("//") {
                candidates.append("https:" + text)
            } else {
                candidates.append(text)
            }
        }
        append(info["video_url"])
        append(streams["main"])
        append(info["video_url_hevc"])
        append(streams["hevc"])
        for entry in HGValue.array(info["qualities"]) {
            let quality = HGValue.dictionary(entry)
            let isDefault = (quality["default"] as? NSNumber)?.boolValue ?? false
            let isAuto = (quality["isAuto"] as? NSNumber)?.boolValue ?? false
            if isDefault || isAuto { append(quality["url"]) }
        }
        for entry in HGValue.array(info["qualities"]) {
            append(HGValue.dictionary(entry)["url"])
        }
        for text in candidates {
            if let url = URL(string: text),
               let scheme = url.scheme?.lowercased(),
               scheme == "https" || scheme == "http" {
                return url
            }
        }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    private static func isExplicitLockedPlayback(_ info: [String: Any]) -> Bool {
        for key in ["locked", "is_locked", "need_login", "require_login", "need_vip", "vip_only", "permission_denied"] {
            if boolValue(info[key]) == true { return true }
        }
        for key in ["playable", "can_play"] {
            if boolValue(info[key]) == false { return true }
        }
        let permission = HGValue.dictionary(info["permission"])
        if boolValue(permission["allowed"]) == false || boolValue(permission["locked"]) == true
            || boolValue(permission["need_login"]) == true || boolValue(permission["need_vip"]) == true {
            return true
        }
        let status = HGValue.trim(info["status"]).lowercased()
        if ["locked", "forbidden", "vip"].contains(status) { return true }
        for key in ["lock_reason", "reason", "error", "msg", "message"] {
            if !HGValue.trim(info[key]).isEmpty { return true }
        }
        let streams = HGValue.dictionary(info["streams"])
        if !HGValue.trim(streams["preview"]).isEmpty { return true }
        return false
    }

    private static func playbackLockMessage(_ info: [String: Any]) -> String {
        for key in ["lock_reason", "reason", "error", "msg", "message"] {
            let text = HGValue.trim(info[key])
            if !text.isEmpty { return text }
        }
        return "该分集需要登录或暂不可播放"
    }

    // MARK: 评论 / 互动 / 登录

    public func loadComments(videoID: String, episode: Int, page: Int = 1) async throws -> [HGComment] {
        let path = "/api/videos/\(Self.percentEncode(videoID))/comments?ep=\(episode)&page=\(max(1, page))&size=30"
        let data = try await request(method: "GET", path: path)
        let items = HGValue.array(HGValue.dictionary(data)["items"])
        return items.enumerated().compactMap { index, entry in
            let object = HGValue.dictionary(entry)
            let text = HGValue.trim(object["text"])
            guard !text.isEmpty else { return nil }
            return HGComment(
                id: "\(index)-\(HGValue.trim(object["id"]))",
                name: HGValue.trim(object["nickname"]),
                text: text,
                time: HGValue.trim(object["time"]),
                likes: HGValue.int(object["like_count"]),
                images: commentImages(object)
            )
        }
    }

    public func sendComment(text: String, videoID: String, episode: Int) async throws {
        guard isLoggedIn else {
            throw HGError.business("发送评论需要登录黄果账号；游客可正常浏览与播放")
        }
        let path = "/api/videos/\(Self.percentEncode(videoID))/comments?ep=\(episode)"
        _ = try await request(method: "POST", path: path, body: ["text": text])
    }

    public func setInteraction(action: String, objectID: String, episode: Int, enabled: Bool) async throws {
        guard isLoggedIn else {
            throw HGError.business("点赞、收藏与关注需要登录黄果账号")
        }
        let method = enabled ? "POST" : "DELETE"
        let path: String
        switch action {
        case "like":
            path = "/api/videos/\(Self.percentEncode(objectID))/like?ep=\(episode)"
        case "collect":
            path = "/api/videos/\(Self.percentEncode(objectID))/collect"
        case "follow":
            path = "/api/users/\(Self.percentEncode(objectID))/follow"
        default:
            throw HGError.invalidResponse("未知互动类型")
        }
        _ = try await request(method: method, path: path)
    }

    public func login(username: String, password: String) async throws {
        let data = try await request(
            method: "POST",
            path: "/api/account/loginByPassword",
            body: ["username": username, "password": password]
        )
        let token = HGValue.trim(HGValue.dictionary(data)["token"])
        guard !token.isEmpty else {
            throw HGError.invalidResponse("登录响应缺少 token，未保存会话")
        }
        bearerToken = token
        HGLog.write("登录成功，token 已保存本机钥匙串")
    }

    public func logout() {
        bearerToken = nil
    }

    // MARK: 封面

    public func coverURL(_ raw: String) -> URL? {
        guard var url = URL(string: resolveCover(raw)),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        // 黄果封面域在部分网络下 HTTPS 会超时，但同域 HTTP 直出正常。
        // 只对确认支持 HTTP 的封面域降级，避免把其他站点的 HTTPS 强制改坏。
        if scheme == "https", let host = url.host?.lowercased(),
           Self.httpCoverHosts.contains(host),
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.scheme = "http"
            if let http = components.url { url = http }
        }
        return url
    }

    private static let httpCoverHosts: Set<String> = [
        "pic.hfdqcn.cn", "pic.qnlycc.cn", "pic.ksfwni.cn",
        "pic.adjykj.com", "pic.gwvoos.com",
    ]

    public func resolveCover(_ cover: String) -> String {
        let text = cover.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
           scheme == "https" || scheme == "http" {
            return url.absoluteString
        }
        if text.hasPrefix("//") { return "https:" + text }
        let base = baseURLString
        let joined = text.hasPrefix("/") ? base + text : base + "/" + text
        guard let url = URL(string: joined), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return "" }
        return url.absoluteString
    }

    public func coverRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("\(baseURLString)/", forHTTPHeaderField: "Referer")
        return request
    }

    /// 回环网关转发播放列表/分片时使用的请求头；账号级 Bearer 只发给授信域族。
    public func mediaHeaders(for url: URL) -> [String: String] {
        var headers: [String: String] = [
            "Accept": "*/*",
            "User-Agent": userAgent,
        ]
        let host = url.host?.lowercased() ?? ""
        if isTrustedCredentialHost(host) {
            headers["Referer"] = "\(baseURLString)/"
            if let token = bearerToken, !token.isEmpty {
                headers["Authorization"] = "Bearer \(token)"
            }
        }
        return headers
    }

    private func isTrustedCredentialHost(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        var roots: [String] = []
        for line in [Self.defaultLine] + Self.publishPages {
            if let value = URL(string: line)?.host?.lowercased(), !value.isEmpty { roots.append(value) }
        }
        if let current = URL(string: baseURLString)?.host?.lowercased(), !current.isEmpty { roots.append(current) }
        return roots.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    public static func coverMirrorHost(_ host: String) -> String? {
        switch host.lowercased() {
        case "pic.qnlycc.cn": return "pic.ksfwni.cn"
        case "pic.ksfwni.cn": return "pic.qnlycc.cn"
        case "pic.adjykj.com", "pic.gwvoos.com", "pic.hfdqcn.cn": return "pic.ksfwni.cn"
        default: return nil
        }
    }

    public static func decryptedCoverData(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 4 {
            if bytes[0] == 0xFF, bytes[1] == 0xD8 { return data }
            if bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 { return data }
            if bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 { return data }
            if bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
               bytes.count >= 12, bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 { return data }
        }
        guard data.count % kCCBlockSizeAES128 == 0 else { return nil }

        var cryptor: CCCryptorRef?
        let createStatus = coverKey.withUnsafeBytes { keyBuffer in
            coverIV.withUnsafeBytes { ivBuffer in
                CCCryptorCreateWithMode(
                    CCOperation(kCCDecrypt),
                    CCMode(kCCModeCBC),
                    CCAlgorithm(kCCAlgorithmAES128),
                    CCPadding(ccNoPadding),
                    ivBuffer.baseAddress,
                    keyBuffer.baseAddress,
                    kCCKeySizeAES128,
                    nil,
                    0,
                    0,
                    CCModeOptions(),
                    &cryptor
                )
            }
        }
        guard createStatus == kCCSuccess, let cryptor else { return nil }
        defer { CCCryptorRelease(cryptor) }

        let capacity = data.count + kCCBlockSizeAES128
        let output = UnsafeMutableRawPointer.allocate(
            byteCount: capacity,
            alignment: MemoryLayout<UInt8>.alignment
        )
        defer { output.deallocate() }

        var total = 0
        var moved = 0
        var status = data.withUnsafeBytes { inputBuffer in
            CCCryptorUpdate(
                cryptor,
                inputBuffer.baseAddress,
                data.count,
                output,
                capacity,
                &moved
            )
        }
        total += moved
        if status == kCCSuccess {
            var finalMoved = 0
            status = CCCryptorFinal(
                cryptor,
                output.advanced(by: total),
                capacity - total,
                &finalMoved
            )
            total += finalMoved
        }
        guard status == kCCSuccess, total > 0 else { return nil }

        var plain = Data(bytes: output, count: total)
        if let pad = plain.last, pad > 0, pad <= 16, plain.count >= Int(pad) {
            let tail = plain.suffix(Int(pad))
            if tail.allSatisfy({ $0 == pad }) {
                plain.removeLast(Int(pad))
            }
        }
        return plain.isEmpty ? nil : plain
    }

    // MARK: 线路

    public var availableLines: [String] { [Self.defaultLine] }

    public var lineCandidates: [String] {
        var lines: [String] = []
        var seen = Set<String>()
        func append(_ raw: String) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, seen.insert(value).inserted else { return }
            lines.append(value)
        }
        append(baseURLString)
        append(Self.defaultLine)
        let removed = removedLines()
        for line in UserDefaults.standard.stringArray(forKey: Self.publishLinesKey) ?? [] where !removed.contains(line) {
            append(line)
        }
        if lines.count <= 2 {
            for line in Self.staticMirrorFallbacks where !removed.contains(line) {
                append(line)
            }
        }
        return lines
    }

    public func refreshLineCandidates() async -> [String] {
        let mirrors = await fetchMirrorLines()
        var lines = lineCandidates
        var seen = Set(lines)
        for line in mirrors where !line.isEmpty && seen.insert(line).inserted {
            lines.append(line)
        }
        return lines
    }

    public func setCustomLine(_ raw: String, credentialTrusted: Bool = false) {
        autoLineGeneration += 1
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        guard !value.isEmpty else {
            resetToAutomaticLine()
            return
        }
        let lower = value.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://") else { return }
        let previous = baseURLString
        let originChanged = value != previous
        let targetTrusted = credentialTrusted || value == Self.defaultLine
        if originChanged, !targetTrusted, let token = bearerToken, !token.isEmpty {
            bearerToken = nil
            HGLog.write("切线清空黄果 token：目标非授信线路 \(value)")
        }
        lock.withLock {
            _baseURLString = value
            _lineIsMirror = value != Self.defaultLine
        }
        UserDefaults.standard.set(value, forKey: Self.lineKey)
        if originChanged {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .huangguoLineDidChange, object: nil)
            }
        }
    }

    public func resetToAutomaticLine() {
        autoLineGeneration += 1
        lock.withLock {
            _baseURLString = Self.defaultLine
            _lineIsMirror = false
        }
        UserDefaults.standard.removeObject(forKey: Self.lineKey)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .huangguoLineDidChange, object: nil)
        }
    }

    public func selectLine(_ raw: String) {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        guard !value.isEmpty else {
            resetToAutomaticLine()
            return
        }
        let publish = UserDefaults.standard.stringArray(forKey: Self.publishLinesKey) ?? []
        let trusted = value == Self.defaultLine
            || publish.contains(value)
            || Self.staticMirrorFallbacks.contains(value)
        setCustomLine(value, credentialTrusted: trusted)
    }

    public func probeLineCandidates(_ lines: [String]) async -> [HGLineProbe] {
        let values = lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !values.isEmpty else { return [] }
        let probes = await withTaskGroup(of: HGLineProbe.self, returning: [HGLineProbe].self) { group in
            for line in values {
                group.addTask { [weak self] in
                    guard let self else { return HGLineProbe(line: line, reachable: false, latencyMS: 0) }
                    return await self.probeLine(line)
                }
            }
            var result: [HGLineProbe] = []
            for await probe in group { result.append(probe) }
            return result
        }
        storeProbeStatus(probes)
        return probes
    }

    public func probeLine(_ line: String) async -> HGLineProbe {
        guard let url = URL(string: line + "/api/videos?page=1&size=1") else {
            return HGLineProbe(line: line, reachable: false, latencyMS: 0)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("\(line)/", forHTTPHeaderField: "Referer")
        let started = Date()
        let cloudKey = "huangguo"
        if MOMCloudFeatureFlags.isEnabled(.huangguo), !MOMCloudCircuitBreaker.shouldSkip(cloudKey) {
            do {
                let result = try await MOMCloudRelay.send(
                    module: "huangguo",
                    url: url,
                    method: "GET",
                    headers: request.allHTTPHeaderFields ?? [:],
                    timeout: 25
                )
                MOMCloudCircuitBreaker.recordSuccess(cloudKey)
                let latency = Date().timeIntervalSince(started) * 1000
                guard result.statusCode == 200 else {
                    return HGLineProbe(line: line, reachable: false, latencyMS: latency)
                }
                return HGLineProbe(
                    line: line,
                    reachable: Self.healthyVideoFeedData(result.data),
                    latencyMS: latency
                )
            } catch is CancellationError {
                return HGLineProbe(line: line, reachable: false, latencyMS: 0)
            } catch {
                MOMCloudCircuitBreaker.recordFailure(cloudKey, cooldown: 120, threshold: 1)
            }
        }
        do {
            let (data, response) = try await session.data(for: request)
            let latency = Date().timeIntervalSince(started) * 1000
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return HGLineProbe(line: line, reachable: false, latencyMS: latency)
            }
            return HGLineProbe(
                line: line,
                reachable: Self.healthyVideoFeedData(data),
                latencyMS: latency
            )
        } catch {
            return HGLineProbe(line: line, reachable: false, latencyMS: 0)
        }
    }

    public func autoSelectLine() async -> (line: String, reachable: Bool) {
        let generation = autoLineGeneration
        let mirrors = await fetchMirrorLines()
        guard generation == autoLineGeneration else { return (baseURLString, false) }
        var candidates = lineCandidates
        for line in mirrors where !line.isEmpty && !candidates.contains(line) {
            candidates.append(line)
            if candidates.count >= 60 { break }
        }
        let results = await probeLineCandidates(candidates)
        guard generation == autoLineGeneration else { return (baseURLString, false) }
        let reachable = results.filter { $0.reachable && $0.latencyMS > 0 }
        guard let picked = reachable.sorted(by: { left, right in
            if abs(left.latencyMS - right.latencyMS) > 0.001 { return left.latencyMS < right.latencyMS }
            let leftIndex = candidates.firstIndex(of: left.line) ?? Int.max
            let rightIndex = candidates.firstIndex(of: right.line) ?? Int.max
            return leftIndex < rightIndex
        }).first else {
            return (baseURLString, false)
        }
        setCustomLine(picked.line, credentialTrusted: true)
        return (picked.line, true)
    }

    public func recoverLineNow() async -> (reachable: Bool, lineChanged: Bool) {
        let before = baseURLString
        let result = await autoSelectLine()
        return (result.reachable, result.reachable && result.line != before)
    }

    public func scheduleAutoLineSelection() {
        lock.lock()
        if autoLineInProgress {
            lock.unlock()
            return
        }
        if let last = autoLineLastAttempt, Date().timeIntervalSince(last) < 300 {
            lock.unlock()
            return
        }
        autoLineInProgress = true
        autoLineLastAttempt = Date()
        lock.unlock()
        Task { [weak self] in
            guard let self else { return }
            let result = await self.autoSelectLine()
            self.setAutoLineInProgress(false)
            if result.reachable { HGLog.write("自动选线完成 line=\(result.line)") }
        }
    }

    // MARK: 发布页线路发现

    public func refreshLineCandidatesWithCompletion() async -> [String] {
        await refreshLineCandidates()
    }

    private func fetchMirrorLines() async -> [String] {
        var collected: [String] = []
        var seen = Set<String>()
        await withTaskGroup(of: [String].self) { group in
            for page in Self.publishPages {
                group.addTask { [weak self] in
                    guard let self else { return [] }
                    return await self.fetchMirrorLines(fromPage: page)
                }
            }
            for await lines in group {
                for line in lines where !line.isEmpty && seen.insert(line).inserted {
                    collected.append(line)
                }
            }
        }
        let removed = removedLines()
        for line in UserDefaults.standard.stringArray(forKey: Self.publishLinesKey) ?? []
        where !removed.contains(line) && seen.insert(line).inserted {
            collected.append(line)
        }
        if collected.isEmpty {
            for line in Self.staticMirrorFallbacks where !removed.contains(line) && seen.insert(line).inserted {
                collected.append(line)
            }
        }
        return collected
    }

    private func fetchMirrorLines(fromPage page: String) async -> [String] {
        guard let pageURL = URL(string: page) else { return [] }
        guard let htmlResponse = try? await getText(pageURL, accept: "text/html"),
              htmlResponse.status == 200 else { return [] }
        let script = Self.publishScriptFromHTML(htmlResponse.text)
        guard let scriptURL = URL(string: script, relativeTo: pageURL)?.absoluteURL else { return [] }
        guard let scriptResponse = try? await getText(scriptURL, accept: "application/javascript"),
              scriptResponse.status == 200 else { return [] }
        return Self.mirrorLinesFromPublishJS(scriptResponse.text)
    }

    public static func publishScriptFromHTML(_ html: String) -> String {
        let pattern = #"src="([^"]*\.js[^"]*)""#
        let candidate = firstMatch(html, pattern: pattern, group: 1) ?? "publish.js"
        return validatedPublishScript(candidate) ? candidate : "publish.js"
    }

    static func validatedPublishScript(_ script: String) -> Bool {
        guard !script.isEmpty else { return false }
        let lower = script.lowercased()
        if lower.contains("://") || lower.contains("@") || lower.contains("#")
            || lower.contains(" ") || lower.contains("..") || lower.contains("\\") { return false }
        let last = URL(string: script)?.lastPathComponent.components(separatedBy: "?").first ?? ""
        return last.lowercased() == "publish.js"
    }

    public static func mirrorLinesFromPublishJS(_ js: String) -> [String] {
        let domains = jsStringArray(js, declaration: "var urls")
        let subs = jsStringArray(js, declaration: "var subdomains")
        var lines: [String] = []
        var seen = Set<String>()
        for domain in domains {
            var host = domain
            while host.hasSuffix("/") { host.removeLast() }
            guard !host.isEmpty else { continue }
            let hosts: [String]
            if subs.isEmpty {
                hosts = [host]
            } else {
                hosts = subs.filter { !$0.isEmpty }.map { "\($0).\(host)" }
            }
            for candidate in hosts {
                guard validDNSName(candidate) else { continue }
                let line = "https://\(candidate)"
                if seen.insert(line).inserted {
                    lines.append(line)
                    if lines.count >= 60 { return lines }
                }
            }
        }
        return lines
    }

    static func jsStringArray(_ js: String, declaration: String) -> [String] {
        let name = declaration.components(separatedBy: " ").last ?? declaration
        let pattern = #"(?:var|let|const)\s+\#(name)\s*=\s*\["#
        guard let at = nsRange(of: pattern, in: js) else { return [] }
        let rest = String(js[at.upperBound...])
        guard let close = rest.firstIndex(of: "]") else { return [] }
        var body = String(rest[..<close])
        if body.contains("(") || body.contains("+") || body.contains("concat")
            || body.contains("`") || body.contains("${") { return [] }
        body = stripLineComments(body)
        var values: [String] = []
        for part in body.components(separatedBy: ",") {
            var value = part.trimmingCharacters(in: .whitespacesAndNewlines)
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty && value != "JumpPage" && !value.hasPrefix("http") {
                values.append(value)
            }
        }
        return values
    }

    public static func keywordLinesFromPublishJS(_ js: String) -> [String] {
        guard !js.isEmpty else { return [] }
        let pattern = #"createFieldElem\(\{title:\s*'([^']*)'\s*,\s*items:\s*([A-Za-z_][A-Za-z0-9_]*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let matches = regex.matches(in: js, range: NSRange(js.startIndex..., in: js))
        var out: [String] = []
        var seen = Set<String>()
        func append(_ raw: String) {
            var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while line.hasSuffix("/") { line.removeLast() }
            guard let url = URL(string: line), url.scheme?.lowercased() == "https",
                  let host = url.host, validDNSName(host) else { return }
            if seen.insert(line).inserted, out.count < 200 { out.append(line) }
        }
        for match in matches {
            guard let titleRange = Range(match.range(at: 1), in: js),
                  let variableRange = Range(match.range(at: 2), in: js) else { continue }
            let title = String(js[titleRange])
            let variable = String(js[variableRange])
            guard title.contains(publishKeywordNewest) || title.contains(publishKeywordHighSpeed) else { continue }
            let literals = literalURLArray(js, name: variable)
            if !literals.isEmpty {
                literals.forEach(append)
                continue
            }
            guard js.contains("var \(variable) = []"), js.contains("getRandomSubdomain") else { continue }
            let subdomains = jsStringArray(js, declaration: "var subdomains")
            let domains = jsStringArray(js, declaration: "var urls")
            for subdomain in subdomains {
                for domain in domains {
                    var clean = domain
                    while clean.hasSuffix("/") { clean.removeLast() }
                    append("https://\(subdomain).\(clean)")
                }
            }
        }
        return out
    }

    private static func literalURLArray(_ js: String, name: String) -> [String] {
        let pattern = #"(?:var|let|const)\s+\#(name)\s*=\s*\["#
        guard let at = nsRange(of: pattern, in: js) else { return [] }
        let rest = String(js[at.upperBound...])
        guard let close = rest.firstIndex(of: "]") else { return [] }
        let body = String(rest[..<close])
        if body.contains("(") || body.contains("+") || body.contains("concat")
            || body.contains("`") || body.contains("${") { return [] }
        let afterIndex = rest.index(after: close)
        if afterIndex < rest.endIndex {
            let after = String(rest[afterIndex])
            if after == "." || after == "+" { return [] }
        }
        guard let regex = try? NSRegularExpression(pattern: #"'([^']*)'|"([^"]*)""#) else { return [] }
        var values: [String] = []
        for match in regex.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
            var range = match.range(at: 1)
            if range.location == NSNotFound { range = match.range(at: 2) }
            guard range.location != NSNotFound, let swiftRange = Range(range, in: body) else { continue }
            let value = String(body[swiftRange])
            if value.hasPrefix("https://") && !values.contains(value) { values.append(value) }
        }
        return values
    }

    private func fetchPublishJS(from page: String) async -> String {
        guard let url = URL(string: page) else { return "" }
        guard let html = try? await getText(url, accept: "text/html"),
              html.status == 200, !html.text.isEmpty else { return "" }
        let script = Self.publishScriptFromHTML(html.text)
        guard let scriptURL = URL(string: script, relativeTo: url)?.absoluteURL else { return "" }
        guard let js = try? await getText(scriptURL, accept: "application/javascript"),
              js.status == 200 else { return "" }
        return js.text
    }

    public func checkPublishKeywordLines(forced: Bool) async throws -> [String] {
        if !forced, let last = UserDefaults.standard.object(forKey: Self.publishLastCheckKey) as? Date,
           Date().timeIntervalSince(last) < Self.publishCheckInterval {
            return []
        }
        var candidates: [String] = []
        var seen = Set<String>()
        var success = 0
        await withTaskGroup(of: (Bool, [String]).self) { group in
            for page in Self.publishPages {
                group.addTask { [weak self] in
                    guard let self else { return (false, []) }
                    let js = await self.fetchPublishJS(from: page)
                    return (!js.isEmpty, js.isEmpty ? [] : Self.keywordLinesFromPublishJS(js))
                }
            }
            for await (ok, lines) in group {
                if ok { success += 1 }
                for line in lines where seen.insert(line).inserted { candidates.append(line) }
            }
        }
        guard success > 0 else {
            throw HGError.network("两个发布页均读取失败，稍后自动重试。")
        }
        var known = Set(Self.staticMirrorFallbacks)
        known.formUnion(UserDefaults.standard.stringArray(forKey: Self.publishLinesKey) ?? [])
        if !baseURLString.isEmpty { known.insert(baseURLString) }
        let newLines = candidates.filter { !known.contains($0) }
        if !newLines.isEmpty {
            var merged = UserDefaults.standard.stringArray(forKey: Self.publishLinesKey) ?? []
            for line in newLines where !merged.contains(line) { merged.append(line) }
            UserDefaults.standard.set(merged, forKey: Self.publishLinesKey)
            HGLog.write("发布页关键词核对新增线路 \(newLines.count) 条")
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: .huangguoPublishLinesDidUpdate,
                    object: nil,
                    userInfo: ["newLines": newLines]
                )
            }
        }
        UserDefaults.standard.set(Date(), forKey: Self.publishLastCheckKey)
        return newLines
    }

    public var publishKeywordSummaryText: String {
        let last = UserDefaults.standard.object(forKey: Self.publishLastCheckKey) as? Date
        let persisted = UserDefaults.standard.stringArray(forKey: Self.publishLinesKey) ?? []
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        let when = last.map { formatter.string(from: $0) } ?? "未核对"
        return "\(when) · 已发现 \(persisted.count) 条 · 每 24h 自动"
    }

    public func probeExistingLines() async -> [String] {
        let removed = removedLines()
        var candidates: [String] = []
        var seen = Set<String>()
        func append(_ line: String) {
            guard !line.isEmpty, !removed.contains(line), seen.insert(line).inserted else { return }
            candidates.append(line)
        }
        Self.staticMirrorFallbacks.forEach(append)
        (UserDefaults.standard.stringArray(forKey: Self.publishLinesKey) ?? []).forEach(append)
        append(baseURLString)
        let results = await probeLineCandidates(candidates)
        let dead = Set(results.filter { !$0.reachable }.map(\.line))
        return candidates.filter { dead.contains($0) }
    }

    public func removeLines(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        var merged = removedLines()
        for line in lines where !line.isEmpty && !merged.contains(line) { merged.append(line) }
        UserDefaults.standard.set(merged, forKey: Self.removedLinesKey)
        HGLog.write("用户确认删除不可用线路 \(lines.count) 条")
    }

    private func removedLines() -> [String] {
        (UserDefaults.standard.stringArray(forKey: Self.removedLinesKey) ?? []).filter { !$0.isEmpty }
    }

    // MARK: 映射

    private func itemFromCard(_ card: [String: Any]) -> HGItem {
        let identifier = HGValue.trim(card["id"]).isEmpty ? HGValue.trim(card["video_id"]) : HGValue.trim(card["id"])
        let title = HGValue.trim(card["title"]).isEmpty ? "黄果短剧" : HGValue.trim(card["title"])
        var episodes = HGValue.int(card["episode_count"])
        if episodes <= 0 { episodes = HGValue.int(card["total_episodes"]) }
        let cover = HGValue.trim(card["cover"])
        return HGItem(
            id: identifier,
            title: title,
            coverRemote: cover.isEmpty ? "" : resolveCover(cover),
            score: card["score"] == nil ? nil : HGValue.double(card["score"]),
            episodeCount: episodes,
            tags: HGValue.joinTags(card["tags"]),
            synopsis: HGValue.trim(card["description"]),
            isFinished: HGValue.int(card["is_finished"]) == 1,
            releaseDate: HGValue.releaseDate(card["created_at"]),
            durationText: HGValue.durationText(card["duration"])
        )
    }

    private func itemFromPost(_ post: [String: Any]) -> HGItem {
        let identifier = HGValue.trim(post["id"]).isEmpty ? HGValue.trim(post["post_id"]) : HGValue.trim(post["id"])
        let title = HGValue.trim(post["title"])
        let content = HGValue.trim(post["content"]).isEmpty ? HGValue.trim(post["text"]) : HGValue.trim(post["content"])
        return HGItem(
            id: identifier,
            title: title.isEmpty ? "吃瓜帖子" : title,
            coverRemote: postCover(post).isEmpty ? "" : resolveCover(postCover(post)),
            score: nil,
            episodeCount: 0,
            tags: ["吃瓜"],
            synopsis: content,
            isFinished: false,
            releaseDate: "",
            durationText: ""
        )
    }

    private func postCover(_ post: [String: Any]) -> String {
        let keys = ["cover", "poster", "cover_url", "coverUrl", "image", "image_url", "imageUrl",
                    "thumbnail", "thumbnail_url", "thumb", "pic", "pic_url", "images", "image_list",
                    "imageList", "photos", "pictures", "attachments", "media"]
        for key in keys {
            if let value = imageString(post[key], depth: 0), !value.isEmpty { return value }
        }
        var content = HGValue.trim(post["content"])
        if content.isEmpty { content = HGValue.trim(post["text"]) }
        for pattern in [#"<img[^>]+(?:src|data-src)=["']([^"']+)["']"#, #"!\[[^]]*\]\(([^)\s]+)(?:\s+[^)]*)?\)"#] {
            if let value = Self.firstMatch(content, pattern: pattern, group: 1) {
                return value.replacingOccurrences(of: "&amp;", with: "&")
            }
        }
        return ""
    }

    private func commentImages(_ comment: [String: Any]) -> [String] {
        for key in ["images", "pictures", "image_list", "imageList", "attachments", "photos", "media"] {
            let raw = comment[key]
            if let value = imageString(raw, depth: 0), !value.isEmpty {
                if let array = raw as? [Any] {
                    let values = array.compactMap { imageString($0, depth: 1) }
                        .filter { !$0.isEmpty }
                        .map { resolveCover($0) }
                    if !values.isEmpty { return values }
                }
                return [resolveCover(value)]
            }
        }
        return []
    }

    private func imageString(_ value: Any?, depth: Int) -> String? {
        guard depth <= 4 else { return nil }
        let direct = HGValue.trim(value)
        if !direct.isEmpty { return direct }
        if let array = value as? [Any] {
            for entry in array {
                if let found = imageString(entry, depth: depth + 1), !found.isEmpty { return found }
            }
            return nil
        }
        let dictionary = HGValue.dictionary(value)
        guard !dictionary.isEmpty else { return nil }
        let keys = ["url", "src", "path", "image", "image_url", "imageUrl", "cover", "poster",
                    "thumb", "thumbnail", "original", "origin", "large", "medium", "file"]
        for key in keys {
            if let found = imageString(dictionary[key], depth: depth + 1), !found.isEmpty { return found }
        }
        return nil
    }

    // MARK: 纯函数

    public static func cardsFromSSRHTML(_ html: String, ranking: Bool) -> [[String: Any]] {
        guard !html.isEmpty else { return [] }
        let scope: String
        if let main = html.range(of: "<main", options: [.regularExpression, .caseInsensitive]) {
            scope = String(html[main.lowerBound...])
        } else {
            scope = html
        }
        let cardClass = ranking ? "hg-rank-item" : "hg-drama-card"
        let blockPattern = #"<[^>]+class="[^"]*\#(cardClass)[^"]*"[\s\S]*?(?=<[^>]+class="[^"]*\#(cardClass)[^"]*"|</main>|$)"#
        guard let blockRegex = try? NSRegularExpression(pattern: blockPattern) else { return [] }
        let blocks = blockRegex.matches(in: scope, range: NSRange(scope.startIndex..., in: scope))
        var cards: [[String: Any]] = []
        var seen = Set<String>()
        for block in blocks {
            guard let blockRange = Range(block.range, in: scope) else { continue }
            let chunk = String(scope[blockRange])
            guard let identifier = firstMatch(chunk, pattern: #"/(?:video|detail)/(\d+)"#, group: 1),
                  seen.insert(identifier).inserted else { continue }
            var cover = attribute(chunk, name: "data-src")
            if cover.isEmpty || cover.contains("placeholder") { cover = attribute(chunk, name: "src") }
            if cover.contains("placeholder") { cover = "" }
            var title = firstMatch(chunk, pattern: "\(cardClass)__title[^>]*>([\\s\\S]*?)</", group: 1)
                .map(textOnly) ?? ""
            if title.isEmpty { title = attribute(chunk, name: "alt") }
            guard !title.isEmpty else { continue }
            var card: [String: Any] = ["id": identifier, "title": title]
            if !cover.isEmpty { card["cover"] = cover }
            let scoreText = firstMatch(chunk, pattern: "\(cardClass)__score[^>]*>([\\s\\S]*?)</", group: 1)
                .map(textOnly) ?? ""
            if let score = Double(scoreText), score > 0 { card["score"] = score }
            if !ranking {
                let episode = firstMatch(chunk, pattern: "\(cardClass)__episode[^>]*>([\\s\\S]*?)</", group: 1)
                    .map(textOnly) ?? ""
                if !episode.isEmpty {
                    card["episode_count"] = Int(episode.filter(\.isNumber)) ?? 0
                }
            }
            cards.append(card)
        }
        return cards
    }

    public static func briefFromEpisodeTitle(_ title: String) -> String {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let flattened = text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard flattened.count > 18 else { return flattened }
        return String(flattened.prefix(18)) + "…"
    }

    static func percentEncode(_ raw: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    static func healthyVideoFeedData(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let payload = (object["data"] as? [String: Any]) ?? object
        guard let items = payload["items"] as? [Any],
              let pagination = payload["pagination"] as? [String: Any] else { return false }
        for key in ["page", "size", "pages", "total"] {
            guard pagination[key] is NSNumber || pagination[key] is String else { return false }
        }
        for entry in items {
            guard let row = entry as? [String: Any],
                  HGValue.int(row["id"]) > 0,
                  !HGValue.trim(row["title"]).isEmpty else { return false }
        }
        return true
    }

    static func validDNSName(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        let lower = host.lowercased()
        if lower.contains("://") || lower.contains("@") || lower.contains("/")
            || lower.contains(" ") || lower.contains("..") { return false }
        let labels = lower.components(separatedBy: ".")
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard !label.isEmpty, label.count <= 63 else { return false }
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
            guard label.unicodeScalars.allSatisfy({ allowed.contains($0) }),
                  !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
        }
        guard let tld = labels.last,
              !["local", "internal", "localhost", "invalid", "test", "example"].contains(tld) else { return false }
        guard tld.rangeOfCharacter(from: CharacterSet.decimalDigits.inverted) != nil else { return false }
        return true
    }

    // MARK: 正则工具

    private static func nsRange(of pattern: String, in text: String) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return Range(match.range, in: text)
    }

    static func firstMatch(_ text: String, pattern: String, group: Int) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > group,
              let range = Range(match.range(at: group), in: text) else { return nil }
        return String(text[range])
    }

    private static func attribute(_ tag: String, name: String) -> String {
        firstMatch(tag, pattern: #"\#(name)="([^"]*)""#, group: 1) ?? ""
    }

    private static func textOnly(_ html: String) -> String {
        let stripped = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let collapsed = stripped.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripLineComments(_ text: String) -> String {
        var result: [String] = []
        for rawLine in text.components(separatedBy: "\n") {
            var quotes = 0
            var cut: String.Index?
            var index = rawLine.startIndex
            while index < rawLine.endIndex {
                let char = rawLine[index]
                if char == "'" || char == "\"" { quotes += 1 }
                if char == "/", quotes % 2 == 0 {
                    let next = rawLine.index(after: index)
                    if next < rawLine.endIndex, rawLine[next] == "/" {
                        cut = index
                        break
                    }
                }
                index = rawLine.index(after: index)
            }
            result.append(cut.map { String(rawLine[..<$0]) } ?? rawLine)
        }
        return result.joined(separator: "\n")
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}