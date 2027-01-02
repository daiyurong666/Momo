import Foundation
import UIKit
import WebKit
import MOMDesign

// MARK: - 浏览器通道响应

public struct MOMBrowserDocument: Sendable {
    public let html: String
    public let finalURL: URL?
    public let statusCode: Int
    public let userAgent: String
    public let host: String

    public init(html: String, finalURL: URL?, statusCode: Int, userAgent: String, host: String) {
        self.html = html
        self.finalURL = finalURL
        self.statusCode = statusCode
        self.userAgent = userAgent
        self.host = host
    }
}

// MARK: - 挑战识别 / WAF 识别

public enum MOMCloudflareDetector {
    public static func looksLikeChallenge(status: Int, headers: [String: String], body: String) -> Bool {
        let loweredHeaders = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value.lowercased()) })
        if let mitigated = loweredHeaders["cf-mitigated"], mitigated.contains("challenge") {
            return true
        }
        let text = body.lowercased()
        let pageMarkers = [
            "just a moment...",
            "attention required! | cloudflare",
            "checking your browser before accessing",
            "/cdn-cgi/challenge-platform",
            "cf-browser-verification",
        ]
        if pageMarkers.contains(where: { text.contains($0) }) { return true }
        if body.count < 3000 {
            let sparseMarkers = [
                "verify you are human",
                "请稍候…",
                "请稍候...",
                "确认您是真人",
                "验证您是人类",
                "enable javascript and cookies to continue",
            ]
            if sparseMarkers.contains(where: { text.contains($0) }) { return true }
        }
        if status == 403 || status == 503 {
            let weakMarkers = [
                "challenges.cloudflare.com",
                "turnstile",
                "cf-challenge",
                "cf_chl",
                "enable javascript and cookies to continue",
            ]
            return weakMarkers.contains(where: { text.contains($0) })
        }
        return false
    }

    public static func looksLikeWAFBlock(status: Int, headers: [String: String], body: String) -> Bool {
        _ = headers
        guard status == 403 || status == 503 || status == 429 || status == 451 else { return false }
        let text = body.lowercased()
        let markers = [
            "upstream connect error",
            "reset reason: remote connection failure",
            "error code: 1009",
            "error code: 1020",
            "error code: 1015",
            "the owner of this website has banned your access",
            "sorry, you have been blocked",
            "access denied | cloudflare",
            "waf",
        ]
        return markers.contains(where: { text.contains($0) })
    }

    public static func headers(from response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                result[key] = value
            } else if let key = key as? String {
                result[key] = "\(value)"
            }
        }
        return result
    }
}

// MARK: - 隐藏浏览器会话

/// 每个 host 一个隐藏 WKWebView 会话：真实 WebKit TLS/JS 指纹、统一 Safari UA、
/// 共享 Cookie、SPA 渲染等待、Turnstile 自动点击、年龄门自动确认、凭据收割。
@MainActor
public final class MOMGateWebSession: NSObject, WKNavigationDelegate {

    private func heavyWorkPaused(for host: String) -> Bool {
        MOMBackgroundWorkGovernor.shared.isHeavyWorkActive && !MOMBackgroundWorkGovernor.allowsHeavyWorkBrowserSession
    }
    public let host: String
    public let profile: MOMGateProfile
    public let webView: WKWebView
    public let solver: MOMTurnstileSolver

    private weak var hostWindow: UIWindow?
    private let relay = MOMTurnstileMessageRelay()
    private let shareGuardRelay = MOMGateShareGuardRelay()
    private var lastStatusCode: Int = 0
    private var lastResponseURL: URL?
    private var navigationFinished = false
    private var navigationError: Error?
    private var didStartLoading = false
    private weak var navigationDelegateOwner: AnyObject?

    public init(host: String, profile: MOMGateProfile? = nil, ephemeral: Bool = false) throws {
        self.host = host.lowercased()
        let resolvedProfile = profile ?? MOMGateProfile.profile(forHost: host)
        self.profile = resolvedProfile

        let configuration = MOMFingerprintPolicy.makeConfiguration(turnstileHandler: relay, ephemeral: ephemeral)
        configuration.userContentController.addUserScript(WKUserScript(source: Self.shareGuardScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.userContentController.add(shareGuardRelay, name: "momShareGuard")
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        web.customUserAgent = MOMBrowserIdentity.safariUserAgent(forHost: self.host)
        web.allowsBackForwardNavigationGestures = false
        web.allowsLinkPreview = false
        web.isOpaque = false
        web.backgroundColor = .clear
        self.webView = web
        self.solver = MOMTurnstileSolver(webView: web, host: self.host, timeout: resolvedProfile.timeout)
        super.init()
        relay.target = solver
        shareGuardRelay.owner = self
        web.navigationDelegate = self
    }

    deinit {
        // deinit 可能在非主线程触发；WKWebView 清理留给主线程完成。
    }

    // MARK: 隐藏宿主挂载

    private func attachHidden() throws {
        guard hostWindow == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let windows = activeScene?.windows ?? []
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else {
            throw MOMGateError.noHostWindow
        }
        // 使用正常视口尺寸但透明、禁用交互并放在窗口最底层：3×3 视口会把响应式 Turnstile 控件压成 0 宽，
        // 导致求解器看不到复选框、Cloudflare 页面脚本也拿不到正常布局尺寸。透明隐藏不影响用户界面。
        let bounds = window.bounds.size
        webView.frame = CGRect(x: 0, y: 0, width: max(bounds.width, 390), height: max(bounds.height, 844))
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        webView.isHidden = false
        webView.accessibilityElementsHidden = true
        window.insertSubview(webView, at: 0)
        hostWindow = window
    }

    public func destroy() {
        solver.stop()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.removeFromSuperview()
        hostWindow = nil
    }

    // MARK: 文档读取

    public func loadDocument(url: URL, timeout: TimeInterval? = nil) async throws -> MOMBrowserDocument {
        try attachHidden()
        await MOMGateCredentialVault.shared.applyCookies(forHost: url.host ?? host)

        navigationFinished = false
        navigationError = nil
        lastStatusCode = 0
        lastResponseURL = nil
        didStartLoading = true

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 25
        request.httpMethod = "GET"
        let requestUA = MOMGateCredentialVault.shared.userAgent(forHost: url.host ?? host)
        request.setValue(requestUA, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue(MOMBrowserIdentity.acceptLanguage, forHTTPHeaderField: "Accept-Language")

        solver.start()
        webView.load(request)

        let budget = timeout ?? max(profile.timeout, 25)
        let deadline = Date().addingTimeInterval(budget)
        var stableTicks = 0
        var lastTextLength = -1
        var challengeTicks = 0
        var ageGateClicks = 0
        var lastSnapshot: PageSnapshot?

        while Date() < deadline {
            if Task.isCancelled {
                solver.stop()
                throw CancellationError()
            }
            if heavyWorkPaused(for: host) {
                solver.stop()
                throw MOMGateError.heavyWorkPaused(host: host)
            }
            if let error = navigationError {
                solver.stop()
                throw MOMGateError.network(error.localizedDescription)
            }
            if let snapshot = await snapshot() {
                lastSnapshot = snapshot
                if MOMCloudflareDetector.looksLikeWAFBlock(status: lastStatusCode, headers: [:], body: snapshot.bodyText) {
                    solver.stop()
                    throw MOMGateError.firewallBlocked(host: host)
                }
                let challenge = lastStatusCode == 403 || lastStatusCode == 503
                    ? MOMCloudflareDetector.looksLikeChallenge(status: lastStatusCode, headers: [:], body: snapshot.bodyText + " " + snapshot.title)
                    : snapshot.hasChallenge || MOMCloudflareDetector.looksLikeChallenge(status: lastStatusCode, headers: [:], body: snapshot.title + " " + snapshot.bodyText)
                if challenge {
                    challengeTicks += 1
                    stableTicks = 0
                    lastTextLength = -1
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    continue
                }
                // 年龄门（JavPlayPro 等站点）：DOM 出现确认按钮后自动点击，最多尝试 3 次，避免死循环。
                if ageGateClicks < 3, let gate = await autoConfirmAgeGate(), gate.clicked {
                    ageGateClicks += 1
                    stableTicks = 0
                    lastTextLength = -1
                    MOMRuntimeLog.log("[Gate] 自动确认年龄门 host=\(host) selector=\(gate.selector) try=\(ageGateClicks)")
                    try? await Task.sleep(nanoseconds: 320_000_000)
                    continue
                }
                if navigationFinished && snapshot.readyState == "complete" {
                    if snapshot.bodyText.count > 0 || snapshot.htmlHead.count > 0 {
                        if snapshot.bodyText.count == lastTextLength {
                            stableTicks += 1
                        } else {
                            stableTicks = 0
                            lastTextLength = snapshot.bodyText.count
                        }
                        // 等 SPA 水合和 DOM 稳定两拍。
                        if stableTicks >= 2 {
                            break
                        }
                    } else if snapshot.htmlHead.count > 0 {
                        stableTicks += 1
                        if stableTicks >= 2 { break }
                    }
                }
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }

        if Task.isCancelled {
            solver.stop()
            throw CancellationError()
        }
        if heavyWorkPaused(for: host) {
            solver.stop()
            throw MOMGateError.heavyWorkPaused(host: host)
        }
        if Date() >= deadline {
            solver.stop()
            if challengeTicks > 0 {
                throw MOMGateError.challenge(host: host)
            }
            if navigationFinished == false && navigationError == nil {
                throw MOMGateError.timeout(host: host)
            }
        } else {
            solver.stop()
        }

        let html = await webView.evaluateJavaScriptString("document.documentElement ? document.documentElement.outerHTML : ''") ?? ""
        let ua = await webView.evaluateJavaScriptString("navigator.userAgent") ?? MOMBrowserIdentity.safariUserAgent(forHost: host)
        let finalURL = webView.url ?? lastResponseURL ?? url

        // 最终内容核验：以渲染后的标题/可见正文为准，避免把正常页面的 Turnstile 脚本误判成挑战。
        let probeText = ((lastSnapshot?.title ?? "") + " " + (lastSnapshot?.bodyText ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
        if MOMCloudflareDetector.looksLikeChallenge(status: lastStatusCode, headers: [:], body: probeText.isEmpty ? String(html.prefix(4000)) : probeText) {
            throw MOMGateError.challenge(host: host)
        }
        if MOMCloudflareDetector.looksLikeWAFBlock(status: lastStatusCode, headers: [:], body: probeText.isEmpty ? String(html.prefix(4000)) : probeText) {
            throw MOMGateError.firewallBlocked(host: host)
        }
        if lastStatusCode >= 400 {
            throw MOMGateError.http(status: lastStatusCode, host: host)
        }
        if html.isEmpty {
            throw MOMGateError.contentNotRecovered(host: host)
        }
        await MOMGateCredentialVault.shared.harvest(host: host, webView: webView)
        return MOMBrowserDocument(
            html: html,
            finalURL: finalURL,
            statusCode: lastStatusCode == 0 ? 200 : lastStatusCode,
            userAgent: ua,
            host: host
        )
    }

    // MARK: 交互式人机验证页（Turnstile / 年龄门）

    /// 加载需要浏览器内完成人机验证（如 Turnstile 显式 render + `/api/verify` 换 Cookie）的页面。
    /// 与 `loadDocument` 不同：不会把 Turnstile 控件误判成 Cloudflare 拦截页，求解器持续运行，
    /// 直到调用方通过 `isComplete` 确认已拿到验证 Cookie / 应用进入可渲染状态后返回。
    public func loadInteractiveGate(
        url: URL,
        timeout: TimeInterval,
        isComplete: @escaping @MainActor () async -> Bool
    ) async throws -> MOMBrowserDocument {
        try attachHidden()
        let targetHost = url.host?.lowercased() ?? host
        await MOMGateCredentialVault.shared.applyCookies(forHost: targetHost)

        navigationFinished = false
        navigationError = nil
        lastStatusCode = 0
        lastResponseURL = nil
        didStartLoading = true

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 25
        request.httpMethod = "GET"
        let requestUA = MOMGateCredentialVault.shared.userAgent(forHost: targetHost)
        request.setValue(requestUA, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue(MOMBrowserIdentity.acceptLanguage, forHTTPHeaderField: "Accept-Language")

        solver.start()
        webView.load(request)

        let deadline = Date().addingTimeInterval(max(timeout, 15))
        var ageGateClicks = 0
        var retryClicks = 0
        var lastRetryAt = Date.distantPast

        while Date() < deadline {
            if Task.isCancelled {
                solver.stop()
                throw CancellationError()
            }
            if heavyWorkPaused(for: host) {
                solver.stop()
                throw MOMGateError.heavyWorkPaused(host: host)
            }
            if await isComplete() {
                await MOMGateCredentialVault.shared.harvest(host: targetHost, webView: webView)
                solver.stop()
                let html = await webView.evaluateJavaScriptString("document.documentElement ? document.documentElement.outerHTML : ''") ?? ""
                let ua = await webView.evaluateJavaScriptString("navigator.userAgent") ?? requestUA
                return MOMBrowserDocument(
                    html: html,
                    finalURL: webView.url ?? lastResponseURL ?? url,
                    statusCode: lastStatusCode == 0 ? 200 : lastStatusCode,
                    userAgent: ua,
                    host: host
                )
            }
            if let error = navigationError {
                solver.stop()
                await MOMGateCredentialVault.shared.harvest(host: targetHost, webView: webView)
                throw MOMGateError.network(error.localizedDescription)
            }
            // 旧版年龄门 / 其他站点年龄确认仍顺手自动点击。
            if ageGateClicks < 3, let gate = await autoConfirmAgeGate(), gate.clicked {
                ageGateClicks += 1
                MOMRuntimeLog.log("[Gate] 自动确认年龄门 host=\(host) selector=\(gate.selector) try=\(ageGateClicks)")
                try? await Task.sleep(nanoseconds: 320_000_000)
                continue
            }
            // 人机验证错误态的“重试”按钮：仅在 .boot.human-check 内显式可见时点击，间隔 2.5s，最多 3 次。
            if retryClicks < 3, Date().timeIntervalSince(lastRetryAt) > 2.5, await clickHumanCheckRetryIfNeeded() {
                retryClicks += 1
                lastRetryAt = Date()
                MOMRuntimeLog.log("[Gate] 自动点击人机验证重试 host=\(host) try=\(retryClicks)")
                try? await Task.sleep(nanoseconds: 300_000_000)
                continue
            }
            try? await Task.sleep(nanoseconds: 450_000_000)
        }

        solver.stop()
        await MOMGateCredentialVault.shared.harvest(host: targetHost, webView: webView)
        if Task.isCancelled { throw CancellationError() }
        if heavyWorkPaused(for: host) { throw MOMGateError.heavyWorkPaused(host: host) }
        throw MOMGateError.timeout(host: host)
    }

    private func clickHumanCheckRetryIfNeeded() async -> Bool {
        let script = """
        (function(){
          try {
            var hc = document.querySelector('.boot.human-check');
            if (!hc) return 'none';
            var btn = hc.querySelector('button:not([hidden])');
            if (!btn) return 'none';
            var s = window.getComputedStyle(btn);
            var r = btn.getBoundingClientRect();
            if (!s || s.display === 'none' || s.visibility === 'hidden' || r.width < 4 || r.height < 4) return 'none';
            btn.click();
            return 'clicked';
          } catch (e) { return 'none'; }
        })();
        """
        let result = await webView.evaluateJavaScriptString(script, timeout: 1.5)
        return result == "clicked"
    }

    // MARK: 同源 fetch JSON

    public func fetchJSON(url: URL, timeout: TimeInterval = 40) async throws -> Data {
        try attachHidden()
        guard let targetHost = url.host?.lowercased(), !targetHost.isEmpty else {
            throw MOMGateError.network("无效地址")
        }
        guard targetHost == host || targetHost.hasSuffix("." + host) || host.hasSuffix("." + targetHost) else {
            throw MOMGateError.network("浏览器通道 host 不匹配：\(targetHost)")
        }
        if webView.url?.host?.lowercased() != targetHost {
            let origin = URL(string: "https://\(targetHost)/") ?? url
            _ = try await loadDocument(url: origin, timeout: max(profile.timeout, 25))
        }

        await MOMGateCredentialVault.shared.applyCookies(forHost: targetHost)
        let urlLiteral = Self.jsString(url.absoluteString)
        let body = """
        var target = \(urlLiteral);
        return fetch(target, {
          method: 'GET',
          credentials: 'include',
          cache: 'no-store',
          headers: { 'Accept': 'application/json, text/plain, */*' }
        }).then(function(response) {
          return response.text().then(function(text) {
            return JSON.stringify({ status: response.status, text: text });
          });
        });
        """
        let result = await webView.evaluateAsyncJavaScriptString(body, timeout: timeout)
        guard let result,
              let payloadData = result.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let status = payload["status"] as? Int ?? (payload["status"] as? NSNumber)?.intValue else {
            throw MOMGateError.network("浏览器通道 fetch 超时")
        }
        let text = payload["text"] as? String ?? ""
        let headers: [String: String] = [:]
        if MOMCloudflareDetector.looksLikeChallenge(status: status, headers: headers, body: text) {
            throw MOMGateError.challenge(host: host)
        }
        if (400...599).contains(status) {
            throw MOMGateError.http(status: status, host: host)
        }
        guard let data = text.data(using: .utf8) else {
            throw MOMGateError.contentNotRecovered(host: host)
        }
        await MOMGateCredentialVault.shared.harvest(host: host, webView: webView)
        return data
    }

    // MARK: 页面快照

    private struct PageSnapshot {
        let readyState: String
        let title: String
        let bodyText: String
        let htmlHead: String
        let hasChallenge: Bool
    }

    private struct AgeGateResult {
        let clicked: Bool
        let selector: String
    }

    private func snapshot() async -> PageSnapshot? {
        let script = """
        (function(){
          var text = '';
          try { text = document.body ? String(document.body.innerText || '') : ''; } catch (e) {}
          var head = '';
          try { head = document.documentElement ? String(document.documentElement.outerHTML || '').slice(0, 4096) : ''; } catch (e) {}
          var title = '';
          try { title = document.title || ''; } catch (e) {}
          var challenge = false;
          try {
            var strongSelectors = ['#challenge-running', '#challenge-stage', '#cf-challenge-running'];
            for (var i = 0; i < strongSelectors.length; i++) {
              var el = document.querySelector(strongSelectors[i]);
              if (!el) continue;
              var style = window.getComputedStyle(el);
              var rect = el.getBoundingClientRect();
              if (style && (style.display === 'none' || style.visibility === 'hidden')) continue;
              if (rect.width > 4 && rect.height > 4) { challenge = true; break; }
            }
            if (!challenge && text.length < 700) {
              var widgetSelectors = ['#turnstile-wrapper', '.cf-turnstile', 'iframe[src*="challenges.cloudflare.com"]'];
              for (var j = 0; j < widgetSelectors.length; j++) {
                var w = document.querySelector(widgetSelectors[j]);
                if (!w) continue;
                var ws = window.getComputedStyle(w);
                var wr = w.getBoundingClientRect();
                if (ws && (ws.display === 'none' || ws.visibility === 'hidden')) continue;
                if (wr.width > 4 && wr.height > 4) { challenge = true; break; }
              }
            }
          if (!challenge) {
              try {
                if (window.__momGateProbe) {
                  var mp = JSON.parse(window.__momGateProbe());
                  if (mp && mp.iframe) challenge = true;
                }
              } catch (e) {}
            }
          } catch (e) {}
          var lowTitle = title.toLowerCase();
          var lowText = text.toLowerCase();
          if (lowTitle.indexOf('just a moment') >= 0) challenge = true;
          if (text.length < 2000 && (lowText.indexOf('verify you are human') >= 0 || lowText.indexOf('确认您是真人') >= 0 || (lowText.indexOf('请稍候') >= 0 && lowText.indexOf('cloudflare') >= 0))) challenge = true;
          return JSON.stringify({ readyState: document.readyState, title: title, bodyText: text.slice(0, 6000), htmlHead: head, hasChallenge: challenge });
        })();
        """
        guard let raw = await webView.evaluateJavaScriptString(script),
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return PageSnapshot(
            readyState: dict["readyState"] as? String ?? "",
            title: dict["title"] as? String ?? "",
            bodyText: dict["bodyText"] as? String ?? "",
            htmlHead: dict["htmlHead"] as? String ?? "",
            hasChallenge: dict["hasChallenge"] as? Bool ?? false
        )
    }

    /// 自动确认年龄门：优先命中站点确认按钮（JavPlayPro 为 `#btn-age-confirm` + `confirmAgeGate()`），
    /// 再兜底在年龄门浮层内按中英文确认文案找按钮；不可见元素不点。
    private func autoConfirmAgeGate() async -> AgeGateResult? {
        let script = """
        (function(){
          function visible(el) {
            if (!el) return false;
            try {
              var s = window.getComputedStyle(el);
              if (!s) return false;
              if (s.display === 'none' || s.visibility === 'hidden' || parseFloat(s.opacity || '1') < 0.05) return false;
              var r = el.getBoundingClientRect();
              return r.width > 4 && r.height > 4;
            } catch (e) { return false; }
          }
          function trigger(el, name) {
            if (!el || !visible(el)) return null;
            try { if (el.focus) el.focus(); } catch (e) {}
            try { el.click(); } catch (e) {
              try { el.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window })); } catch (e2) {}
            }
            return name || (el.id ? ('#' + el.id) : String(el.tagName || 'element').toLowerCase());
          }
          try {
            var direct = ['#btn-age-confirm', '#age-gate-confirm', '#ageGateConfirm', '#age-confirm', '[data-age-confirm]', '[data-age-gate-accept]', '.age-gate__accept', '#age-gate-overlay button[type="submit"]', '.age-gate-confirm', 'dialog.gate .actions button.primary', 'dialog.gate button.primary', '.gate .actions button.primary', 'dialog.gate button'];
            for (var i = 0; i < direct.length; i++) {
              var el = document.querySelector(direct[i]);
              if (el && visible(el)) {
                var hit = trigger(el, direct[i]);
                if (hit) return JSON.stringify({ clicked: true, selector: hit });
              }
            }
            var overlays = ['#age-gate-overlay', '[data-age-gate]', '[id*="age-gate"]', '[id*="ageGate"]', '[class*="age-gate"]', '[class*="agegate"]', 'dialog.gate', 'dialog[open].gate', '.gate'];
            for (var k = 0; k < overlays.length; k++) {
              var ov = document.querySelector(overlays[k]);
              if (!ov || !visible(ov)) continue;
              var txt = String(ov.innerText || '').toLowerCase();
              if (!/(18|成年|年龄|age)/.test(txt)) continue;
              var btns = ov.querySelectorAll('button, a, [role="button"], input[type="button"], input[type="submit"]');
              for (var b = 0; b < btns.length; b++) {
                var label = String(btns[b].innerText || btns[b].value || '').trim().toLowerCase();
                if (/年满|已满|周岁|进入|确认|同意|继续|confirm|enter|accept|adult|yes/.test(label) && visible(btns[b])) {
                  var hit2 = trigger(btns[b], 'text:' + label.slice(0, 24));
                  if (hit2) return JSON.stringify({ clicked: true, selector: hit2 });
                }
              }
              if (typeof window.confirmAgeGate === 'function') {
                try { window.confirmAgeGate(); } catch (e) {}
                return JSON.stringify({ clicked: true, selector: 'confirmAgeGate()' });
              }
            }
          } catch (e) {}
          return JSON.stringify({ clicked: false, selector: '' });
        })();
        """
        guard let raw = await webView.evaluateJavaScriptString(script),
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let clicked = dict["clicked"] as? Bool ?? false
        return AgeGateResult(clicked: clicked, selector: dict["selector"] as? String ?? "")
    }

    private static func jsString(_ text: String) -> String {
        if let data = try? JSONEncoder().encode(text), let string = String(data: data, encoding: .utf8) {
            return string
        }
        return "\"\""
    }

    func logShareGuardEvent(type: String, detail: String, href: String) {
        MOMRuntimeLog.log("[Gate][分享拦截监测] host=\(host) type=\(type) detail=\(detail) page=\(href)")
    }

    // MARK: 分享拦截（隐藏 WebView 禁止调用 Web Share API）

    private static let shareGuardScript = #"""
    (function(){
      if (window.__momShareGuardInstalled) return;
      window.__momShareGuardInstalled = true;
      function report(type, detail) {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.momShareGuard) {
            window.webkit.messageHandlers.momShareGuard.postMessage({
              type: type,
              detail: String(detail || '').slice(0, 200),
              href: String(location.href || '').slice(0, 300)
            });
          }
        } catch (e) {}
      }
      try {
        var blockedShare = function(data) {
          report('navigator.share-blocked', (data && (data.url || data.title)) || '');
          return Promise.reject(new DOMException('Share disabled in hidden gate webview', 'NotAllowedError'));
        };
        try {
          Object.defineProperty(navigator, 'share', { configurable: true, writable: true, value: blockedShare });
        } catch (e1) {
          try { navigator.share = undefined; } catch (e2) {}
        }
        try {
          Object.defineProperty(navigator, 'canShare', { configurable: true, writable: true, value: function(){ return false; } });
        } catch (e3) {}
      } catch (e) {}
      try {
        document.addEventListener('click', function(ev) {
          var target = ev.target && typeof ev.target.closest === 'function'
            ? ev.target.closest('[data-share-trigger], .share-btn, [data-share-system], a[href*="twitter.com/intent"], a[href*="t.me/share"]')
            : null;
          if (!target) return;
          ev.preventDefault();
          ev.stopImmediatePropagation();
          report('share-trigger-blocked', (target.getAttribute && (target.getAttribute('data-share-title') || target.getAttribute('title') || target.getAttribute('aria-label'))) || 'share-trigger');
        }, true);
      } catch (e) {}
    })();
    """#

    // MARK: WKNavigationDelegate

    public func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if let response = navigationResponse.response as? HTTPURLResponse {
            lastStatusCode = response.statusCode
            lastResponseURL = response.url
        }
        decisionHandler(.allow)
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        didStartLoading = true
        navigationFinished = false
        navigationError = nil
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationFinished = true
        didStartLoading = false
        lastResponseURL = webView.url ?? lastResponseURL
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        navigationError = error
        navigationFinished = true
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        navigationError = error
        navigationFinished = true
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        navigationError = MOMGateError.network("WebKit 内容进程被系统终止")
        navigationFinished = true
    }
}

// MARK: - 消息转发（避免创建顺序问题）

final class MOMTurnstileMessageRelay: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - 分享拦截消息转发

final class MOMGateShareGuardRelay: NSObject, WKScriptMessageHandler {
    weak var owner: MOMGateWebSession?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "momShareGuard" else { return }
        let payload = message.body as? [String: Any] ?? [:]
        let type = payload["type"] as? String ?? "unknown"
        let detail = payload["detail"] as? String ?? ""
        let href = payload["href"] as? String ?? ""
        Task { @MainActor [weak self] in
            self?.owner?.logShareGuardEvent(type: type, detail: detail, href: href)
        }
    }
}
