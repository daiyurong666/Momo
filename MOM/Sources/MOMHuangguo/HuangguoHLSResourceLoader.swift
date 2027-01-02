import Foundation
import AVFoundation

/// 5.1 `PeachHuangguoResourceLoader` 同链路：
/// - 用 `momhg://` 自定义 scheme 截获 AVFoundation 的 HLS 请求；
/// - 播放列表由本机 `URLSession` 带防盗链头回源并改写全部 URI 为 `momhg://`；
/// - 分片 / 密钥 / 子播放列表通过 302 交还 AVFoundation 原生 HLS 栈，
///   绕开 URLSession 对 `tp*.hfdqcn.cn` 等分片域握手报 -1200 的 TLS 阻断。
final class HuangguoHLSResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    static let scheme = "momhg"
    private static let schemeParam = "momhg_scheme"
    private static let playlistParam = "momhg_playlist"
    private static let playlistLimit = 4 * 1024 * 1024

    private let queue = DispatchQueue(label: "mom.huangguo.hls.resource", qos: .userInitiated)
    private let lock = NSLock()
    private var states: [Int: State] = [:]
    private var session: URLSession!
    private var invalidated = false

    let asset: AVURLAsset
    let playbackURL: URL

    private final class State {
        let loadingRequest: AVAssetResourceLoadingRequest
        let remote: URL
        var task: URLSessionDataTask?
        var responseURL: URL?
        var data = Data()
        var error: Error?
        var finished = false

        init(loadingRequest: AVAssetResourceLoadingRequest, remote: URL) {
            self.loadingRequest = loadingRequest
            self.remote = remote
        }
    }

    init(remoteURL: URL) {
        let proxy = Self.proxyURL(for: remoteURL, playlist: Self.isPlaylistURL(remoteURL)) ?? remoteURL
        self.playbackURL = proxy
        self.asset = AVURLAsset(url: proxy, options: [:])
        super.init()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.httpMaximumConnectionsPerHost = 4
        // 与黄果网关保持一致：iOS 27 的 URLSession 默认 TLS 1.3 在黄果播放列表域会握手 -1200。
        configuration.tlsMaximumSupportedProtocolVersion = .TLSv12
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.qualityOfService = .userInitiated
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    deinit {
        invalidated = true
        asset.resourceLoader.setDelegate(nil, queue: nil)
        session.invalidateAndCancel()
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard !invalidated, let url = loadingRequest.request.url else { return false }
        guard let remote = Self.remoteURL(from: url) else {
            loadingRequest.finishLoading(with: Self.error(1, "黄果播放子资源不是有效代理地址"))
            return true
        }
        if !Self.isPlaylistProxyURL(url) {
            // 兜底：正常情况下播放列表里的 key/分片已被改写到本机网关（http://127.0.0.1），
            // 不会再进入这里。若仍有 momhg:// 子资源，302 到本机网关而不是直连黄果 CDN，
            // 避免 AVFoundation 原生 TLS 在黄果域再次 -1200/-1202。
            if let local = HGHLSGateway.shared.proxyURLForResource(remote) {
                loadingRequest.redirect = URLRequest(url: local, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                loadingRequest.response = HTTPURLResponse(
                    url: local,
                    statusCode: 302,
                    httpVersion: nil,
                    headerFields: ["Location": local.absoluteString]
                )
                loadingRequest.finishLoading()
                return true
            }
            let fallback = HGPlainHTTP.plainURL(for: remote) ?? remote
            var redirect = URLRequest(url: fallback, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            redirect.httpMethod = "GET"
            for (field, value) in HGService.shared.mediaHeaders(for: remote) {
                redirect.setValue(value, forHTTPHeaderField: field)
            }
            loadingRequest.redirect = redirect
            loadingRequest.response = HTTPURLResponse(
                url: fallback,
                statusCode: 302,
                httpVersion: nil,
                headerFields: ["Location": fallback.absoluteString]
            )
            loadingRequest.finishLoading()
            return true
        }

        let state = State(loadingRequest: loadingRequest, remote: remote)
        let request = makePlaylistRequest(remote)
        let task = session.dataTask(with: request)
        state.task = task
        lock.lock()
        states[task.taskIdentifier] = state
        lock.unlock()
        HGLog.write("黄果资源加载器播放列表请求 host=\(remote.host ?? "-") path=\(remote.path.prefix(64))")
        task.resume()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        lock.lock()
        let target = states.values.first { $0.loadingRequest === loadingRequest }
        if let target {
            target.finished = true
            target.task?.cancel()
            if let id = target.task?.taskIdentifier {
                states.removeValue(forKey: id)
            }
        }
        lock.unlock()
    }

    private func makePlaylistRequest(_ remote: URL) -> URLRequest {
        var request = URLRequest(url: remote, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        for (field, value) in HGService.shared.mediaHeaders(for: remote) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        return request
    }

    private func state(for task: URLSessionTask) -> State? {
        lock.lock()
        defer { lock.unlock() }
        return states[task.taskIdentifier]
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let state = state(for: dataTask), !state.finished else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            state.error = Self.error(2, "黄果播放列表没有 HTTP 响应")
            completionHandler(.cancel)
            return
        }
        state.responseURL = http.url ?? state.remote
        guard (200..<300).contains(http.statusCode) else {
            state.error = Self.error(http.statusCode, "黄果播放列表返回 HTTP \(http.statusCode)")
            HGLog.write("黄果资源加载器播放列表拒绝 host=\(state.remote.host ?? "-") status=\(http.statusCode)")
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let state = state(for: dataTask), !state.finished, state.error == nil else { return }
        if state.data.count + data.count > Self.playlistLimit {
            state.error = Self.error(3, "黄果播放列表超过 4MB 安全上限")
            dataTask.cancel()
            return
        }
        state.data.append(data)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let state = state(for: task), !state.finished else { return }
        if let error {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled {
                finish(state, error: state.error ?? Self.error(NSURLErrorCancelled, "黄果播放列表请求已取消"))
            } else if Self.isTLSTransportFailure(error),
                      state.remote.scheme?.lowercased() == "https" {
                startPlainPlaylistFallback(state)
            } else {
                finish(state, error: state.error ?? error)
            }
            return
        }
        if let error = state.error {
            finish(state, error: error)
            return
        }
        finishPlaylist(state)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let state = state(for: task),
              let url = request.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            completionHandler(nil)
            return
        }
        state.responseURL = url
        completionHandler(makePlaylistRequest(url))
    }

    // MARK: - 播放列表

    /// 5.1 2.72 R5：真机 URLSession 访问黄果媒体域 TLS 握手可能被 SNI 阻断（-1200），
    /// 同域 HTTP 明文正常；NSURLSession 明文又可能被 ATS 拦截，因此改走 CFNetwork 底层 HTTP。
    private func startPlainPlaylistFallback(_ state: State) {
        guard let plain = HGPlainHTTP.plainURL(for: state.remote) else {
            finish(state, error: Self.error(1, "黄果播放列表明文回退地址无效"))
            return
        }
        let host = state.remote.host ?? "-"
        HGLog.write("黄果资源加载器播放列表 TLS 失败，切 CFNetwork HTTP 明文回源 host=\(host)")
        let headers = HGService.shared.mediaHeaders(for: state.remote)
        HGPlainHTTP.get(
            url: plain,
            headers: headers,
            range: nil,
            method: "GET",
            maxBytes: Self.playlistLimit,
            expect: .playlist
        ) { [weak self] result, failure in
            guard let self else { return }
            self.queue.async {
                guard !state.finished else { return }
                if let result, (200...299).contains(result.status) {
                    state.data = result.body
                    state.responseURL = result.finalURL
                    HGLog.write("黄果资源加载器播放列表 HTTP 明文回源成功 host=\(host) ip=\(result.connectedIP ?? "system") bytes=\(result.body.count)")
                    self.finishPlaylist(state)
                } else {
                    let detail = failure ?? "HTTP \(result?.status ?? 0)"
                    HGLog.write("黄果资源加载器播放列表 HTTP 明文回源失败 host=\(host) detail=\(detail)")
                    self.finish(state, error: Self.error(NSURLErrorSecureConnectionFailed, "黄果播放列表 HTTPS/HTTP 均失败"))
                }
            }
        }
    }

    private static func isTLSTransportFailure(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        return [-1200, -1201, -1202, -1203, -1205, -1206, -1004, -1005, -1022].contains(ns.code)
    }

    private func finishPlaylist(_ state: State) {
        let raw = state.data
        guard let text = String(data: raw, encoding: .utf8) else {
            finish(state, error: Self.error(4, "黄果播放列表不是 UTF-8 文本"))
            return
        }
        let trimmed = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        guard trimmed.hasPrefix("#EXTM3U") else {
            finish(state, error: Self.error(4, "黄果返回内容不是有效 HLS 播放列表"))
            return
        }
        let base = state.responseURL ?? state.remote
        let rewritten = Self.rewritePlaylist(trimmed, base: base)
        let output = Data(rewritten.utf8)
        if let info = state.loadingRequest.contentInformationRequest {
            info.contentType = "com.apple.mpegurl"
            info.contentLength = Int64(output.count)
            info.isByteRangeAccessSupported = false
        }
        if let dataRequest = state.loadingRequest.dataRequest {
            let offset = max(Int64(0), max(dataRequest.requestedOffset, dataRequest.currentOffset))
            guard offset <= Int64(output.count) else {
                finish(state, error: Self.error(5, "黄果播放列表读取偏移无效"))
                return
            }
            var length = Int64(output.count) - offset
            if !dataRequest.requestsAllDataToEndOfResource {
                let requested = Int64(dataRequest.requestedLength) - (offset - dataRequest.requestedOffset)
                length = min(length, max(0, requested))
            }
            if length > 0 {
                let start = Int(offset)
                let end = min(output.count, start + Int(length))
                if start < end {
                    dataRequest.respond(with: output.subdata(in: start..<end))
                }
            }
        }
        HGLog.write("黄果资源加载器播放列表已改写 host=\(base.host ?? "-") source=\(raw.count) rewritten=\(output.count)")
        finish(state, error: nil)
    }

    private func finish(_ state: State, error: Error?) {
        lock.lock()
        if state.finished {
            lock.unlock()
            return
        }
        state.finished = true
        if let id = state.task?.taskIdentifier {
            states.removeValue(forKey: id)
        }
        lock.unlock()
        if let error {
            let ns = error as NSError
            HGLog.write("黄果资源加载器播放列表失败 host=\(state.remote.host ?? "-") domain=\(ns.domain) code=\(ns.code)")
            state.loadingRequest.finishLoading(with: error)
        } else {
            state.loadingRequest.finishLoading()
        }
    }

    // MARK: - 代理 URL

    /// 子资源统一交回本机网关：播放列表改写后的 key/分片/子播放列表都是
    /// `http://127.0.0.1:<port>/shared/<base64url>`，AVFoundation 只访问 loopback，
    /// 回源由网关的 DoH + 固定 IP HTTP 通道完成，不再依赖 AVFoundation 直连黄果域。
    private static func localGatewayURL(for remote: URL) -> URL? {
        HGHLSGateway.shared.proxyURLForResource(remote)
    }

    static func proxyURL(for remote: URL, playlist: Bool) -> URL? {
        guard var components = URLComponents(url: remote, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty else { return nil }
        let rawScheme = remote.scheme?.lowercased() ?? "https"
        let original = (rawScheme == "http" || rawScheme == "https") ? rawScheme : "https"
        components.scheme = scheme
        let query = components.percentEncodedQuery ?? ""
        let extra = "\(schemeParam)=\(original)&\(playlistParam)=\(playlist ? "1" : "0")"
        components.percentEncodedQuery = query.isEmpty ? extra : "\(query)&\(extra)"
        return components.url
    }

    static func remoteURL(from proxy: URL) -> URL? {
        guard proxy.scheme?.lowercased() == scheme,
              var components = URLComponents(url: proxy, resolvingAgainstBaseURL: false) else { return nil }
        let query = components.percentEncodedQuery ?? ""
        var kept: [String] = []
        var original = "https"
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let text = String(pair)
            if text.hasPrefix(schemeParam + "=") {
                let value = String(text.dropFirst(schemeParam.count + 1))
                if value == "http" || value == "https" { original = value }
                continue
            }
            if text.hasPrefix(playlistParam + "=") { continue }
            kept.append(text)
        }
        components.scheme = original
        components.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        guard let finalScheme = components.url?.scheme?.lowercased(),
              finalScheme == "http" || finalScheme == "https" else { return nil }
        return components.url
    }

    static func isPlaylistURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "m3u8" || ext == "m3u"
    }

    static func isPlaylistProxyURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == scheme else { return false }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery ?? ""
        if query.split(separator: "&").contains(where: { $0 == "\(playlistParam)=1" }) { return true }
        return isPlaylistURL(url)
    }

    static func rewritePlaylist(_ text: String, base: URL) -> String {
        var output: [String] = []
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .newlines)
            if line.isEmpty {
                output.append("")
                continue
            }
            if line.hasPrefix("#") {
                if line.hasPrefix("#EXT-X-CONTENT-STEERING:") { continue }
                if line.hasPrefix("#EXT-X-DATERANGE:") {
                    output.append(stripDaterangeURLs(line))
                    continue
                }
                if line.contains("URI=\"") {
                    output.append(rewriteURIAttributes(line, base: base))
                } else {
                    output.append(line)
                }
                continue
            }
            if let absolute = URL(string: line, relativeTo: base)?.absoluteURL,
               let scheme = absolute.scheme?.lowercased(),
               scheme == "http" || scheme == "https",
               let proxy = localGatewayURL(for: absolute) ?? proxyURL(for: absolute, playlist: isPlaylistURL(absolute)) {
                output.append(proxy.absoluteString)
            } else {
                output.append(line)
            }
        }
        return output.joined(separator: "\n")
    }

    private static func rewriteURIAttributes(_ line: String, base: URL) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"URI="([^"]*)""#) else { return line }
        let matches = regex.matches(in: line, range: NSRange(line.startIndex..., in: line))
        var result = line
        for match in matches.reversed() {
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: line) else { continue }
            let raw = String(line[range])
            guard let absolute = URL(string: raw, relativeTo: base)?.absoluteURL,
                  let scheme = absolute.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let proxy = localGatewayURL(for: absolute) ?? proxyURL(for: absolute, playlist: isPlaylistURL(absolute)),
                  let fullRange = Range(match.range, in: result) else { continue }
            result.replaceSubrange(fullRange, with: "URI=\"\(proxy.absoluteString)\"")
        }
        return result
    }

    private static func stripDaterangeURLs(_ line: String) -> String {
        guard let colon = line.firstIndex(of: ":") else { return line }
        let tag = String(line[..<colon])
        let body = String(line[line.index(after: colon)...])
        let kept = body.components(separatedBy: ",").filter { attribute in
            let key = attribute.components(separatedBy: "=").first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased() ?? ""
            return !key.contains("URI") && key != "X-ASSET-LIST"
        }
        return "\(tag):\(kept.joined(separator: ","))"
    }

    private static func error(_ code: Int, _ description: String) -> NSError {
        NSError(
            domain: "MOM.Huangguo.ResourceLoader",
            code: code,
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }
}