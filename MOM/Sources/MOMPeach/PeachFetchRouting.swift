import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - 代理端点（对齐 Scrapling ProxyRotator 的 URL / 鉴权 / 错误判定思路）

public struct PeachProxyEndpoint: Codable, Hashable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int
    public let username: String?
    public let password: String?
    public let rawValue: String

    public init?(urlString: String) {
        var input = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }
        if !input.contains("://") { input = "http://" + input }
        guard let components = URLComponents(string: input),
              let rawHost = components.host, !rawHost.isEmpty else { return nil }
        let normalizedScheme: String
        switch (components.scheme ?? "http").lowercased() {
        case "http": normalizedScheme = "http"
        case "https": normalizedScheme = "https"
        case "socks", "socks5", "socks5h": normalizedScheme = "socks5"
        default: return nil
        }
        let resolvedPort: Int
        if let explicitPort = components.port {
            resolvedPort = explicitPort
        } else {
            switch normalizedScheme {
            case "https": resolvedPort = 443
            case "socks5": resolvedPort = 1080
            default: resolvedPort = 80
            }
        }
        guard resolvedPort > 0, resolvedPort <= 65535 else { return nil }
        self.scheme = normalizedScheme
        self.host = rawHost.lowercased()
        self.port = resolvedPort
        self.username = components.user?.removingPercentEncoding ?? components.user
        self.password = components.password?.removingPercentEncoding ?? components.password
        self.rawValue = input
    }

    public init(scheme: String, host: String, port: Int, username: String? = nil, password: String? = nil) {
        let normalizedScheme: String
        switch scheme.lowercased() {
        case "https": normalizedScheme = "https"
        case "socks", "socks5", "socks5h": normalizedScheme = "socks5"
        default: normalizedScheme = "http"
        }
        self.scheme = normalizedScheme
        self.host = host.lowercased()
        self.port = port
        self.username = username
        self.password = password
        if let username, !username.isEmpty {
            let auth = password.map { "\(username):\($0)" } ?? username
            self.rawValue = "\(normalizedScheme)://\(auth)@\(self.host):\(port)"
        } else {
            self.rawValue = "\(normalizedScheme)://\(self.host):\(port)"
        }
    }

    public var key: String {
        let auth = username.map { "\($0)|" } ?? ""
        return "\(scheme)://\(auth)\(host):\(port)"
    }

    /// 日志/报告展示名：永远不暴露密码。
    public var displayName: String {
        "\(scheme)://\(host):\(port)"
    }

    public var requiresAuthentication: Bool {
        !(username ?? "").isEmpty
    }

    public var proxyDictionary: [AnyHashable: Any] {
        switch scheme {
        case "socks5":
            return [
                AnyHashable("SOCKSEnable"): 1,
                AnyHashable("SOCKSProxy"): host,
                AnyHashable("SOCKSPort"): port,
            ]
        default:
            return [
                AnyHashable("HTTPEnable"): 1,
                AnyHashable("HTTPProxy"): host,
                AnyHashable("HTTPPort"): port,
                AnyHashable("HTTPSEnable"): 1,
                AnyHashable("HTTPSProxy"): host,
                AnyHashable("HTTPSPort"): port,
            ]
        }
    }
}

// MARK: - 代理错误识别（对齐 Scrapling _PROXY_ERROR_INDICATORS）

public enum PeachProxyErrorDetector {
    private static let indicators: [String] = [
        "net::err_proxy",
        "net::err_tunnel",
        "tunnel connection failed",
        "proxy tunnel",
        "proxy connection",
        "proxy authentication",
        "connection refused",
        "connection reset",
        "connection timed out",
        "failed to connect",
        "could not resolve proxy",
        "cannot connect to host",
        "could not connect to the server",
    ]

    public static func isProxyFailure(_ error: Error) -> Bool {
        isProxyFailure(message: error.localizedDescription)
    }

    public static func isProxyFailure(message: String) -> Bool {
        let lower = message.lowercased()
        return indicators.contains(where: { lower.contains($0) })
    }
}

// MARK: - 代理轮换策略（对齐 Scrapling ProxyRotator：轮询 / 随机 / 按域名粘性 / 显式覆盖）

public enum PeachProxyRotationStrategy: Sendable, Equatable {
    case roundRobin
    case random
    case stickyByDomain(ttl: TimeInterval)
}

public struct PeachProxySnapshot: Equatable, Sendable {
    public let endpoint: PeachProxyEndpoint
    public let consecutiveFailures: Int
    public let cooldownUntil: TimeInterval
    public let successes: Int
    public let failures: Int
    public let uses: Int
    public let isCoolingDown: Bool
    public let averageLatency: TimeInterval?
}

/// 线程安全代理池：轮询 / 随机 / 按域名粘性 / 显式域名覆盖、失败冷却与退避、
/// 全部冷却时 fail-open、成功延迟 EWMA 与主动健康探测。
public final class PeachProxyPool: @unchecked Sendable {
    private struct State {
        let endpoint: PeachProxyEndpoint
        var consecutiveFailures = 0
        var cooldownUntil: TimeInterval = 0
        var successes = 0
        var failures = 0
        var uses = 0
        var averageLatency: TimeInterval?
    }

    private struct DomainPin {
        let endpointKey: String
        let expiresAt: TimeInterval
        let isOverride: Bool
    }

    public let failureCooldown: TimeInterval
    public let failureThreshold: Int
    public let cooldownCap: TimeInterval
    public let rotationStrategy: PeachProxyRotationStrategy
    private let lock = PeachLock()
    private var states: [State]
    private var cursor = 0
    private var pins: [String: DomainPin] = [:]
    private var randomState: UInt64 = 0x9E3779B97F4A7C15

    public init(
        endpoints: [PeachProxyEndpoint],
        failureCooldown: TimeInterval = 30,
        failureThreshold: Int = 2,
        cooldownCap: TimeInterval = 300,
        strategy: PeachProxyRotationStrategy = .roundRobin,
        randomSeed: UInt64 = 0x9E3779B97F4A7C15
    ) {
        self.failureCooldown = max(0.001, failureCooldown)
        self.failureThreshold = max(1, failureThreshold)
        self.cooldownCap = max(self.failureCooldown, cooldownCap)
        self.rotationStrategy = strategy
        self.randomState = randomSeed == 0 ? 0x9E3779B97F4A7C15 : randomSeed
        var seen = Set<String>()
        var unique: [State] = []
        for endpoint in endpoints where seen.insert(endpoint.key).inserted {
            unique.append(State(endpoint: endpoint))
        }
        self.states = unique
    }

    public convenience init?(
        urlStrings: [String],
        failureCooldown: TimeInterval = 30,
        failureThreshold: Int = 2,
        cooldownCap: TimeInterval = 300,
        strategy: PeachProxyRotationStrategy = .roundRobin,
        randomSeed: UInt64 = 0x9E3779B97F4A7C15
    ) {
        let endpoints = urlStrings.compactMap { PeachProxyEndpoint(urlString: $0) }
        guard !endpoints.isEmpty else { return nil }
        self.init(
            endpoints: endpoints,
            failureCooldown: failureCooldown,
            failureThreshold: failureThreshold,
            cooldownCap: cooldownCap,
            strategy: strategy,
            randomSeed: randomSeed
        )
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return states.count
    }

    public var isEmpty: Bool { count == 0 }

    public var endpoints: [PeachProxyEndpoint] {
        lock.lock()
        defer { lock.unlock() }
        return states.map(\.endpoint)
    }

    private func normalizeDomain(_ domain: String?) -> String? {
        guard let domain else { return nil }
        var value = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        return value.isEmpty ? nil : value
    }

    private func nextRandomLocked() -> UInt64 {
        var x = randomState
        x ^= x << 13
        x ^= x >> 7
        x ^= x << 17
        randomState = x == 0 ? 0x9E3779B97F4A7C15 : x
        return randomState
    }

    private func earliestCooldownIndexLocked() -> Int? {
        states.indices.min { lhs, rhs in
            if states[lhs].cooldownUntil != states[rhs].cooldownUntil {
                return states[lhs].cooldownUntil < states[rhs].cooldownUntil
            }
            return lhs < rhs
        }
    }

    private func index(ofKey key: String) -> Int? {
        states.firstIndex(where: { $0.endpoint.key == key })
    }

    /// 选下一个可用代理；`domain` 用于按域名粘性与显式覆盖。
    public func next(forDomain domain: String? = nil, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> PeachProxyEndpoint? {
        lock.lock()
        defer { lock.unlock() }
        guard !states.isEmpty else { return nil }
        let normalized = normalizeDomain(domain)
        let total = states.count

        if let normalized, let pin = pins[normalized] {
            if pin.expiresAt > now, let pinnedIndex = index(ofKey: pin.endpointKey), states[pinnedIndex].cooldownUntil <= now {
                cursor = (pinnedIndex + 1) % total
                states[pinnedIndex].uses += 1
                return states[pinnedIndex].endpoint
            }
            if pin.isOverride || pin.expiresAt <= now || (states.first(where: { $0.endpoint.key == pin.endpointKey })?.cooldownUntil ?? 0) > now {
                pins.removeValue(forKey: normalized)
            }
        }

        let selected: Int?
        switch rotationStrategy {
        case .random:
            var healthy: [Int] = []
            for idx in states.indices where states[idx].cooldownUntil <= now { healthy.append(idx) }
            if healthy.isEmpty {
                selected = earliestCooldownIndexLocked()
            } else {
                selected = healthy[Int(nextRandomLocked() % UInt64(healthy.count))]
            }
        case .stickyByDomain(let ttl):
            var stickyIndex: Int?
            if normalized != nil {
                for offset in 0..<total {
                    let idx = (cursor + offset) % total
                    if states[idx].cooldownUntil <= now {
                        stickyIndex = idx
                        break
                    }
                }
            }
            if let stickyIndex {
                selected = stickyIndex
                if let normalized {
                    pins[normalized] = DomainPin(
                        endpointKey: states[stickyIndex].endpoint.key,
                        expiresAt: now + max(0.001, ttl),
                        isOverride: false
                    )
                }
            } else {
                selected = earliestCooldownIndexLocked()
            }
        case .roundRobin:
            var found: Int?
            for offset in 0..<total {
                let idx = (cursor + offset) % total
                if states[idx].cooldownUntil <= now {
                    found = idx
                    break
                }
            }
            selected = found ?? earliestCooldownIndexLocked()
        }

        guard let index = selected else { return nil }
        cursor = (index + 1) % total
        states[index].uses += 1
        return states[index].endpoint
    }

    /// 兼容旧调用：无域名轮询。
    public func next(now: TimeInterval) -> PeachProxyEndpoint? {
        next(forDomain: nil, now: now)
    }

    /// 为指定域名显式覆盖代理（per-request override）。
    @discardableResult
    public func override(forDomain domain: String, endpoint: PeachProxyEndpoint, ttl: TimeInterval = 300, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let normalized = normalizeDomain(domain) else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard states.contains(where: { $0.endpoint.key == endpoint.key }) else { return false }
        pins[normalized] = DomainPin(endpointKey: endpoint.key, expiresAt: now + max(0.001, ttl), isOverride: true)
        return true
    }

    public func clearOverride(forDomain domain: String) {
        guard let normalized = normalizeDomain(domain) else { return }
        lock.lock()
        pins.removeValue(forKey: normalized)
        lock.unlock()
    }

    public func pinnedEndpoint(forDomain domain: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> PeachProxyEndpoint? {
        guard let normalized = normalizeDomain(domain) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let pin = pins[normalized], pin.expiresAt > now, let idx = index(ofKey: pin.endpointKey) else { return nil }
        return states[idx].endpoint
    }

    public func recordSuccess(_ endpoint: PeachProxyEndpoint, latency: TimeInterval? = nil, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        _ = now
        lock.lock()
        defer { lock.unlock() }
        guard let index = states.firstIndex(where: { $0.endpoint.key == endpoint.key }) else { return }
        states[index].successes += 1
        states[index].consecutiveFailures = 0
        states[index].cooldownUntil = 0
        if let latency, latency.isFinite, latency >= 0 {
            if let old = states[index].averageLatency {
                states[index].averageLatency = old * 0.7 + latency * 0.3
            } else {
                states[index].averageLatency = latency
            }
        }
    }

    @discardableResult
    public func recordFailure(_ endpoint: PeachProxyEndpoint, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        guard let index = states.firstIndex(where: { $0.endpoint.key == endpoint.key }) else { return 0 }
        states[index].failures += 1
        states[index].consecutiveFailures += 1
        guard states[index].consecutiveFailures >= failureThreshold else { return 0 }
        let exponent = min(states[index].consecutiveFailures - failureThreshold, 4)
        let duration = min(failureCooldown * pow(2, Double(exponent)), cooldownCap)
        states[index].cooldownUntil = now + duration
        return duration
    }

    public func recordHealthCheck(_ endpoint: PeachProxyEndpoint, healthy: Bool, latency: TimeInterval? = nil, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if healthy {
            recordSuccess(endpoint, latency: latency, now: now)
        } else {
            _ = recordFailure(endpoint, now: now)
        }
    }

    public func reset(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        defer { lock.unlock() }
        cursor = 0
        pins.removeAll()
        for index in states.indices {
            states[index].consecutiveFailures = 0
            states[index].cooldownUntil = now
            states[index].successes = 0
            states[index].failures = 0
            states[index].uses = 0
            states[index].averageLatency = nil
        }
    }

    public func snapshot(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [PeachProxySnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return states.map { state in
            PeachProxySnapshot(
                endpoint: state.endpoint,
                consecutiveFailures: state.consecutiveFailures,
                cooldownUntil: state.cooldownUntil,
                successes: state.successes,
                failures: state.failures,
                uses: state.uses,
                isCoolingDown: state.cooldownUntil > now,
                averageLatency: state.averageLatency
            )
        }
    }

    /// 加载顺序：MOM_HTTP_PROXIES 环境变量（逗号/换行/分号分隔）优先，其次 JSON 配置文件。
    /// 配置格式支持 `["http://...","socks5://..."]` 或 `{"proxies":["http://..."]}`。
    public static func load(
        fileURL: URL?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        failureCooldown: TimeInterval = 30,
        failureThreshold: Int = 2,
        cooldownCap: TimeInterval = 300,
        strategy: PeachProxyRotationStrategy = .roundRobin
    ) -> PeachProxyPool? {
        if let raw = environment["MOM_HTTP_PROXIES"], !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parts = raw.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline }).map(String.init)
            if let pool = PeachProxyPool(
                urlStrings: parts,
                failureCooldown: failureCooldown,
                failureThreshold: failureThreshold,
                cooldownCap: cooldownCap,
                strategy: strategy
            ) { return pool }
        }
        guard let fileURL, let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
        let strings: [String]
        if let array = try? JSONDecoder().decode([String].self, from: data) {
            strings = array
        } else if let object = try? JSONDecoder().decode([String: [String]].self, from: data), let proxies = object["proxies"] {
            strings = proxies
        } else {
            return nil
        }
        return PeachProxyPool(
            urlStrings: strings,
            failureCooldown: failureCooldown,
            failureThreshold: failureThreshold,
            cooldownCap: cooldownCap,
            strategy: strategy
        )
    }
}

// MARK: - 主动健康探测

public struct PeachProxyProbeResult: Equatable, Sendable {
    public let endpoint: PeachProxyEndpoint
    public let healthy: Bool
    public let latency: TimeInterval
}

public final class PeachProxyHealthProbe: @unchecked Sendable {
    public typealias Check = @Sendable (PeachProxyEndpoint) async -> (healthy: Bool, latency: TimeInterval)

    public let check: Check

    public init(check: @escaping Check) {
        self.check = check
    }

    public func probeAll(pool: PeachProxyPool) async -> [PeachProxyProbeResult] {
        var results: [PeachProxyProbeResult] = []
        for endpoint in pool.endpoints {
            let outcome = await check(endpoint)
            pool.recordHealthCheck(endpoint, healthy: outcome.healthy, latency: outcome.latency)
            results.append(PeachProxyProbeResult(endpoint: endpoint, healthy: outcome.healthy, latency: outcome.latency))
        }
        return results
    }
}

// MARK: - URLSession 代理会话与代理鉴权

public final class PeachProxySessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let username: String
    private let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == "NSURLAuthenticationMethodHTTPProxyAuthentication" {
            let credential = URLCredential(user: username, password: password, persistence: .forSession)
            completionHandler(.useCredential, credential)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

public enum PeachProxySessionBuilder {
    public static func makeSession(endpoint: PeachProxyEndpoint, baseConfiguration: URLSessionConfiguration? = nil) -> URLSession {
        let config: URLSessionConfiguration
        if let baseConfiguration {
            config = baseConfiguration
        } else {
            config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 35
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.httpMaximumConnectionsPerHost = 8
        }
        config.connectionProxyDictionary = endpoint.proxyDictionary
        if endpoint.requiresAuthentication {
            let delegate = PeachProxySessionDelegate(username: endpoint.username ?? "", password: endpoint.password ?? "")
            return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        }
        return URLSession(configuration: config)
    }
}

// MARK: - 浏览器请求头画像（桌面 Chrome 一致画像；TLS 见 PeachTLSFingerprint）

public struct PeachBrowserProfile: Sendable, Equatable {
    public let userAgent: String
    public let accept: String
    public let acceptLanguage: String
    public let clientHintBrands: String
    public let clientHintMobile: String
    public let clientHintPlatform: String

    public static let desktop = PeachBrowserProfile(
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
        accept: "text/html,application/xhtml+xml,application/xml;q=0.9,application/json;q=0.8,*/*;q=0.7",
        acceptLanguage: "zh-CN,zh;q=0.9,en;q=0.8,ja;q=0.7",
        clientHintBrands: "\"Chromium\";v=\"124\", \"Google Chrome\";v=\"124\", \"Not-A.Brand\";v=\"99\"",
        clientHintMobile: "?0",
        clientHintPlatform: "\"macOS\""
    )

    public static let mobile = PeachBrowserProfile(
        userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
        accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        acceptLanguage: "zh-CN,zh;q=0.9,en;q=0.8",
        clientHintBrands: "",
        clientHintMobile: "?1",
        clientHintPlatform: "\"iOS\""
    )

    public init(
        userAgent: String,
        accept: String,
        acceptLanguage: String,
        clientHintBrands: String,
        clientHintMobile: String,
        clientHintPlatform: String
    ) {
        self.userAgent = userAgent
        self.accept = accept
        self.acceptLanguage = acceptLanguage
        self.clientHintBrands = clientHintBrands
        self.clientHintMobile = clientHintMobile
        self.clientHintPlatform = clientHintPlatform
    }

    /// 构造本次请求的默认浏览器头；显式 headers 由调用方在其后覆盖。
    public func headers(method: String, explicitHeaders: [String: String] = [:]) -> [String: String] {
        let methodUpper = method.uppercased()
        let isNavigation = (methodUpper == "GET" || methodUpper == "HEAD")
            && !(PeachHTTPHeaders.value("Accept", in: explicitHeaders)?.lowercased().contains("json") ?? false)
        var result: [String: String] = [
            "User-Agent": userAgent,
            "Accept": accept,
            "Accept-Language": acceptLanguage,
            "Upgrade-Insecure-Requests": "1",
            "Sec-Fetch-Dest": isNavigation ? "document" : "empty",
            "Sec-Fetch-Mode": isNavigation ? "navigate" : "cors",
            "Sec-Fetch-Site": isNavigation ? "none" : "same-origin",
        ]
        if isNavigation {
            result["Sec-Fetch-User"] = "?1"
        }
        if !clientHintBrands.isEmpty {
            result["sec-ch-ua"] = clientHintBrands
            result["sec-ch-ua-mobile"] = clientHintMobile
            result["sec-ch-ua-platform"] = clientHintPlatform
        }
        return result
    }
}