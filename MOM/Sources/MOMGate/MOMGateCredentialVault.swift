import Foundation
import Combine
import WebKit

// MARK: - 凭据模型（Cookie + UA，12 小时有效）

public struct MOMGateStoredCookie: Codable, Sendable, Equatable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expiresAt: TimeInterval?
    public var isSecure: Bool
    public var isHTTPOnly: Bool

    public init(cookie: HTTPCookie) {
        self.name = cookie.name
        self.value = cookie.value
        self.domain = cookie.domain
        self.path = cookie.path.isEmpty ? "/" : cookie.path
        self.expiresAt = cookie.expiresDate?.timeIntervalSince1970
        self.isSecure = cookie.isSecure
        self.isHTTPOnly = cookie.isHTTPOnly
    }

    public init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expiresAt: TimeInterval? = nil,
        isSecure: Bool = true,
        isHTTPOnly: Bool = false
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresAt = expiresAt
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
    }

    public var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt <= Date().timeIntervalSince1970
    }

    public func httpCookie() -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path,
        ]
        if let expiresAt {
            properties[.expires] = Date(timeIntervalSince1970: expiresAt)
        }
        if isSecure { properties[.secure] = "TRUE" }
        if isHTTPOnly { properties[.comment] = "HttpOnly" }
        return HTTPCookie(properties: properties)
    }
}

public struct MOMGateCredential: Codable, Sendable, Equatable {
    public var host: String
    public var userAgent: String
    public var cookies: [MOMGateStoredCookie]
    public var savedAt: TimeInterval
    public var expiresAt: TimeInterval

    public var isValid: Bool {
        expiresAt > Date().timeIntervalSince1970
    }

    public var remainingSeconds: TimeInterval {
        max(0, expiresAt - Date().timeIntervalSince1970)
    }

    public var cookieHeader: String {
        let alive = cookies.filter { !$0.isExpired }
        return alive.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    public var hasClearance: Bool {
        cookies.contains { $0.name == "cf_clearance" && !$0.isExpired && !$0.value.isEmpty }
    }
}

// MARK: - 过门凭据库

/// 按 host 保存 Cookie + UA，默认 12 小时 TTL。
/// 写入同时服务隐藏/可见 WKWebView（WKWebsiteDataStore.default）与直连请求（显式 Cookie 头）。
@MainActor
public final class MOMGateCredentialVault: ObservableObject {
    public static let shared = MOMGateCredentialVault()

    public static let ttl: TimeInterval = 12 * 60 * 60
    private static let defaultsKey = "mom.gate.vault.v1"

    @Published public private(set) var revision: Int = 0

    private var credentials: [String: MOMGateCredential] = [:]

    private init() {
        load()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode([String: MOMGateCredential].self, from: data) else {
            credentials = [:]
            return
        }
        credentials = decoded.filter { $0.value.isValid }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(credentials) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
        revision += 1
    }

    private func normalizedHost(_ host: String) -> String {
        host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matches(host: String, cookie: MOMGateStoredCookie) -> Bool {
        let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let target = normalizedHost(host)
        guard !domain.isEmpty, !target.isEmpty else { return false }
        return target == domain || target.hasSuffix("." + domain)
    }

    public func credential(forHost host: String) -> MOMGateCredential? {
        let key = normalizedHost(host)
        guard let value = credentials[key], value.isValid else { return nil }
        return value
    }

    public func cookieHeader(forHost host: String) -> String? {
        let key = normalizedHost(host)
        if let exact = credential(forHost: key), !exact.cookieHeader.isEmpty {
            return exact.cookieHeader
        }
        var merged: [String] = []
        var seen = Set<String>()
        let target = normalizedHost(host)
        for (_, credential) in credentials where credential.isValid {
            for cookie in credential.cookies where !cookie.isExpired && matches(host: target, cookie: cookie) {
                let pair = "\(cookie.name)=\(cookie.value)"
                if seen.insert(cookie.name).inserted { merged.append(pair) }
            }
        }
        return merged.isEmpty ? nil : merged.joined(separator: "; ")
    }

    public func userAgent(forHost host: String) -> String {
        credential(forHost: host)?.userAgent ?? MOMBrowserIdentity.safariUserAgent(forHost: host)
    }

    public func isValid(host: String) -> Bool {
        credential(forHost: host)?.isValid ?? false
    }

    public func remainingSeconds(host: String) -> TimeInterval {
        credential(forHost: host)?.remainingSeconds ?? 0
    }

    public func hasClearance(host: String) -> Bool {
        credential(forHost: host)?.hasClearance ?? false
    }

    /// 从 WKWebView Cookie Store 收割当前 host 的 Cookie 与 navigator.userAgent。
    public func harvest(host: String, webView: WKWebView? = nil) async {
        let normalized = normalizedHost(host)
        guard !normalized.isEmpty else { return }

        let allCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        let filtered = allCookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return !domain.isEmpty && (normalized == domain || normalized.hasSuffix("." + domain))
        }

        var userAgent = MOMBrowserIdentity.safariUserAgent(forHost: normalized)
        if let webView {
            let ua = await webView.evaluateJavaScriptString("navigator.userAgent")
            if let ua, !ua.isEmpty, ua.lowercased().contains("safari") {
                userAgent = ua
            }
        }

        let now = Date().timeIntervalSince1970
        let stored = filtered.map { MOMGateStoredCookie(cookie: $0) }
        let credential = MOMGateCredential(
            host: normalized,
            userAgent: userAgent,
            cookies: stored,
            savedAt: now,
            expiresAt: now + Self.ttl
        )
        credentials[normalized] = credential
        persist()
    }

    /// 手动/测试写入（不经过 WKWebView）。
    public func save(
        host: String,
        userAgent: String? = nil,
        cookies: [MOMGateStoredCookie]
    ) {
        let normalized = normalizedHost(host)
        guard !normalized.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        credentials[normalized] = MOMGateCredential(
            host: normalized,
            userAgent: userAgent ?? MOMBrowserIdentity.safariUserAgent(forHost: normalized),
            cookies: cookies,
            savedAt: now,
            expiresAt: now + Self.ttl
        )
        persist()
    }

    /// 把 host 对应的 Cookie 注入 WKWebView 共享 Cookie Store（加载请求前调用）。
    public func applyCookies(forHost host: String) async {
        let normalized = normalizedHost(host)
        var pending: [HTTPCookie] = []
        if let exact = credential(forHost: normalized) {
            pending.append(contentsOf: exact.cookies.filter { !$0.isExpired }.compactMap { $0.httpCookie() })
        }
        for credential in credentials.values where credential.isValid {
            for stored in credential.cookies where !stored.isExpired && matches(host: normalized, cookie: stored) {
                if let cookie = stored.httpCookie() { pending.append(cookie) }
            }
        }
        let deduped = Dictionary(grouping: pending, by: { "\($0.name)|\($0.domain)|\($0.path)" })
            .compactMap { $0.value.last }
        guard !deduped.isEmpty else { return }
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in deduped {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    /// 仅移除内存 + 持久化凭据记录，不触碰共享 WK Cookie Store；适合会在随后显式 await 清 Cookie 的调用方。
    public func removeCredential(forHost host: String) {
        let normalized = normalizedHost(host)
        credentials.removeValue(forKey: normalized)
        persist()
    }

    /// 仅清除 host 对应的 WK Cookie Store Cookie，可等待完成，避免“清 Cookie 与新过门加载并发”把新 Cookie 删掉。
    public func clearCookies(forHost host: String) async {
        let normalized = normalizedHost(host)
        guard !normalized.isEmpty else { return }
        let all: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in all where matches(host: normalized, cookie: MOMGateStoredCookie(cookie: cookie)) {
            await withCheckedContinuation { continuation in
                store.delete(cookie) { continuation.resume() }
            }
        }
    }

    public func clear(host: String) {
        let normalized = normalizedHost(host)
        removeCredential(forHost: normalized)
        Task { @MainActor in
            await clearCookies(forHost: normalized)
        }
    }

    public func clearAll() {
        credentials.removeAll()
        persist()
        Task { @MainActor in
            let all: [HTTPCookie] = await withCheckedContinuation { continuation in
                WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
            }
            let store = WKWebsiteDataStore.default().httpCookieStore
            for cookie in all {
                await withCheckedContinuation { continuation in
                    store.delete(cookie) { continuation.resume() }
                }
            }
        }
    }

    public func allHosts() -> [MOMGateCredential] {
        credentials.values.filter { $0.isValid }.sorted { $0.host < $1.host }
    }
}

// MARK: - WKWebView 异步 JS 辅助

public extension WKWebView {
    /// 兼容 iOS 15 的 evaluateJavaScript 封装；空结果/异常/超时均返回 nil，保证永不悬挂 await。
    /// WebContent 被重页面脚本卡住时，evaluateJavaScript 回调可能永不触发；若无超时兜底，
    /// loadDocument 会绕过 75s 截止时间永久挂在 snapshot() 上，隐藏 WKWebView 也永不销毁。
    @MainActor
    func evaluateJavaScriptString(_ script: String, timeout: TimeInterval = 3.0) async -> String? {
        await withCheckedContinuation { continuation in
            let box = MOMJSResultBox(continuation)
            evaluateJavaScript(script) { value, error in
                if error != nil {
                    box.finish(nil)
                    return
                }
                if let string = value as? String {
                    box.finish(string)
                } else if let number = value as? NSNumber {
                    box.finish(number.stringValue)
                } else {
                    box.finish(nil)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.5, timeout)) {
                box.finish(nil)
            }
        }
    }

    /// 等待异步 JS Promise 并返回字符串结果。内部用 postMessage 回传，兼容 iOS 15。
    @MainActor
    func evaluateAsyncJavaScriptString(_ body: String, timeout: TimeInterval = 30) async -> String? {
        let token = "momgate_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let script = """
        (function() {
          try {
            Promise.resolve((function(){ \(body) })()).then(function(value) {
              window.webkit.messageHandlers.momGateBridge.postMessage({ token: '\(token)', value: value == null ? '' : String(value) });
            }).catch(function(error) {
              window.webkit.messageHandlers.momGateBridge.postMessage({ token: '\(token)', value: '', error: String(error && error.message || error) });
            });
          } catch (error) {
            window.webkit.messageHandlers.momGateBridge.postMessage({ token: '\(token)', value: '', error: String(error && error.message || error) });
          }
        })();
        """
        return await withCheckedContinuation { continuation in
            let box = BridgeWaiter(continuation: continuation)
            BridgeRegistry.shared.register(token: token, waiter: box)
            evaluateJavaScript(script) { _, _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                if let waiter = BridgeRegistry.shared.take(token: token) {
                    waiter.resume(returning: nil)
                }
            }
        }
    }
}

/// 一次性 JS 结果盒：回调与超时谁先到谁 resume，晚到的一方直接丢弃，避免二次 resume 崩溃。
private final class MOMJSResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?

    init(_ continuation: CheckedContinuation<String?, Never>) {
        self.continuation = continuation
    }

    func finish(_ value: String?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

fileprivate final class BridgeWaiter {
    let continuation: CheckedContinuation<String?, Never>
    init(continuation: CheckedContinuation<String?, Never>) {
        self.continuation = continuation
    }
    func resume(returning value: String?) {
        continuation.resume(returning: value)
    }
}

/// WKScriptMessageHandler 不能跨 WKWebView 复用；此单例由每个 WebView 的 userContentController
/// 注册的代理把 `momGateBridge` 回调转到这里完成 continuation。
@MainActor
final class BridgeRegistry {
    static let shared = BridgeRegistry()
    private var waiters: [String: BridgeWaiter] = [:]

    fileprivate func register(token: String, waiter: BridgeWaiter) {
        waiters[token] = waiter
    }

    fileprivate func take(token: String) -> BridgeWaiter? {
        waiters.removeValue(forKey: token)
    }

    func deliver(token: String, value: String?) {
        if let waiter = waiters.removeValue(forKey: token) {
            waiter.resume(returning: value)
        }
    }
}