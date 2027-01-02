import Foundation
#if canImport(WebKit) && os(iOS)
import WebKit
#endif

// MARK: - 浏览器隐身会话（对齐 Scrapling StealthySession：隐身脚本 / 等待策略 / 域名拦截 / 网络录制 / Cookie 会话）

public enum PeachBrowserWaitUntil: String, Codable, Sendable {
    case domContentLoaded
    case load
    case networkIdle
}

public struct PeachBrowserStealthConfiguration: Codable, Equatable, Sendable {
    public var userAgent: String
    public var viewportWidth: Int
    public var viewportHeight: Int
    public var locale: String
    public var timeZone: String
    public var platform: String
    public var languages: [String]
    public var webGLVendor: String
    public var webGLRenderer: String
    public var hardwareConcurrency: Int
    public var deviceMemory: Int
    public var injectStealthScript: Bool
    public var waitUntil: PeachBrowserWaitUntil
    public var waitAfterLoad: TimeInterval
    public var timeout: TimeInterval
    public var blockAdDomains: Bool
    public var extraBlockedDomains: [String]
    public var recordNetwork: Bool
    public var maxNetworkRecords: Int

    public static let desktop = PeachBrowserStealthConfiguration(
        userAgent: PeachBrowserProfile.desktop.userAgent,
        viewportWidth: 1440,
        viewportHeight: 900,
        locale: "zh-CN",
        timeZone: "Asia/Shanghai",
        platform: "MacIntel",
        languages: ["zh-CN", "zh", "en"],
        webGLVendor: "Google Inc. (Apple)",
        webGLRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M1, Unspecified Version)",
        hardwareConcurrency: 8,
        deviceMemory: 8
    )

    public static let mobile = PeachBrowserStealthConfiguration(
        userAgent: PeachBrowserProfile.mobile.userAgent,
        viewportWidth: 390,
        viewportHeight: 844,
        locale: "zh-CN",
        timeZone: "Asia/Shanghai",
        platform: "iPhone",
        languages: ["zh-CN", "zh", "en"],
        webGLVendor: "Apple Inc.",
        webGLRenderer: "Apple GPU",
        hardwareConcurrency: 6,
        deviceMemory: 4
    )

    public init(
        userAgent: String = PeachBrowserProfile.desktop.userAgent,
        viewportWidth: Int = 1440,
        viewportHeight: Int = 900,
        locale: String = "zh-CN",
        timeZone: String = "Asia/Shanghai",
        platform: String = "MacIntel",
        languages: [String] = ["zh-CN", "zh", "en"],
        webGLVendor: String = "Google Inc. (Apple)",
        webGLRenderer: String = "ANGLE (Apple, ANGLE Metal Renderer: Apple M1, Unspecified Version)",
        hardwareConcurrency: Int = 8,
        deviceMemory: Int = 8,
        injectStealthScript: Bool = true,
        waitUntil: PeachBrowserWaitUntil = .networkIdle,
        waitAfterLoad: TimeInterval = 0.6,
        timeout: TimeInterval = 20,
        blockAdDomains: Bool = true,
        extraBlockedDomains: [String] = [],
        recordNetwork: Bool = true,
        maxNetworkRecords: Int = 80
    ) {
        self.userAgent = userAgent
        self.viewportWidth = max(320, viewportWidth)
        self.viewportHeight = max(320, viewportHeight)
        self.locale = locale
        self.timeZone = timeZone
        self.platform = platform
        self.languages = languages
        self.webGLVendor = webGLVendor
        self.webGLRenderer = webGLRenderer
        self.hardwareConcurrency = max(1, hardwareConcurrency)
        self.deviceMemory = max(1, deviceMemory)
        self.injectStealthScript = injectStealthScript
        self.waitUntil = waitUntil
        self.waitAfterLoad = max(0, waitAfterLoad)
        self.timeout = max(1, timeout)
        self.blockAdDomains = blockAdDomains
        self.extraBlockedDomains = extraBlockedDomains
        self.recordNetwork = recordNetwork
        self.maxNetworkRecords = max(1, maxNetworkRecords)
    }
}

public struct PeachBrowserCookie: Codable, Equatable, Sendable {
    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    public let secure: Bool
    public let httpOnly: Bool

    public init(name: String, value: String, domain: String, path: String = "/", secure: Bool = false, httpOnly: Bool = false) {
        self.name = name
        self.value = value
        self.domain = domain.lowercased()
        self.path = path.isEmpty ? "/" : path
        self.secure = secure
        self.httpOnly = httpOnly
    }
}

public struct PeachBrowserNetworkRecord: Codable, Equatable, Sendable {
    public let url: String
    public let method: String
    public let status: Int
    public let bytes: Int

    public init(url: String, method: String, status: Int, bytes: Int = 0) {
        self.url = url
        self.method = method
        self.status = status
        self.bytes = bytes
    }
}

public struct PeachBrowserRequest: Codable, Equatable, Sendable {
    public let urlString: String
    public let method: String
    public let headers: [String: String]
    public let bodyBase64: String?

    public init(urlString: String, method: String = "GET", headers: [String: String] = [:], bodyBase64: String? = nil) {
        self.urlString = urlString
        self.method = method
        self.headers = headers
        self.bodyBase64 = bodyBase64
    }
}

public struct PeachBrowserSessionResult: Codable, Equatable, Sendable {
    public let finalURL: String
    public let statusCode: Int
    public let html: String
    public let title: String
    public let contentType: String
    public let cookies: [PeachBrowserCookie]
    public let networkRecords: [PeachBrowserNetworkRecord]
    public let elapsedMs: Int
    public let usedStealthScript: Bool
    public let blockedRuleCount: Int

    public init(
        finalURL: String,
        statusCode: Int = 200,
        html: String,
        title: String = "",
        contentType: String = "text/html; charset=utf-8",
        cookies: [PeachBrowserCookie] = [],
        networkRecords: [PeachBrowserNetworkRecord] = [],
        elapsedMs: Int = 0,
        usedStealthScript: Bool = true,
        blockedRuleCount: Int = 0
    ) {
        self.finalURL = finalURL
        self.statusCode = statusCode
        self.html = html
        self.title = title
        self.contentType = contentType
        self.cookies = cookies
        self.networkRecords = networkRecords
        self.elapsedMs = elapsedMs
        self.usedStealthScript = usedStealthScript
        self.blockedRuleCount = blockedRuleCount
    }
}

public enum PeachBrowserError: LocalizedError, Equatable, Sendable {
    case message(String)
    case cancelled
    case timeout
    case unsupported

    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .cancelled: return "浏览器会话已取消"
        case .timeout: return "浏览器会话超时"
        case .unsupported: return "当前平台无 WKWebView 隐身引擎"
        }
    }
}

public protocol PeachStealthBrowserEngine: Sendable {
    func load(request: PeachBrowserRequest, configuration: PeachBrowserStealthConfiguration) async throws -> PeachBrowserSessionResult
}

// MARK: - 隐身脚本 / 静态拦截规则 / Cookie 会话存储

public enum PeachStealthScriptBuilder {
    private static let builtInAdMarkers = ["doubleclick.net", "googlesyndication.com", "google-analytics.com", "googletagmanager.com", "adservice.google.com"]

    public static func blockedDomains(configuration: PeachBrowserStealthConfiguration) -> [String] {
        var domains: [String] = []
        if configuration.blockAdDomains {
            for domain in builtInAdMarkers where !domains.contains(domain) { domains.append(domain) }
        }
        for raw in configuration.extraBlockedDomains {
            let domain = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !domain.isEmpty && !domains.contains(domain) { domains.append(domain) }
        }
        return domains
    }

    public static func contentRuleListJSON(configuration: PeachBrowserStealthConfiguration) -> String? {
        let domains = blockedDomains(configuration: configuration)
        guard !domains.isEmpty else { return nil }
        var rules: [[String: Any]] = []
        for domain in domains {
            let escaped = NSRegularExpression.escapedPattern(for: domain)
            rules.append([
                "trigger": [
                    "url-filter": "^https?://([^/]+\\.)?\(escaped)([/:]|$)",
                    "resource-type": ["script", "image", "style-sheet", "raw", "document", "fetch", "xmlhttprequest"],
                ],
                "action": ["type": "block"],
            ])
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: []),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return json
    }

    public static func initScript(configuration: PeachBrowserStealthConfiguration) -> String {
        let languages = configuration.languages.map { "'" + jsEscape($0) + "'" }.joined(separator: ",")
        let maxRecords = configuration.maxNetworkRecords
        return """
        (function(){
          try {
            Object.defineProperty(navigator, 'webdriver', { get: function(){ return undefined; }, configurable: true });
            Object.defineProperty(navigator, 'platform', { get: function(){ return '\(jsEscape(configuration.platform))'; }, configurable: true });
            Object.defineProperty(navigator, 'language', { get: function(){ return '\(jsEscape(configuration.locale))'; }, configurable: true });
            Object.defineProperty(navigator, 'languages', { get: function(){ return [\(languages)]; }, configurable: true });
            Object.defineProperty(navigator, 'hardwareConcurrency', { get: function(){ return \(configuration.hardwareConcurrency); }, configurable: true });
            Object.defineProperty(navigator, 'deviceMemory', { get: function(){ return \(configuration.deviceMemory); }, configurable: true });
            Object.defineProperty(navigator, 'maxTouchPoints', { get: function(){ return 0; }, configurable: true });
            try {
              Object.defineProperty(navigator, 'plugins', { get: function(){ return { length: 5, item: function(i){ return null; }, refresh: function(){} }; }, configurable: true });
              Object.defineProperty(navigator, 'mimeTypes', { get: function(){ return { length: 2, item: function(){ return null; } }; }, configurable: true });
            } catch(e) {}
            if (!window.chrome) { window.chrome = { runtime: {}, loadTimes: function(){ return {}; }, csi: function(){ return {}; }, app: { isInstalled: false } }; }
            try {
              var originalQuery = window.navigator.permissions && window.navigator.permissions.query;
              if (originalQuery) {
                window.navigator.permissions.query = function(params) {
                  if (params && params.name === 'notifications') { return Promise.resolve({ state: Notification.permission }); }
                  return originalQuery.call(window.navigator.permissions, params);
                };
              }
            } catch(e) {}
            try {
              var getParameter = WebGLRenderingContext.prototype.getParameter;
              WebGLRenderingContext.prototype.getParameter = function(parameter) {
                if (parameter === 37445) { return '\(jsEscape(configuration.webGLVendor))'; }
                if (parameter === 37446) { return '\(jsEscape(configuration.webGLRenderer))'; }
                return getParameter.apply(this, arguments);
              };
              if (window.WebGL2RenderingContext) {
                var getParameter2 = WebGL2RenderingContext.prototype.getParameter;
                WebGL2RenderingContext.prototype.getParameter = function(parameter) {
                  if (parameter === 37445) { return '\(jsEscape(configuration.webGLVendor))'; }
                  if (parameter === 37446) { return '\(jsEscape(configuration.webGLRenderer))'; }
                  return getParameter2.apply(this, arguments);
                };
              }
            } catch(e) {}
            try {
              var originalToDataURL = HTMLCanvasElement.prototype.toDataURL;
              HTMLCanvasElement.prototype.toDataURL = function() {
                try {
                  var ctx = this.getContext('2d');
                  if (ctx && this.width > 0 && this.height > 0) {
                    var pixel = ctx.getImageData(0, 0, 1, 1);
                    if (pixel && pixel.data && pixel.data.length >= 4) { pixel.data[0] = (pixel.data[0] + 1) % 256; ctx.putImageData(pixel, 0, 0); }
                  }
                } catch(e) {}
                return originalToDataURL.apply(this, arguments);
              };
            } catch(e) {}
            try {
              var originalToString = Function.prototype.toString;
              Function.prototype.toString = function() {
                if (this === window.navigator.permissions.query) { return 'function query() { [native code] }'; }
                return originalToString.apply(this, arguments);
              };
            } catch(e) {}
            window.__momNetwork = [];
            var record = function(method, url, status, bytes) {
              try {
                window.__momNetwork.push({ url: String(url), method: String(method || 'GET'), status: Number(status || 0), bytes: Number(bytes || 0) });
                if (window.__momNetwork.length > \(maxRecords)) { window.__momNetwork.shift(); }
              } catch(e) {}
            };
            window.__momRecordNetwork = record;
            var originalFetch = window.fetch;
            if (originalFetch) {
              window.fetch = function(input, init) {
                var url = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
                var method = (init && init.method) ? init.method : 'GET';
                return originalFetch.apply(this, arguments).then(function(response) {
                  record(method, url, response.status, Number(response.headers && response.headers.get ? response.headers.get('content-length') || 0 : 0));
                  return response;
                });
              };
            }
            if (window.XMLHttpRequest) {
              var originalOpen = XMLHttpRequest.prototype.open;
              XMLHttpRequest.prototype.open = function(method, url) {
                this.__momMethod = method;
                this.__momUrl = url;
                return originalOpen.apply(this, arguments);
              };
              var originalSend = XMLHttpRequest.prototype.send;
              XMLHttpRequest.prototype.send = function() {
                this.addEventListener('loadend', function() {
                  record(this.__momMethod || 'GET', this.__momUrl || '', this.status || 0, 0);
                });
                return originalSend.apply(this, arguments);
              };
            }
            document.documentElement.setAttribute('data-mom-stealth', '1');
          } catch(e) {}
        })();
        """
    }

    public static func snapshotScript() -> String {
        """
        JSON.stringify({
          href: location.href,
          title: document.title,
          readyState: document.readyState,
          html: document.documentElement ? document.documentElement.outerHTML : '',
          network: (window.__momNetwork || []).slice(-80)
        })
        """
    }

    public static func cookieBootstrapScript(cookies: [PeachBrowserCookie]) -> String {
        let assignments = cookies.map { cookie -> String in
            let secure = cookie.secure ? "; Secure" : ""
            return "try{document.cookie='\(jsEscape(cookie.name))=\(jsEscape(cookie.value)); path=\(jsEscape(cookie.path))\(secure)';}catch(e){}"
        }
        return assignments.joined(separator: "\n")
    }

    private static func jsEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
}

public final class PeachBrowserCookieStore: @unchecked Sendable {
    private let lock = PeachLock()
    private var cookies: [String: PeachBrowserCookie] = [:]

    public init() {}

    private func key(_ cookie: PeachBrowserCookie) -> String {
        "\(cookie.domain)|\(cookie.path)|\(cookie.name)"
    }

    public func absorb(_ incoming: [PeachBrowserCookie]) {
        lock.lock()
        defer { lock.unlock() }
        for cookie in incoming where !cookie.name.isEmpty {
            cookies[key(cookie)] = cookie
        }
    }

    public func all() -> [PeachBrowserCookie] {
        lock.lock()
        defer { lock.unlock() }
        return cookies.values.sorted { "\($0.domain)|\($0.name)" < "\($1.domain)|\($1.name)" }
    }

    public func cookieHeader(for url: URL) -> String {
        guard let host = url.host?.lowercased() else { return "" }
        let path = url.path.isEmpty ? "/" : url.path
        let secure = url.scheme?.lowercased() == "https"
        lock.lock()
        defer { lock.unlock() }
        let matching = cookies.values.filter { cookie in
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            let hostMatch = host == domain || host.hasSuffix("." + domain)
            let pathMatch = path.hasPrefix(cookie.path)
            let schemeMatch = !cookie.secure || secure
            return hostMatch && pathMatch && schemeMatch
        }.sorted { lhs, rhs in
            if lhs.path.count != rhs.path.count { return lhs.path.count > rhs.path.count }
            return lhs.name < rhs.name
        }
        return matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    public func clear() {
        lock.lock()
        cookies.removeAll()
        lock.unlock()
    }
}

// MARK: - 隐身浏览器会话（Cookie 复用 + 请求封装 + 引擎注入）

public final class PeachStealthBrowserSession: @unchecked Sendable {
    private let engine: PeachStealthBrowserEngine
    private let lock = PeachLock()
    private var configuration: PeachBrowserStealthConfiguration
    private var closed = false
    public let cookieStore = PeachBrowserCookieStore()
    public private(set) var requestCount = 0

    public init(engine: PeachStealthBrowserEngine, configuration: PeachBrowserStealthConfiguration = .desktop) {
        self.engine = engine
        self.configuration = configuration
    }

    public func updateConfiguration(_ configuration: PeachBrowserStealthConfiguration) {
        lock.lock()
        self.configuration = configuration
        lock.unlock()
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    public func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    public func fetch(
        urlString: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> PeachHTTPResponse {
        lock.lock()
        let isClosed = closed
        var config = configuration
        if let timeout { config.timeout = max(1, timeout) }
        lock.unlock()
        if isClosed { throw PeachBrowserError.cancelled }
        guard let url = URL(string: urlString) else { throw PeachError.message("无效地址：\(urlString)") }

        var mergedHeaders = PeachBrowserProfile.desktop.headers(method: method, explicitHeaders: headers)
        if !config.injectStealthScript, let explicitUA = PeachHTTPHeaders.value("User-Agent", in: headers) {
            mergedHeaders["User-Agent"] = explicitUA
        } else if mergedHeaders["User-Agent"] == nil {
            mergedHeaders["User-Agent"] = config.userAgent
        }
        let cookieHeader = cookieStore.cookieHeader(for: url)
        if !cookieHeader.isEmpty, PeachHTTPHeaders.value("Cookie", in: mergedHeaders) == nil {
            mergedHeaders["Cookie"] = cookieHeader
        }
        let request = PeachBrowserRequest(
            urlString: urlString,
            method: method.uppercased(),
            headers: mergedHeaders,
            bodyBase64: body?.base64EncodedString()
        )
        let result = try await engine.load(request: request, configuration: config)
        cookieStore.absorb(result.cookies)
        lock.lock()
        requestCount += 1
        lock.unlock()
        let finalURL = URL(string: result.finalURL) ?? url
        return PeachHTTPResponse(
            data: Data(result.html.utf8),
            statusCode: result.statusCode,
            headers: ["Content-Type": result.contentType],
            finalURL: finalURL,
            text: result.html,
            encoding: "utf-8",
            retryCount: 0,
            usedBrowserFallback: true,
            cacheStatus: .miss
        )
    }
}

// MARK: - iOS WKWebView 真实引擎（隐身脚本 + 规则拦截 + 快照 + Cookie + 网络录制）

#if canImport(WebKit) && os(iOS)
public final class PeachWebKitStealthBrowserEngine: PeachStealthBrowserEngine, @unchecked Sendable {
    public init() {}

    public func load(request: PeachBrowserRequest, configuration: PeachBrowserStealthConfiguration) async throws -> PeachBrowserSessionResult {
        try await WebKitStealthDriver.run(request: request, configuration: configuration)
    }
}

private final class WebKitStealthDriver: NSObject, WKNavigationDelegate {
    private let request: PeachBrowserRequest
    private let configuration: PeachBrowserStealthConfiguration
    private let startedAt = Date()
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<PeachBrowserSessionResult, Error>?
    private var finished = false
    private var timeoutWorkItem: DispatchWorkItem?
    private let blockedRules: [String]

    private init(request: PeachBrowserRequest, configuration: PeachBrowserStealthConfiguration) {
        self.request = request
        self.configuration = configuration
        self.blockedRules = PeachStealthScriptBuilder.blockedDomains(configuration: configuration)
    }

    static func run(request: PeachBrowserRequest, configuration: PeachBrowserStealthConfiguration) async throws -> PeachBrowserSessionResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.main.async {
                let driver = WebKitStealthDriver(request: request, configuration: configuration)
                driver.begin(continuation)
            }
        }
    }

    private func begin(_ continuation: CheckedContinuation<PeachBrowserSessionResult, Error>) {
        self.continuation = continuation
        let controller = WKUserContentController()
        if configuration.injectStealthScript {
            let script = WKUserScript(
                source: PeachStealthScriptBuilder.initScript(configuration: configuration),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
            controller.addUserScript(script)
        }
        let webConfiguration = WKWebViewConfiguration()
        webConfiguration.websiteDataStore = .nonPersistent()
        webConfiguration.userContentController = controller
        webConfiguration.defaultWebpagePreferences.allowsContentJavaScript = true
        let frame = CGRect(x: 0, y: 0, width: configuration.viewportWidth, height: configuration.viewportHeight)

        let schedule = DispatchWorkItem { [weak self] in
            self?.finish(.failure(PeachBrowserError.timeout))
        }
        timeoutWorkItem = schedule
        DispatchQueue.main.asyncAfter(deadline: .now() + configuration.timeout, execute: schedule)

        if let rulesJSON = PeachStealthScriptBuilder.contentRuleListJSON(configuration: configuration) {
            let identifier = "mom-stealth-\(configuration.viewportWidth)x\(configuration.viewportHeight)-\(blockedRules.count)"
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rulesJSON) { [weak self] list, _ in
                DispatchQueue.main.async {
                    if let list { controller.add(list) }
                    self?.loadWithWebView(frame: frame, configuration: webConfiguration)
                }
            }
        } else {
            loadWithWebView(frame: frame, configuration: webConfiguration)
        }
    }

    private func loadWithWebView(frame: CGRect, configuration webConfiguration: WKWebViewConfiguration) {
        guard !finished else { return }
        let webView = WKWebView(frame: frame, configuration: webConfiguration)
        webView.navigationDelegate = self
        webView.customUserAgent = configuration.userAgent
        webView.isOpaque = false
        self.webView = webView
        guard let url = URL(string: request.urlString) else {
            finish(.failure(PeachBrowserError.message("无效地址")))
            return
        }
        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: configuration.timeout)
        urlRequest.httpMethod = request.method
        if let bodyBase64 = request.bodyBase64, let body = Data(base64Encoded: bodyBase64) {
            urlRequest.httpBody = body
        }
        for (key, value) in request.headers where key.lowercased() != "cookie" && key.lowercased() != "user-agent" {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        webView.load(urlRequest)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let delay = configuration.waitUntil == .domContentLoaded ? 0 : configuration.waitAfterLoad
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.captureSnapshot()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    private func captureSnapshot() {
        guard !finished, let webView else { return }
        webView.evaluateJavaScript(PeachStealthScriptBuilder.snapshotScript()) { [weak self] value, error in
            guard let self else { return }
            if let error {
                self.finish(.failure(error))
                return
            }
            var html = ""
            var title = ""
            var finalURL = webView.url?.absoluteString ?? self.request.urlString
            var records: [PeachBrowserNetworkRecord] = []
            if let raw = value as? String, let data = raw.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                html = object["html"] as? String ?? ""
                title = object["title"] as? String ?? ""
                finalURL = object["href"] as? String ?? finalURL
                if self.configuration.recordNetwork, let network = object["network"] as? [[String: Any]] {
                    records = network.prefix(self.configuration.maxNetworkRecords).compactMap { row in
                        guard let url = row["url"] as? String, !url.isEmpty else { return nil }
                        return PeachBrowserNetworkRecord(
                            url: url,
                            method: row["method"] as? String ?? "GET",
                            status: (row["status"] as? NSNumber)?.intValue ?? 0,
                            bytes: (row["bytes"] as? NSNumber)?.intValue ?? 0
                        )
                    }
                }
            }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                let mapped = cookies.map { cookie in
                    PeachBrowserCookie(
                        name: cookie.name,
                        value: cookie.value,
                        domain: cookie.domain,
                        path: cookie.path,
                        secure: cookie.isSecure,
                        httpOnly: cookie.isHTTPOnly
                    )
                }
                let elapsed = Int(Date().timeIntervalSince(self?.startedAt ?? Date()) * 1000)
                let result = PeachBrowserSessionResult(
                    finalURL: finalURL,
                    statusCode: 200,
                    html: html,
                    title: title,
                    cookies: mapped,
                    networkRecords: records,
                    elapsedMs: elapsed,
                    usedStealthScript: self?.configuration.injectStealthScript ?? false,
                    blockedRuleCount: self?.blockedRules.count ?? 0
                )
                self?.finish(.success(result))
            }
        }
    }

    private func finish(_ result: Result<PeachBrowserSessionResult, Error>) {
        DispatchQueue.main.async {
            guard !self.finished else { return }
            self.finished = true
            self.timeoutWorkItem?.cancel()
            self.webView?.navigationDelegate = nil
            self.webView?.stopLoading()
            self.webView = nil
            let continuation = self.continuation
            self.continuation = nil
            switch result {
            case .success(let value): continuation?.resume(returning: value)
            case .failure(let error): continuation?.resume(throwing: error)
            }
        }
    }

    deinit {
        timeoutWorkItem?.cancel()
    }
}
#endif