import Foundation
import UIKit
import WebKit

/// 5.1 `PeachMediaSniffer` 的 Swift 等价实现。
/// 黄果条目本身是 `peachhg://` 内部路由，没有网页详情页；此实现只对 http(s) 详情生效，
/// 与 5.1 一致：非 http(s) 直接返回空，由调用方给出「本源不支持网页嗅探」的明确错误。
@MainActor
final class HGMediaSniffer {
    static let shared = HGMediaSniffer()

    private var sessions: [UUID: HGMediaSniffSession] = [:]

    private init() {}

    func sniff(detailURL: URL, timeout: TimeInterval = 18) async -> [URL] {
        guard let scheme = detailURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              detailURL.host?.isEmpty == false else {
            return []
        }

        let id = UUID()
        return await withCheckedContinuation { continuation in
            let session = HGMediaSniffSession(url: detailURL, timeout: timeout) { [weak self] urls in
                self?.sessions.removeValue(forKey: id)
                continuation.resume(returning: urls)
            }
            sessions[id] = session
            session.start()
        }
    }
}

@MainActor
private final class HGMediaSniffSession: NSObject, WKNavigationDelegate {
    private let url: URL
    private let timeout: TimeInterval
    private let completion: ([URL]) -> Void

    private var webView: WKWebView?
    private var ordered: [URL] = []
    private var seen = Set<String>()
    private var finished = false
    private var timers: [Task<Void, Never>] = []

    init(url: URL, timeout: TimeInterval, completion: @escaping ([URL]) -> Void) {
        self.url = url
        self.timeout = timeout
        self.completion = completion
        super.init()
    }

    func start() {
        let controller = WKUserContentController()
        controller.addUserScript(
            WKUserScript(
                source: Self.hookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all

        let web = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 2, height: 2),
            configuration: configuration
        )
        web.alpha = 0.01
        web.isUserInteractionEnabled = false
        web.navigationDelegate = self
        webView = web
        keyWindow?.addSubview(web)

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(HGService.shared.userAgent, forHTTPHeaderField: "User-Agent")
        web.load(request)

        // 与 5.1 相同的 1.5 / 4 / 8 秒探测、18 秒收口。
        for delay in [1.5, 4.0, 8.0] {
            timers.append(Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.probe(attempt: delay >= 8.0 ? 2 : (delay >= 4.0 ? 1 : 0))
            })
        }
        timers.append(Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: UInt64(self.timeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self.finish()
        })
    }

    private var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }

    private func probe(attempt: Int) {
        guard !finished, let webView else { return }
        webView.evaluateJavaScript(Self.collectScript) { [weak self] result, _ in
            Task { @MainActor in
                guard let self, !self.finished else { return }
                if let list = result as? [String] {
                    for text in list {
                        let lower = text.lowercased()
                        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { continue }
                        guard lower.contains(".m3u8") || lower.contains(".mp4") else { continue }
                        guard !self.seen.contains(text), let url = URL(string: text), url.host != nil else { continue }
                        self.seen.insert(text)
                        self.ordered.append(url)
                    }
                }
                if attempt >= 2, !self.ordered.isEmpty {
                    self.finish()
                }
            }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        timers.forEach { $0.cancel() }
        timers.removeAll()
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        let result = ordered
        ordered.removeAll()
        completion(result)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        HGLog.write("网页嗅探导航失败：\(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        HGLog.write("网页嗅探预加载失败：\(error.localizedDescription)")
    }

    private static let hookScript = #"""
    (function(){
      window.__hgMedia = {};
      var add = function(u){
        try {
          if (typeof u === 'string' && /^https?:\/\//i.test(u) && /\.(m3u8|mp4)(\?|$)/i.test(u)) {
            window.__hgMedia[u] = 1;
          }
        } catch (e) {}
      };
      var originalFetch = window.fetch;
      if (originalFetch) {
        window.fetch = function(){
          try {
            var a = arguments[0];
            add(typeof a === 'string' ? a : (a && a.url));
          } catch (e) {}
          return originalFetch.apply(this, arguments);
        };
      }
      var originalOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(){
        try { add(arguments[1]); } catch (e) {}
        return originalOpen.apply(this, arguments);
      };
      window.__hgScan = function(){
        try {
          var nodes = document.querySelectorAll('video,source');
          for (var i = 0; i < nodes.length; i++) {
            add(nodes[i].currentSrc || nodes[i].src || nodes[i].getAttribute('src'));
          }
          var resources = performance.getEntriesByType('resource') || [];
          for (var j = 0; j < resources.length; j++) {
            add(resources[j].name);
          }
        } catch (e) {}
        return Object.keys(window.__hgMedia);
      };
    })();
    """#

    private static let collectScript = "window.__hgScan ? window.__hgScan() : []"
}