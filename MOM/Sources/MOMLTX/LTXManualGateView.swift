import SwiftUI
import WebKit
import MOMDesign
import MOMGate

/// LTX 手动过门：完整可见 WKWebView，系统原生 Safari UA 与未注入脚本的干净 WebKit 指纹。
/// 不隐藏浏览器、不自动点击任何页面按钮；由用户亲自完成年龄确认与 Turnstile，
/// 页面恢复到应用正文并下发验证 Cookie 后自动收割凭证并返回封面列表。
struct LTXManualGateView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var statusText = "请在下方浏览器中手动完成验证"
    let onVerified: () -> Void

    var body: some View {
        NavigationView {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()
                VStack(spacing: 0) {
                    LTXManualGateWebView(statusText: $statusText) {
                        onVerified()
                    }
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, Space.md)
                    .padding(.vertical, 10)
                }
            }
            .navigationTitle("LTX 手动过门")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

private struct LTXManualGateWebView: UIViewRepresentable {
    @Binding var statusText: String
    let onVerified: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onVerified: onVerified, statusText: $statusText)
    }

    @MainActor
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsInlineMediaPlayback = false
        config.allowsPictureInPictureMediaPlayback = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = MOMBrowserIdentity.safariUserAgent(forHost: LTXGateSession.host)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.isOpaque = true
        webView.backgroundColor = .systemBackground
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        var request = URLRequest(url: URL(string: LTXGateSession.origin)!)
        request.setValue(MOMBrowserIdentity.safariUserAgent(forHost: LTXGateSession.host), forHTTPHeaderField: "User-Agent")
        request.setValue(MOMBrowserIdentity.acceptLanguage, forHTTPHeaderField: "Accept-Language")
        webView.load(request)
        context.coordinator.startPolling()
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let onVerified: () -> Void
        let statusText: Binding<String>
        weak var webView: WKWebView?
        private var pollTask: Task<Void, Never>?
        private var finished = false
        private var readyStreak = 0

        init(onVerified: @escaping () -> Void, statusText: Binding<String>) {
            self.onVerified = onVerified
            self.statusText = statusText
        }

        func startPolling() {
            stop()
            pollTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    guard let self, !self.finished, let webView = self.webView else { continue }
                    await self.check(webView: webView)
                }
            }
        }

        func stop() {
            pollTask?.cancel()
            pollTask = nil
        }

        private func check(webView: WKWebView) async {
            let script = """
            (function(){
              try {
                var text = document.body ? String(document.body.innerText || '').trim() : '';
                var blocking = document.querySelector('.boot.human-check, dialog.gate, .boot');
                var frame = document.querySelector('iframe[src*="challenges.cloudflare.com"], .cf-turnstile iframe, .hc-widget iframe');
                var visibleFrame = false;
                try {
                  if (frame) {
                    var r = frame.getBoundingClientRect();
                    var s = window.getComputedStyle(frame);
                    visibleFrame = r.width > 4 && r.height > 4 && s.display !== 'none' && s.visibility !== 'hidden';
                  }
                } catch (e) {}
                if ((document.readyState || '') !== 'complete') return 'loading';
                if (text.length <= 30) return 'wait';
                if (blocking || visibleFrame) return 'gate';
                return 'ready';
              } catch (e) { return 'wait'; }
            })();
            """
            let state = await webView.evaluateJavaScriptString(script, timeout: 1.5)
            if state == "gate" || state == "loading" {
                readyStreak = 0
                statusText.wrappedValue = "请在页面中完成年龄确认与人机验证，验证通过后自动返回"
                return
            }
            guard state == "ready" else {
                readyStreak = 0
                return
            }
            readyStreak += 1
            guard readyStreak >= 2 else { return }
            await MOMGateCredentialVault.shared.harvest(host: LTXGateSession.host, webView: webView)
            let header = MOMGateCredentialVault.shared.cookieHeader(forHost: LTXGateSession.host) ?? ""
            guard LTXGateSession.hasSessionCookie(header) else {
                statusText.wrappedValue = "页面已就绪，等待站点下发验证凭证…"
                return
            }
            guard LTXGateSession.shared.markManualVerified(cookieHeader: header) else { return }
            MOMRuntimeLog.log("[LTX] 手动过门成功 cookies=\(LTXGateSession.cookieNameList(header))")
            guard !finished else { return }
            finished = true
            stop()
            statusText.wrappedValue = "验证成功，正在返回 LTX 封面列表"
            onVerified()
        }
    }
}