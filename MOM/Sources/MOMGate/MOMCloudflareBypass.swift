import Foundation
import Combine
import WebKit
import MOMDesign

// MARK: - 过门状态

public enum MOMGateRunState: String, Sendable {
    case idle
    case checking
    case solving
    case passed
    case failed
    case manual
}

public struct MOMGateStatus: Sendable, Equatable {
    public var host: String
    public var state: MOMGateRunState
    public var reason: MOMGateFailureReason
    public var message: String
    public var updatedAt: Date

    public init(host: String, state: MOMGateRunState, reason: MOMGateFailureReason = .none, message: String = "", updatedAt: Date = Date()) {
        self.host = host
        self.state = state
        self.reason = reason
        self.message = message
        self.updatedAt = updatedAt
    }
}

// MARK: - Cloudflare 过门协调器

/// 5.1 PeachCloudflareBypass 的独立能力层：
/// 挑战识别、按 host 过门、同 host 请求合并、隐藏浏览器通道、Turnstile 自动点击、
/// 12h 凭据复用、失败分型、可见人工验证兜底。
@MainActor
public final class MOMCloudflareBypass: ObservableObject {
    public static let shared = MOMCloudflareBypass()

    @Published public private(set) var statuses: [String: MOMGateStatus] = [:]

    private var sessions: [String: MOMGateWebSession] = [:]
    private var passTasks: [String: Task<Bool, Never>] = [:]
    private var sessionAccessOrder: [String] = []
    private let maxSessions = 4

    private init() {}

    public func status(forHost host: String) -> MOMGateStatus {
        let key = host.lowercased()
        if let status = statuses[key] { return status }
        if MOMGateCredentialVault.shared.isValid(host: key) {
            let remaining = Int(MOMGateCredentialVault.shared.remainingSeconds(host: key) / 60)
            return MOMGateStatus(host: key, state: .passed, message: "凭据有效，剩余 \(remaining) 分钟")
        }
        let profile = MOMGateProfile.profile(forHost: key)
        if profile.skipAutomaticPass {
            return MOMGateStatus(host: key, state: .passed, reason: .noChallenge, message: "直连源 · 未启用自动过门")
        }
        return MOMGateStatus(host: key, state: .idle, message: "尚未过门")
    }

    public func setStatus(_ status: MOMGateStatus) {
        statuses[status.host] = status
    }

    // MARK: 会话

    public func session(forHost host: String) throws -> MOMGateWebSession {
        let key = host.lowercased()
        if let existing = sessions[key] {
            touch(key)
            return existing
        }
        let session = try MOMGateWebSession(host: key, profile: MOMGateProfile.profile(forHost: key))
        sessions[key] = session
        touch(key)
        evictIfNeeded()
        return session
    }

    private func touch(_ key: String) {
        sessionAccessOrder.removeAll { $0 == key }
        sessionAccessOrder.append(key)
    }

    private func evictIfNeeded() {
        while sessions.count > maxSessions, let oldest = sessionAccessOrder.first {
            sessionAccessOrder.removeFirst()
            if oldest == "javranking.cc" || oldest == "javplaypro.cc" {
                touch(oldest)
                // 保留核心站点会话，淘汰下一个非核心会话。
                if let other = sessionAccessOrder.first(where: { $0 != "javranking.cc" && $0 != "javplaypro.cc" && $0 != oldest }) {
                    sessions.removeValue(forKey: other)?.destroy()
                    sessionAccessOrder.removeAll { $0 == other }
                }
            } else {
                sessions.removeValue(forKey: oldest)?.destroy()
            }
        }
    }

    public func dropSession(host: String) {
        let key = host.lowercased()
        sessions.removeValue(forKey: key)?.destroy()
        sessionAccessOrder.removeAll { $0 == key }
    }

    /// 扫描/刮削开始或应用退后台时，销毁全部隐藏 WKWebView，避免多张页面脚本常驻抢占主线程/内存。
    public func dropAllSessions() {
        let keys = Array(sessions.keys)
        for key in keys {
            sessions.removeValue(forKey: key)?.destroy()
        }
        sessionAccessOrder.removeAll()
    }

    /// 取消所有自动过门任务，并立刻关闭对应隐藏浏览器会话。
    public func cancelAllPasses() {
        let tasks = Array(passTasks.values)
        passTasks.removeAll()
        for task in tasks { task.cancel() }
    }

    // MARK: 过门入口

    /// 仅年龄门的站点不强制要求 cf_clearance：确认年龄门并拿到页面后即保存 12 小时会话，
    /// 冷启动再次触发时直接复用，不重复弹验证。
    private static let ageGateOnlyHosts: [String] = ["javranking.cc", "javplaypro.cc"]

    private static func isAgeGateOnlyHost(_ host: String) -> Bool {
        ageGateOnlyHosts.contains { MOMGateProfile.hostMatches(host, pattern: $0) }
    }

    /// 同 host 并发请求合并成一次过门；成功只代表拿到了有效凭据，不伪造内容。
    public func ensurePass(host: String, sourceURL: URL? = nil) async -> Bool {
        let key = host.lowercased()
        guard !key.isEmpty else { return false }
        let profile = MOMGateProfile.profile(forHost: key)
        if profile.skipAutomaticPass { return true }
        if let credential = MOMGateCredentialVault.shared.credential(forHost: key), credential.isValid {
            let clearanceSatisfied = !profile.requiresVisibleWebView || credential.hasClearance || Self.isAgeGateOnlyHost(key)
            if clearanceSatisfied {
                setStatus(MOMGateStatus(host: key, state: .passed, message: "复用 12 小时凭据"))
                return true
            }
        }
        if let running = passTasks[key] {
            return await running.value
        }
        MOMRuntimeLog.log("[Gate] 开始过门 host=\(key)")
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            return await self.performPass(host: key, sourceURL: sourceURL, profile: profile)
        }
        passTasks[key] = task
        let result = await task.value
        passTasks.removeValue(forKey: key)
        MOMRuntimeLog.log("[Gate] 过门结束 host=\(key) success=\(result)")
        return result
    }

    private func performPass(host: String, sourceURL: URL?, profile: MOMGateProfile) async -> Bool {
        // 自动过门完成/失败/中止后都销毁隐藏 WKWebView：凭据已进 Vault，页面脚本没有继续常驻的理由。
        defer { self.dropSession(host: host) }
        if MOMBackgroundWorkGovernor.shared.isHeavyWorkActive || Task.isCancelled {
            setStatus(MOMGateStatus(host: host, state: .idle, message: "扫描/刮削占用中，后台过门已暂停"))
            MOMRuntimeLog.log("[Gate] 自动过门中止 host=\(host) 原因=扫描/重任务占用")
            return false
        }
        let url = sourceURL ?? URL(string: "https://\(host)/") ?? URL(string: "https://\(host)")
        guard let url else {
            setStatus(MOMGateStatus(host: host, state: .failed, reason: .noCredential, message: "无法生成验证地址"))
            return false
        }
        setStatus(MOMGateStatus(host: host, state: .solving, message: "正在通过浏览器通道自动过门…"))
        do {
            let session = try session(forHost: host)
            var lastError: Error?
            do {
                setStatus(MOMGateStatus(host: host, state: .solving, message: "浏览器通道打开站点并自动处理 Turnstile…"))
                let document = try await session.loadDocument(url: url, timeout: profile.timeout)
                let credential = MOMGateCredentialVault.shared.credential(forHost: host)
                if profile.requiresVisibleWebView && !(credential?.hasClearance ?? false) && document.html.count <= 500 {
                    throw MOMGateError.contentNotRecovered(host: host)
                }
                setStatus(MOMGateStatus(host: host, state: .passed, message: "自动过门成功，凭据已保存 12 小时"))
                MOMRuntimeLog.log("[Gate] 自动过门成功 host=\(host) htmlBytes=\(document.html.count)")
                return true
            } catch {
                lastError = error
            }
            if Task.isCancelled || MOMBackgroundWorkGovernor.shared.isHeavyWorkActive || (lastError as? CancellationError) != nil {
                setStatus(MOMGateStatus(host: host, state: .idle, message: "扫描/刮削占用中，后台过门已暂停"))
                MOMRuntimeLog.log("[Gate] 自动过门中止 host=\(host) 原因=扫描/重任务占用")
                return false
            }
            let message = lastError?.localizedDescription ?? "站点验证未通过"
            let reason = Self.failureReason(for: lastError)
            setStatus(MOMGateStatus(host: host, state: .manual, reason: reason, message: message))
            MOMRuntimeLog.log("[Gate] 自动过门未通过 host=\(host) error=\(message)")
            return false
        } catch {
            if Task.isCancelled || MOMBackgroundWorkGovernor.shared.isHeavyWorkActive || error is CancellationError {
                setStatus(MOMGateStatus(host: host, state: .idle, message: "扫描/刮削占用中，后台过门已暂停"))
                MOMRuntimeLog.log("[Gate] 自动过门中止 host=\(host) 原因=扫描/重任务占用")
                return false
            }
            setStatus(MOMGateStatus(host: host, state: .failed, reason: Self.failureReason(for: error), message: error.localizedDescription))
            return false
        }
    }

    private static func failureReason(for error: Error?) -> MOMGateFailureReason {
        guard let error else { return .contentNotRecovered }
        if let gate = error as? MOMGateError {
            switch gate {
            case .challenge: return .contentNotRecovered
            case .firewallBlocked: return .rejected
            case .timeout: return .solveTimeout
            case .noHostWindow: return .noHostWindow
            case .noCredential: return .noCredential
            case .contentNotRecovered: return .contentNotRecovered
            default: return .none
            }
        }
        return .none
    }

    // MARK: 隐藏浏览器通道读取（挑战自动过门 + 重试一次）

    public func loadDocument(url: URL, timeout: TimeInterval? = nil) async throws -> MOMBrowserDocument {
        let host = url.host?.lowercased() ?? ""
        guard !host.isEmpty else { throw MOMGateError.network("地址缺少 host") }
        if MOMGateProfile.shouldSkipAutomaticPass(host: host) {
            // 免自动过门站点仍可走浏览器通道，但不预跑整页过门。
        }
        let session = try session(forHost: host)
        do {
            return try await session.loadDocument(url: url, timeout: timeout)
        } catch MOMGateError.challenge(let h) {
            let passed = await ensurePass(host: h, sourceURL: url)
            guard passed else { throw MOMGateError.challenge(host: h) }
            return try await session.loadDocument(url: url, timeout: timeout)
        }
    }

    /// Hub 等逐页源使用的隔离抓取：每个请求使用独立非持久 WKWebView，
    /// 避免前一次首页导航留下的 Cookie/Referer 触发 Cloudflare 二次挑战。
    public func loadFreshDocument(url: URL, timeout: TimeInterval? = nil) async throws -> MOMBrowserDocument {
        let host = url.host?.lowercased() ?? ""
        guard !host.isEmpty else { throw MOMGateError.network("地址缺少 host") }
        let profile = MOMGateProfile.profile(forHost: host)
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let session = try MOMGateWebSession(host: host, profile: profile, ephemeral: true)
                defer { session.destroy() }
                return try await session.loadDocument(url: url, timeout: timeout ?? profile.timeout)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as MOMGateError {
                if case .heavyWorkPaused = error { throw error }
                lastError = error
                if attempt == 0 { try await Task.sleep(nanoseconds: 600_000_000) }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
                if attempt == 0 { try await Task.sleep(nanoseconds: 600_000_000) }
            }
        }
        throw lastError ?? MOMGateError.contentNotRecovered(host: host)
    }

    public func fetchJSON(url: URL, timeout: TimeInterval = 40) async throws -> Data {
        let host = url.host?.lowercased() ?? ""
        guard !host.isEmpty else { throw MOMGateError.network("地址缺少 host") }
        let session = try session(forHost: host)
        do {
            return try await session.fetchJSON(url: url, timeout: timeout)
        } catch MOMGateError.challenge(let h) {
            let passed = await ensurePass(host: h, sourceURL: url)
            guard passed else { throw MOMGateError.challenge(host: h) }
            return try await session.fetchJSON(url: url, timeout: timeout)
        }
    }
}

// MARK: - 对外浏览器取数入口

public final class MOMBrowserFetcher {
    public static let shared = MOMBrowserFetcher()
    private init() {}

    @MainActor
    public func loadHTML(url: URL, timeout: TimeInterval? = nil) async throws -> String {
        try await MOMCloudflareBypass.shared.loadDocument(url: url, timeout: timeout).html
    }

    @MainActor
    public func loadDocument(url: URL, timeout: TimeInterval? = nil) async throws -> MOMBrowserDocument {
        try await MOMCloudflareBypass.shared.loadDocument(url: url, timeout: timeout)
    }

    @MainActor
    public func loadFreshHTML(url: URL, timeout: TimeInterval? = nil) async throws -> String {
        try await MOMCloudflareBypass.shared.loadFreshDocument(url: url, timeout: timeout).html
    }

    @MainActor
    public func fetchJSON(url: URL, timeout: TimeInterval = 40) async throws -> Data {
        try await MOMCloudflareBypass.shared.fetchJSON(url: url, timeout: timeout)
    }
}

// MARK: - 直连请求（免自动过门 host / 小接口；仍统一真实 Safari UA 与 Vault Cookie）

public enum MOMDirectHTTP {
    public static func fetchData(
        url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 25
    ) async throws -> (Data, HTTPURLResponse) {
        let host = url.host?.lowercased() ?? ""
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = timeout
        request.httpMethod = "GET"
        let baseHeaders = MOMBrowserIdentity.headers(host: host, referer: nil)
        for (key, value) in baseHeaders { request.setValue(value, forHTTPHeaderField: key) }
        if let cookie = await MOMGateCredentialVault.shared.cookieHeader(forHost: host), !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 8
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 4
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw MOMGateError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw MOMGateError.network("无 HTTP 响应")
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        let responseHeaders = MOMCloudflareDetector.headers(from: http)
        if MOMCloudflareDetector.looksLikeWAFBlock(status: http.statusCode, headers: responseHeaders, body: body) {
            throw MOMGateError.firewallBlocked(host: host)
        }
        if MOMCloudflareDetector.looksLikeChallenge(status: http.statusCode, headers: responseHeaders, body: body) {
            throw MOMGateError.challenge(host: host)
        }
        guard (200...299).contains(http.statusCode) else {
            throw MOMGateError.http(status: http.statusCode, host: host)
        }
        return (data, http)
    }

    public static func fetchText(
        url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 25
    ) async throws -> String {
        let (data, _) = try await fetchData(url: url, headers: headers, timeout: timeout)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .unicode) else {
            throw MOMGateError.contentNotRecovered(host: url.host ?? "")
        }
        return text
    }
}