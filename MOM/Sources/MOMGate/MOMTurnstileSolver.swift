import Foundation
import WebKit
import UIKit
import MOMDesign

/// Cloudflare Turnstile 自动点击器（移植 5.1 PeachTurnstileSolver 的 DOM / 跨 frame 点击策略）。
/// 脚本注入所有 frame：在 Turnstile api.js 完成装载后再包装 render 捕获 token/error-callback，
/// 向原生回传 checkbox 矩形；原生定时触发 `__momGateClickAll`，主 frame 通过 postMessage
/// 通知所有子 frame 各自点击，绕开跨域 iframe 不能直接访问 DOM 的限制；页面内合成
/// pointer/mouse 事件并只派发一次 click，避免复选框被连续点击两次而还原。
/// Turnstile 2026 使用 closed shadow root 挂载 iframe，`document.querySelector` 与 `window.frames`
/// 都看不到，因此 documentStart 先包装 `Element.prototype.attachShadow` 保存 shadowRoot 引用，
/// 再从其内部 iframe 的 contentWindow 发送点击请求。
///
/// 安全边界：只对确认存在 Turnstile / Cloudflare 挑战组件的页面执行点击，
/// 且只允许点击挑战容器内的控件；分享、磁力、外部链接及普通页面按钮一律跳过并记录监测日志。
@MainActor
public final class MOMTurnstileSolver: NSObject, WKScriptMessageHandler {
    public struct Rect: Sendable, Equatable {
        public let x: CGFloat
        public let y: CGFloat
        public let width: CGFloat
        public let height: CGFloat
    }

    public struct Event: Sendable {
        public let message: String
        public let rect: Rect?
        public let token: String?
    }

    public private(set) var token: String?
    public private(set) var clickCount: Int = 0
    public private(set) var attemptCount: Int = 0
    public private(set) var sawCheckbox: Bool = false
    public var onEvent: ((Event) -> Void)?

    /// 最近一次自动点击实际命中的目标摘要（用于日志监测）。
    public private(set) var lastClickedTargets: [String] = []
    /// 最近一次自动点击被安全边界拦截的目标摘要（例如 JavRanking 分享按钮）。
    public private(set) var lastBlockedTargets: [String] = []
    public private(set) var lastClickSkipReason: String?

    public let maxAttempts = 3
    public let clickInterval: TimeInterval = 2.2
    public let totalTimeout: TimeInterval

    private weak var webView: WKWebView?
    public let host: String
    private var timer: Timer?
    private var startedAt: Date?
    private var lastClickAt: Date?
    private var stopped = false
    private var probeInFlight = false
    /// nil 表示尚未完成首轮探测；false 表示当前页没有挑战组件，禁止发起任何自动点击。
    private var pageHasChallengeWidget: Bool?
    /// 挑战 iframe / checkbox 真正进入 DOM 且可见后才消耗 3 次点击机会，避免慢网下
    /// 首次探测就把重试次数用在控件尚未渲染的阶段。
    private var pageHasInteractiveTarget = false
    private var didLogNonChallengePage = false

    public init(webView: WKWebView, host: String, timeout: TimeInterval = 40) {
        self.webView = webView
        self.host = host
        self.totalTimeout = timeout
        super.init()
    }

    /// 注入所有 frame 的 user script；必须和 message handler `momGate` 一起注册。
    public static func userScript() -> WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    public static func add(to controller: WKUserContentController) {
        controller.addUserScript(userScript())
        let bridge = MOMGateMessageBridge()
        controller.add(bridge, name: "momGateBridge")
    }

    public func start() {
        stopped = false
        probeInFlight = false
        startedAt = Date()
        lastClickAt = nil
        token = nil
        clickCount = 0
        attemptCount = 0
        sawCheckbox = false
        pageHasChallengeWidget = nil
        pageHasInteractiveTarget = false
        didLogNonChallengePage = false
        lastClickedTargets = []
        lastBlockedTargets = []
        lastClickSkipReason = nil
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.65, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        // 首次探测稍等页面 DOM 就绪。
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard let self, !self.stopped else { return }
            self.probe(clickIfNeeded: false)
        }
    }

    public func stop() {
        stopped = true
        probeInFlight = false
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard !stopped else { return }
        if MOMBackgroundWorkGovernor.shared.isHeavyWorkActive {
            stop()
            return
        }
        guard let startedAt else { return }
        let elapsed = Date().timeIntervalSince(startedAt)
        if elapsed >= totalTimeout {
            stop()
            return
        }
        if let token, !token.isEmpty {
            return
        }
        // 上一轮 JS 还没返回（WebContent 被重脚本卡住）时绝不再排新的 evaluateJavaScript，
        // 否则每 0.65s 一次的探针会无限堆积，最终把 WebKit UI 进程/主线程拖死。
        guard !probeInFlight else { return }
        let shouldClick: Bool
        if attemptCount < maxAttempts, pageHasChallengeWidget == true, pageHasInteractiveTarget {
            let sinceLast = lastClickAt.map { Date().timeIntervalSince($0) } ?? clickInterval
            shouldClick = sinceLast >= clickInterval
        } else {
            shouldClick = false
        }
        probe(clickIfNeeded: shouldClick)
    }

    private func probe(clickIfNeeded: Bool) {
        guard !stopped, !probeInFlight, let webView else { return }
        probeInFlight = true
        if clickIfNeeded {
            attemptCount += 1
            lastClickAt = Date()
        }
        let script = """
        (function(){
          var probe = null;
          try { probe = window.__momGateProbe ? window.__momGateProbe() : null; } catch (e) {}
          var token = '';
          try { token = window.__momGateToken ? window.__momGateToken() : ''; } catch (e) {}
          if (!token) {
            try {
              var input = document.querySelector('[name="cf-turnstile-response"]');
              token = input && input.value ? input.value : '';
            } catch (e) {}
          }
          if (\(clickIfNeeded ? "true" : "false")) {
            try { if (window.__momGateClickAll) window.__momGateClickAll(); } catch (e) {}
          }
          var lastClick = null;
          try { lastClick = window.__momGateLastClick || null; } catch (e) {}
          return JSON.stringify({ probe: probe || '', token: token, lastClick: lastClick });
        })();
        """
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            Task { @MainActor in
                guard let self else { return }
                self.probeInFlight = false
                guard !self.stopped else { return }
                guard let text = result as? String,
                      let data = text.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return
                }
                if let token = object["token"] as? String, !token.isEmpty, self.token == nil {
                    self.token = token
                    self.onEvent?(Event(message: "turnstile-token", rect: nil, token: token))
                }
                if let rawProbe = object["probe"] as? String,
                   !rawProbe.isEmpty,
                   let probeData = rawProbe.data(using: .utf8),
                   let probe = try? JSONSerialization.jsonObject(with: probeData) as? [String: Any] {
                    if let flag = probe["hasCheckbox"] as? Bool, flag, !self.sawCheckbox {
                        self.sawCheckbox = true
                        self.onEvent?(Event(message: "turnstile-checkbox-found", rect: nil, token: nil))
                    }
                    self.pageHasInteractiveTarget = probe["interactiveTarget"] as? Bool ?? false
                    if let needsClick = probe["needsChallengeClick"] as? Bool {
                        let readyState = (probe["ready"] as? String) ?? ""
                        if needsClick {
                            self.pageHasChallengeWidget = true
                        } else if readyState != "loading" {
                            self.pageHasChallengeWidget = false
                            if !self.didLogNonChallengePage {
                                self.didLogNonChallengePage = true
                                MOMRuntimeLog.log("[Gate][Turnstile监测] host=\(self.host) 页面无挑战组件，跳过自动点击 reason=no-challenge")
                            }
                        }
                    }
                }
                if let clickInfo = object["lastClick"] as? [String: Any] {
                    self.lastClickedTargets = (clickInfo["targets"] as? [String]) ?? []
                    self.lastBlockedTargets = (clickInfo["blocked"] as? [String]) ?? []
                    self.lastClickSkipReason = clickInfo["reason"] as? String
                }
                if clickIfNeeded {
                    self.clickCount += 1
                    let targets = self.lastClickedTargets.isEmpty ? "无" : self.lastClickedTargets.joined(separator: " | ")
                    let blocked = self.lastBlockedTargets.isEmpty ? "无" : self.lastBlockedTargets.joined(separator: " | ")
                    let reason = self.lastClickSkipReason ?? ""
                    let targetLog = String(targets.prefix(280))
                    let blockedLog = String(blocked.prefix(280))
                    MOMRuntimeLog.log("[Gate][Turnstile点击监测] host=\(self.host) attempt=\(self.attemptCount) targets=\(targetLog) blocked=\(blockedLog) skip=\(reason)")
                    self.onEvent?(Event(message: "turnstile-click", rect: nil, token: nil))
                }
            }
        }
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "momGate" else { return }
        guard let payload = message.body as? [String: Any] else { return }
        let type = payload["type"] as? String ?? ""
        if type == "turnstile-token" {
            let value = payload["token"] as? String ?? ""
            if !value.isEmpty {
                token = value
                onEvent?(Event(message: "turnstile-token", rect: nil, token: value))
            }
        } else if type == "turnstile-rect" {
            sawCheckbox = true
            var rect: Rect?
            if let raw = payload["rect"] as? [String: Any],
               let x = (raw["x"] as? NSNumber)?.doubleValue,
               let y = (raw["y"] as? NSNumber)?.doubleValue,
               let width = (raw["w"] as? NSNumber)?.doubleValue,
               let height = (raw["h"] as? NSNumber)?.doubleValue {
                rect = Rect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height))
            }
            onEvent?(Event(message: "turnstile-rect", rect: rect, token: nil))
        } else if type == "turnstile-error" {
            onEvent?(Event(message: "turnstile-error", rect: nil, token: payload["error"] as? String))
        } else if type == "click-result" {
            let clicked = payload["clicked"] as? Bool ?? false
            onEvent?(Event(message: clicked ? "click-hit" : "click-miss", rect: nil, token: nil))
        }
    }

    // MARK: - 注入脚本

    private static let source = #"""
    (function(){
      if (window.__momGateInstalled) return;
      window.__momGateInstalled = true;

      function post(payload) {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.momGate) {
            window.webkit.messageHandlers.momGate.postMessage(payload);
          }
        } catch (e) {}
      }

      // Turnstile 2026 在 closed shadow root 内创建 iframe；document.querySelector 与 window.frames
      // 均无法触达。documentStart 先保存 attachShadow 返回的 shadowRoot 引用。
      var capturedShadowRoots = [];
      try {
        var nativeAttachShadow = Element.prototype.attachShadow;
        if (typeof nativeAttachShadow === 'function' && !nativeAttachShadow.__momGateWrapped) {
          var wrappedAttachShadow = function(init) {
            var root = nativeAttachShadow.apply(this, arguments);
            try { capturedShadowRoots.push(root); } catch (e) {}
            return root;
          };
          wrappedAttachShadow.__momGateWrapped = true;
          try { Object.defineProperty(wrappedAttachShadow, 'name', { value: nativeAttachShadow.name || 'attachShadow', configurable: true }); } catch (e) {}
          try { Object.defineProperty(wrappedAttachShadow, 'length', { value: nativeAttachShadow.length || 1, configurable: true }); } catch (e) {}
          Element.prototype.attachShadow = wrappedAttachShadow;
        }
      } catch (e) {}

      function eachRoot(fn) {
        try { fn(document); } catch (e) {}
        for (var i = 0; i < capturedShadowRoots.length; i++) {
          try { fn(capturedShadowRoots[i]); } catch (e) {}
        }
      }

      function queryAll(selector) {
        var out = [];
        eachRoot(function(root) {
          try {
            var nodes = root.querySelectorAll(selector);
            for (var i = 0; i < nodes.length; i++) {
              if (out.indexOf(nodes[i]) < 0) out.push(nodes[i]);
            }
          } catch (e) {}
        });
        return out;
      }

      function isVisible(el) {
        if (!el) return false;
        var style = window.getComputedStyle(el);
        if (style && (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') < 0.05)) return false;
        var rect = el.getBoundingClientRect();
        return rect.width > 6 && rect.height > 6 && rect.bottom > 0 && rect.top < (window.innerHeight || 2000);
      }

      function rectOf(el) {
        var rect = el.getBoundingClientRect();
        return { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2, w: rect.width, h: rect.height };
      }

      function describeTarget(el) {
        if (!el) return 'unknown';
        try {
          var tag = String(el.tagName || 'node').toLowerCase();
          if (el.id) tag += '#' + el.id;
          var cls = typeof el.className === 'string' ? el.className : '';
          if (cls) tag += '.' + cls.trim().split(/\s+/).slice(0, 3).join('.');
          var text = String(el.innerText || el.getAttribute('aria-label') || el.getAttribute('title') || '').trim().replace(/\s+/g, ' ').slice(0, 42);
          if (text) tag += '[' + text + ']';
          return tag;
        } catch (e) { return 'node'; }
      }

      var challengeRootSelector = '.boot.human-check, .hc-widget, .ts-host, .ts-wrap, #challenge-stage, #challenge-running, .cf-turnstile, #turnstile-wrapper, [id*="turnstile" i], [class*="turnstile" i], [data-turnstile]';

      function inChallengeRoot(el) {
        if (!el) return false;
        try {
          if (typeof el.closest === 'function' && el.closest(challengeRootSelector)) return true;
          var node = el;
          while (node) {
            var root = node.getRootNode ? node.getRootNode() : null;
            if (root && root.host) {
              node = root.host;
              if (typeof node.closest === 'function' && node.closest(challengeRootSelector)) return true;
            } else {
              break;
            }
          }
        } catch (e) {}
        return false;
      }

      function isTurnstileFrame() {
        try {
          var host = String(location.hostname || '').toLowerCase();
          var path = String(location.pathname || '');
          return /(^|\.)challenges\.cloudflare\.com$/i.test(host) && (/\/turnstile\//i.test(path) || /challenge-platform/i.test(path));
        } catch (e) { return false; }
      }

      function hasChallengeWidget() {
        try {
          if (queryAll('.boot.human-check, .hc-widget, .ts-host, .ts-wrap, iframe[src*="challenges.cloudflare.com"], iframe[title*="challenge" i], iframe[title*="widget" i], iframe[title*="验证" i], #turnstile-wrapper, .cf-turnstile, #challenge-stage, #challenge-running, [name="cf-turnstile-response"], [id*="turnstile" i], [class*="turnstile" i], [data-turnstile]').length > 0) {
            return true;
          }
          var title = String(document.title || '');
          var text = String(document.body ? document.body.innerText : '').slice(0, 1200);
          return /just a moment|attention required|checking your browser|verify you are human|请稍候|确认您是真人|验证您是人类/i.test(title + ' ' + text);
        } catch (e) { return false; }
      }

      function isBlockedTarget(el) {
        if (!el || typeof el.closest !== 'function') return true;
        try {
          if (el.closest('[data-share-trigger], .share-btn, [data-share-system], [data-share-dialog], #global-share-dialog, .share-dialog, a[href*="twitter.com/intent"], a[href*="t.me/share"], a[href^="magnet:"], a[href^="ed2k:"], a[href*="keepshare.cc"]')) {
            return true;
          }
          var challengeRoot = inChallengeRoot(el);
          var tag = String(el.tagName || '').toLowerCase();
          if (tag === 'button' || tag === 'a') {
            return !challengeRoot;
          }
          if (window.top === window && (tag === 'input' || tag === 'label') && !challengeRoot) {
            return true;
          }
        } catch (e) { return true; }
        return false;
      }

      var selectors = [
        'input[type="checkbox"]',
        'label[for*="turnstile" i]',
        '.ctp-checkbox-label',
        'iframe[src*="challenges.cloudflare.com"]',
        'iframe[title*="challenge" i]',
        'iframe[title*="widget" i]',
        'iframe[title*="验证" i]',
        '#turnstile-wrapper',
        '.cf-turnstile',
        '#challenge-stage',
        '#challenge-running',
        '[role="checkbox"]'
      ];

      function candidates() {
        var result = [];
        for (var i = 0; i < selectors.length; i++) {
          var nodes = queryAll(selectors[i]);
          for (var j = 0; j < nodes.length; j++) {
            if (result.indexOf(nodes[j]) < 0) result.push(nodes[j]);
          }
        }
        return result;
      }

      function isToggleTarget(el) {
        if (!el) return false;
        try {
          var tag = String(el.tagName || '').toLowerCase();
          if (tag === 'label') return true;
          if (tag === 'input' && String(el.type || '').toLowerCase() === 'checkbox') return true;
          if (String(el.getAttribute('role') || '').toLowerCase() === 'checkbox') return true;
          if (el.classList && el.classList.contains('ctp-checkbox-label')) return true;
        } catch (e) {}
        return false;
      }

      function clickTarget(target, x, y) {
        if (!target) return false;
        if (isBlockedTarget(target)) {
          try {
            if (window.__momGateLastClick && window.__momGateLastClick.blocked.length < 6) {
              window.__momGateLastClick.blocked.push(describeTarget(target));
            }
          } catch (e) {}
          return false;
        }
        var opts = { bubbles: true, cancelable: true, view: window, clientX: x, clientY: y, button: 0, buttons: 1 };
        var ok = false;
        try {
          target.dispatchEvent(new PointerEvent('pointerdown', opts));
          target.dispatchEvent(new MouseEvent('mousedown', opts));
          ok = true;
        } catch (e) {}
        try {
          var upOpts = { bubbles: true, cancelable: true, view: window, clientX: x, clientY: y, button: 0, buttons: 0 };
          target.dispatchEvent(new PointerEvent('pointerup', upOpts));
          target.dispatchEvent(new MouseEvent('mouseup', upOpts));
          ok = true;
        } catch (e) {}
        // 只派发一次 click：合成 click 已经会触发 checkbox/label 的激活行为，
        // 再调用 target.click() 会把复选框点两次而还原为未选中。
        try {
          target.dispatchEvent(new MouseEvent('click', opts));
          ok = true;
        } catch (e) {}
        try {
          if (typeof target.focus === 'function') target.focus();
        } catch (e) {}
        if (ok) {
          try {
            if (window.__momGateLastClick && window.__momGateLastClick.targets.length < 6) {
              window.__momGateLastClick.targets.push(describeTarget(target));
            }
          } catch (e) {}
        }
        return ok;
      }

      function performClick(x, y) {
        window.__momGateLastClick = { targets: [], blocked: [], reason: '' };
        if (window.top === window && !hasChallengeWidget()) {
          window.__momGateLastClick.reason = 'no-challenge';
          return false;
        }
        if (window.top !== window && !isTurnstileFrame() && !hasChallengeWidget()) {
          window.__momGateLastClick.reason = 'not-challenge-frame';
          return false;
        }
        var clicked = false;
        if (typeof x === 'number' && typeof y === 'number' && isFinite(x) && isFinite(y)) {
          var hit = null;
          try { hit = document.elementFromPoint(x, y); } catch (e) {}
          if (hit) {
            clicked = clickTarget(hit, x, y) || clicked;
            if (clicked && isToggleTarget(hit)) return true;
          }
        }
        var list = candidates();
        var attempted = 0;
        for (var i = 0; i < list.length; i++) {
          var el = list[i];
          if (!isVisible(el)) continue;
          if (isBlockedTarget(el)) {
            try {
              if (window.__momGateLastClick.blocked.length < 6) {
                window.__momGateLastClick.blocked.push(describeTarget(el));
              }
            } catch (e) {}
            continue;
          }
          if (el.tagName && el.tagName.toLowerCase() === 'iframe') {
            // 挑战 iframe 本身不能通过 DOM click 触发内部复选框，交由子 frame 的 postMessage 点击。
            continue;
          }
          var r = rectOf(el);
          clicked = clickTarget(el, r.x, r.y) || clicked;
          attempted += 1;
          if (clicked && isToggleTarget(el)) break;
          if (attempted >= 4) break;
        }
        if (!clicked && window.__momGateLastClick.targets.length === 0 && !window.__momGateLastClick.reason) {
          window.__momGateLastClick.reason = 'no-safe-target';
        }
        return clicked;
      }

      function challengeFrameWindows() {
        var windows = [];
        var frames = queryAll('iframe');
        for (var i = 0; i < frames.length; i++) {
          var f = frames[i];
          var src = '';
          try { src = String(f.src || f.getAttribute('src') || ''); } catch (e) {}
          var title = '';
          try { title = String(f.getAttribute('title') || ''); } catch (e) {}
          if (!/challenges\.cloudflare\.com/i.test(src) && !/challenge|widget|验证/i.test(title)) continue;
          try {
            if (f.contentWindow && windows.indexOf(f.contentWindow) < 0) windows.push(f.contentWindow);
          } catch (e) {}
        }
        return windows;
      }

      window.addEventListener('message', function(event) {
        var data = event.data;
        if (!data || typeof data !== 'object') return;
        if (data.__momGateClickRequest) {
          var clicked = performClick(data.x, data.y);
          post({ type: 'click-result', clicked: clicked });
        } else if (data.__momGateRect) {
          post({ type: 'turnstile-rect', rect: data.__momGateRect, tag: data.tag || '' });
        }
      });

      window.__momGateClickAll = function() {
        var clicked = performClick();
        var windows = challengeFrameWindows();
        for (var i = 0; i < windows.length; i++) {
          try { windows[i].postMessage({ __momGateClickRequest: true }, '*'); } catch (e) {}
        }
        return clicked;
      };

      window.__momGateToken = function() {
        try {
          var inputs = queryAll('[name="cf-turnstile-response"]');
          for (var i = 0; i < inputs.length; i++) {
            if (inputs[i] && inputs[i].value) return String(inputs[i].value);
          }
        } catch (e) {}
        return '';
      };

      window.__momGateProbe = function() {
        var found = 0;
        var interactive = false;
        var list = candidates();
        for (var i = 0; i < list.length; i++) {
          if (isVisible(list[i]) && !isBlockedTarget(list[i])) {
            found += 1;
            var tag = String(list[i].tagName || '').toLowerCase();
            if (tag === 'iframe' || tag === 'input' || tag === 'label' || String(list[i].getAttribute('role') || '').toLowerCase() === 'checkbox') {
              interactive = true;
            }
          }
        }
        var iframe = queryAll('iframe[src*="challenges.cloudflare.com"], iframe[title*="challenge" i], iframe[title*="widget" i], iframe[title*="验证" i]')[0] || null;
        var rect = iframe ? rectOf(iframe) : null;
        if (rect && rect.w > 0 && rect.h > 0) interactive = true;
        return JSON.stringify({
          hasCheckbox: found > 0,
          interactiveTarget: interactive,
          needsChallengeClick: window.top !== window || hasChallengeWidget(),
          ready: String(document.readyState || ''),
          iframe: rect,
          title: document.title || '',
          body: document.body ? String(document.body.innerText || '').slice(0, 240) : ''
        });
      };

      window.__momGateFullscreenHint = function() {
        var list = candidates();
        for (var i = 0; i < list.length; i++) {
          if (!isVisible(list[i]) || isBlockedTarget(list[i])) continue;
          post({ type: 'turnstile-rect', rect: rectOf(list[i]), tag: list[i].tagName || '' });
        }
      };

      // hook turnstile.render 捕获 token / error-callback。
      // 关键：Turnstile api.js 通过 `'turnstile' in window` 判断是否已加载；documentStart
      // 绝不能预先 defineProperty(window, 'turnstile')，否则 api.js 会跳过 `window.turnstile=Fr`
      // 并留下 undefined，导致站点 `_D()` 的 onload reject「验证组件加载失败」。
      // 改为在 api.js 脚本 load 的捕获阶段立即包装，早于站点自己的 onload 回调。
      function wrapTurnstile(ts) {
        try {
          if (!ts || typeof ts.render !== 'function' || ts.render.__momWrapped) return;
          var originalRender = ts.render;
          var wrappedRender = function(container, options) {
            try {
              if (options && typeof options.callback === 'function' && !options.callback.__momWrapped) {
                var originalCallback = options.callback;
                var wrappedCallback = function(token) {
                  post({ type: 'turnstile-token', token: String(token || '') });
                  return originalCallback.apply(this, arguments);
                };
                wrappedCallback.__momWrapped = true;
                options.callback = wrappedCallback;
              }
              if (options && typeof options['error-callback'] === 'function' && !options['error-callback'].__momWrapped) {
                var originalError = options['error-callback'];
                var wrappedError = function(code) {
                  post({ type: 'turnstile-error', error: String(code || '') });
                  return originalError.apply(this, arguments);
                };
                wrappedError.__momWrapped = true;
                options['error-callback'] = wrappedError;
              }
              if (options && typeof options['expired-callback'] === 'function' && !options['expired-callback'].__momWrapped) {
                var originalExpired = options['expired-callback'];
                var wrappedExpired = function() {
                  post({ type: 'turnstile-error', error: 'expired' });
                  return originalExpired.apply(this, arguments);
                };
                wrappedExpired.__momWrapped = true;
                options['expired-callback'] = wrappedExpired;
              }
            } catch (e) {}
            return originalRender.apply(ts, arguments);
          };
          wrappedRender.__momWrapped = true;
          ts.render = wrappedRender;
        } catch (e) {}
      }

      function captureTurnstile() {
        try {
          var ts = window.turnstile;
          if (ts) wrapTurnstile(ts);
        } catch (e) {}
      }

      // 不预占 window.turnstile；等 api.js 执行完毕后的 load 事件捕获阶段再包装。
      try {
        document.addEventListener('load', function(event) {
          try {
            var target = event.target;
            if (target && target.tagName === 'SCRIPT') captureTurnstile();
          } catch (e) {}
        }, true);
      } catch (e) {}
      try {
        var observer = new MutationObserver(function() { captureTurnstile(); });
        observer.observe(document.documentElement || document, { childList: true, subtree: true });
      } catch (e) {}
      try {
        document.addEventListener('DOMContentLoaded', captureTurnstile);
        window.addEventListener('load', captureTurnstile);
      } catch (e) {}
      try {
        setInterval(captureTurnstile, 150);
      } catch (e) {}

      // 子 frame 把矩形回传顶层，脱离跨域限制。
      if (window.top !== window) {
        try {
          var list = candidates();
          for (var i = 0; i < list.length; i++) {
            if (isVisible(list[i]) && !isBlockedTarget(list[i])) {
              window.top.postMessage({ __momGateRect: rectOf(list[i]), tag: list[i].tagName || '' }, '*');
              break;
            }
          }
        } catch (e) {}
      }

      setTimeout(function() {
        try { window.__momGateFullscreenHint(); } catch (e) {}
      }, 1400);
      setTimeout(function() {
        try { window.__momGateFullscreenHint(); } catch (e) {}
      }, 3200);
    })();
    """#
}

/// `momGateBridge` 消息桥：供 evaluateAsyncJavaScriptString 的 Promise 结果回传。
public final class MOMGateMessageBridge: NSObject, WKScriptMessageHandler {
    public override init() { super.init() }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "momGateBridge" else { return }
        guard let payload = message.body as? [String: Any],
              let token = payload["token"] as? String else { return }
        let value = payload["value"] as? String
        Task { @MainActor in
            BridgeRegistry.shared.deliver(token: token, value: value)
        }
    }
}