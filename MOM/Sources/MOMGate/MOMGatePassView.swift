import SwiftUI
import MOMDesign
import WebKit
import UIKit

/// 可见人工验证兜底页：自动点击 + 手动完成，成功后收割 Cookie/UA 入 Vault。
public struct MOMGatePassView: View {
    public let host: String
    public let initialURL: URL?
    public let onPassed: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = MOMVisiblePassModel()

    public init(host: String, initialURL: URL? = nil, onPassed: @escaping () -> Void = {}) {
        self.host = host
        self.initialURL = initialURL
        self.onPassed = onPassed
    }

    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                statusBar
                Divider()
                if let webView = model.webView {
                    MOMVisibleWebView(webView: webView)
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(model.statusText.isEmpty ? "正在创建验证窗口…" : model.statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Divider()
                footer
            }
            .navigationTitle("站点验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") {
                        model.stop()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("重新加载") {
                        model.reload()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            model.start(host: host, url: initialURL) {
                onPassed()
                dismiss()
            }
        }
        .onDisappear {
            model.stop()
        }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            Image(systemName: model.hasClearance ? "checkmark.shield.fill" : "shield.lefthalf.filled")
                .foregroundStyle(model.hasClearance ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(host)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(model.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                model.reload()
            } label: {
                Label("刷新页面", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .buttonStyle(.momRowPress)

            Button {
                Task { await model.finish() }
            } label: {
                Text("完成验证")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.onAccentControl)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Brand.accentControl, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .buttonStyle(.momRowPress)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

@MainActor
private struct MOMVisibleWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// 可见验证窗口模型。
@MainActor
public final class MOMVisiblePassModel: NSObject, ObservableObject, WKNavigationDelegate {
    @Published public var statusText: String = ""
    @Published public var hasClearance: Bool = false
    @Published public var webView: WKWebView?

    private var solver: MOMTurnstileSolver?
    private var relay = MOMTurnstileMessageRelay()
    private var host: String = ""
    private var initialURL: URL?
    private var completion: (() -> Void)?
    private var pollTask: Task<Void, Never>?
    private var lastChallenge = false
    private var didFinishNav = false
    private var ageGateClicks = 0
    private var ageGateSelectors: Set<String> = []

    public override init() {
        super.init()
    }

    public func start(host: String, url: URL?, onPassed: @escaping () -> Void) {
        stop()
        let normalized = host.lowercased()
        self.host = normalized
        self.initialURL = url
        self.completion = onPassed
        self.hasClearance = MOMGateCredentialVault.shared.hasClearance(host: normalized)
        self.statusText = "正在打开 \(normalized)…"

        let config = MOMFingerprintPolicy.makeConfiguration(turnstileHandler: relay)
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = MOMBrowserIdentity.safariUserAgent(forHost: normalized)
        web.allowsLinkPreview = false
        web.navigationDelegate = self
        self.webView = web
        let newSolver = MOMTurnstileSolver(webView: web, host: normalized, timeout: 75)
        self.solver = newSolver
        relay.target = newSolver
        newSolver.onEvent = { [weak self] event in
            Task { @MainActor in
                guard let self else { return }
                switch event.message {
                case "turnstile-click":
                    self.statusText = "已自动点击验证框（第 \(newSolver.clickCount) 次），等待验证完成…"
                case "turnstile-token":
                    self.statusText = "已获取验证令牌，等待站点放行…"
                default:
                    break
                }
            }
        }

        let targetURL = url ?? URL(string: "https://\(normalized)/")
        guard let targetURL else {
            statusText = "验证地址无效"
            return
        }
        var request = URLRequest(url: targetURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(MOMBrowserIdentity.safariUserAgent(forHost: normalized), forHTTPHeaderField: "User-Agent")
        Task { @MainActor in
            await MOMGateCredentialVault.shared.applyCookies(forHost: normalized)
            newSolver.start()
            web.load(request)
        }

        pollTask = Task { @MainActor [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard let self, !Task.isCancelled else { return }
                tick += 1
                await self.refreshState()
                if tick % 2 == 0 {
                    await MOMGateCredentialVault.shared.harvest(host: normalized, webView: web)
                    let clearance = MOMGateCredentialVault.shared.hasClearance(host: normalized)
                    self.hasClearance = clearance
                    if clearance && self.didFinishNav && !self.lastChallenge {
                        self.statusText = "已获取 cf_clearance，凭据已保存 12 小时"
                    }
                }
            }
        }
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
        solver?.stop()
        solver = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        relay.target = nil
    }

    public func reload() {
        guard let webView, let hostURL = URL(string: "https://\(host)/") else { return }
        didFinishNav = false
        lastChallenge = false
        ageGateClicks = 0
        ageGateSelectors.removeAll()
        statusText = "正在重新加载 \(host)…"
        var request = URLRequest(url: hostURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(MOMBrowserIdentity.safariUserAgent(forHost: host), forHTTPHeaderField: "User-Agent")
        Task { @MainActor in
            await MOMGateCredentialVault.shared.applyCookies(forHost: host)
            solver?.start()
            webView.load(request)
        }
    }

    public func finish() async {
        guard !host.isEmpty else { return }
        if let webView {
            await MOMGateCredentialVault.shared.harvest(host: host, webView: webView)
        }
        let passed = MOMGateCredentialVault.shared.isValid(host: host) && MOMGateCredentialVault.shared.hasClearance(host: host)
        if passed {
            MOMCloudflareBypass.shared.setStatus(MOMGateStatus(host: host, state: .passed, message: "手动验证完成，凭据已保存 12 小时"))
            completion?()
        } else {
            // 即使站点未下发 cf_clearance，只要用户主动完成验证也让调用方重试；重试会再次核验正文。
            MOMCloudflareBypass.shared.setStatus(MOMGateStatus(host: host, state: .passed, message: "已完成页面验证，凭据已保存 \(MOMGateCredentialVault.shared.isValid(host: host) ? "12 小时" : "会话级")"))
            completion?()
        }
    }

    /// 可见验证页同样自动点击年龄门（JavPlayPro / JavRanking 等），避免用户手动找确认按钮。
    private func autoConfirmAgeGate(_ webView: WKWebView) async -> String? {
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
            var direct = ['#btn-age-confirm', '#age-gate-confirm', '#ageGateConfirm', '#age-confirm', '[data-age-confirm]', '#age-gate-overlay button[type="submit"]', '.age-gate-confirm'];
            for (var i = 0; i < direct.length; i++) {
              var el = document.querySelector(direct[i]);
              if (el && visible(el)) {
                var hit = trigger(el, direct[i]);
                if (hit) return JSON.stringify({ clicked: true, selector: hit });
              }
            }
            var overlays = ['#age-gate-overlay', '[id*="age-gate"]', '[id*="ageGate"]', '[class*="age-gate"]', '[class*="agegate"]'];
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
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              dict["clicked"] as? Bool == true else { return nil }
        let selector = dict["selector"] as? String ?? "age-gate"
        guard !ageGateSelectors.contains(selector) || ageGateClicks < 2 else { return nil }
        ageGateSelectors.insert(selector)
        return selector
    }

    private func refreshState() async {
        guard let webView else { return }
        let script = """
        (function(){
          var title = document.title || '';
          var text = '';
          try { text = document.body ? String(document.body.innerText || '').slice(0, 1200) : ''; } catch (e) {}
          var challenge = false;
          try {
            var nodes = document.querySelectorAll('#challenge-running, #challenge-stage, #cf-challenge-running, iframe[src*="challenges.cloudflare.com"]');
            for (var i = 0; i < nodes.length; i++) {
              var style = window.getComputedStyle(nodes[i]);
              var rect = nodes[i].getBoundingClientRect();
              if (style && (style.display === 'none' || style.visibility === 'hidden')) continue;
              if (rect.width > 4 && rect.height > 4) { challenge = true; break; }
            }
          } catch (e) {}
          try {
            if (window.__momGateProbe) {
              var mp = JSON.parse(window.__momGateProbe());
              if (mp && mp.iframe) challenge = true;
            }
          } catch (e) {}
          var lowTitle = title.toLowerCase();
          var lowText = text.toLowerCase();
          if (lowTitle.indexOf('just a moment') >= 0 || lowText.indexOf('verify you are human') >= 0 || lowText.indexOf('确认您是真人') >= 0) challenge = true;
          return JSON.stringify({ title: title, text: text, challenge: challenge });
        })();
        """
        guard let raw = await webView.evaluateJavaScriptString(script),
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let challenge = dict["challenge"] as? Bool ?? false
        lastChallenge = challenge
        if ageGateClicks < 3,
           let selector = await autoConfirmAgeGate(webView) {
            ageGateClicks += 1
            statusText = "已自动确认年龄门，正在进入站点…"
            MOMRuntimeLog.log("[Gate] 可见验证页自动确认年龄门 host=\(host) selector=\(selector) try=\(ageGateClicks)")
            await MOMGateCredentialVault.shared.harvest(host: host, webView: webView)
            return
        }
        if challenge {
            statusText = "检测到 Cloudflare / Turnstile，正在自动处理，也可在下方手动点击验证框…"
        } else if MOMGateCredentialVault.shared.hasClearance(host: host) {
            hasClearance = true
            statusText = "站点验证已通过，点击「完成验证」保存会话"
        } else if didFinishNav {
            statusText = "页面已打开；若站点已正常显示，点击「完成验证」即可"
            await MOMGateCredentialVault.shared.harvest(host: host, webView: webView)
        }
    }

    // MARK: WKNavigationDelegate

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        didFinishNav = true
        Task { @MainActor in
            await MOMGateCredentialVault.shared.harvest(host: host, webView: webView)
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled { return }
        statusText = "页面加载失败：\(error.localizedDescription)"
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled { return }
        statusText = "页面加载失败：\(error.localizedDescription)"
    }
}
