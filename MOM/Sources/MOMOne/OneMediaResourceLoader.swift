import Foundation
import AVFoundation

/// One 直链 MP4 的自定义资源加载器。
///
/// 5.1 的 `PeachOneResourceLoader` 做三件系统 `AVURLAsset` 做不到的事：
/// 1. 给所有媒体请求注入 UA / Accept / Referer；
/// 2. 接受 One 媒体域使用的自签 CA（`OneMediaTrustDelegate` 同口径）；
/// 3. 自己发 Range 请求并预读一段数据，避免 AVPlayer 在 moov 尾部等待。
///
/// 这里用 `momone://` 自定义 scheme 截获 AVFoundation 的请求，再由
/// `URLSession`（带 trust delegate）回源，最后按字节区间喂回 AVPlayer。
/// 不启动任何本地监听端口，也不会触发本地网络权限弹窗。
final class OneMediaResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private static let scheme = "momone"
    private static let readAheadBytes = 2 * 1024 * 1024
    private static let maxReadBytes = 6 * 1024 * 1024
    private static let timeout: TimeInterval = 18

    private let remoteURL: URL
    private let headers: [String: String]
    private let queue = DispatchQueue(label: "mom.one.media.loader", qos: .userInitiated)
    private let lock = NSLock()
    private var states: [Int: State] = [:]
    private var session: URLSession!
    private var invalidated = false

    let asset: AVURLAsset
    let playbackURL: URL

    private final class State {
        let loadingRequest: AVAssetResourceLoadingRequest
        let requestedStart: Int64
        let requestedEnd: Int64
        let allToEnd: Bool
        var task: URLSessionDataTask?
        var data = Data()
        var contentStart: Int64 = 0
        var totalLength: Int64 = 0
        var contentType = "video/mp4"
        var statusCode = 0
        var finished = false

        init(loadingRequest: AVAssetResourceLoadingRequest) {
            self.loadingRequest = loadingRequest
            let dataRequest = loadingRequest.dataRequest
            self.requestedStart = max(Int64(0), dataRequest?.requestedOffset ?? 0)
            self.allToEnd = dataRequest?.requestsAllDataToEndOfResource ?? true
            if let dataRequest, !self.allToEnd {
                self.requestedEnd = self.requestedStart + max(Int64(0), Int64(dataRequest.requestedLength))
            } else {
                self.requestedEnd = .max
            }
        }
    }

    init(remoteURL: URL, headers: [String: String]) {
        self.remoteURL = remoteURL
        self.headers = headers
        var components = URLComponents(url: remoteURL, resolvingAgainstBaseURL: false)
        components?.scheme = Self.scheme
        var query = components?.percentEncodedQuery ?? ""
        if !query.isEmpty { query += "&" }
        let originalScheme = remoteURL.scheme ?? "https"
        query += "momone_scheme=\(originalScheme.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? originalScheme)"
        components?.percentEncodedQuery = query
        let custom = components?.url ?? remoteURL
        self.playbackURL = custom
        self.asset = AVURLAsset(url: custom)
        super.init()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = Self.timeout
        configuration.timeoutIntervalForResource = 60
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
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
        guard !invalidated, let remote = remoteURL(for: loadingRequest.request.url) else { return false }
        let state = State(loadingRequest: loadingRequest)
        var request = URLRequest(url: remote)
        request.httpMethod = "GET"
        request.timeoutInterval = Self.timeout
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        // AVFoundation 第一次通常只问 contentInformation（dataRequest=nil），
        // 这时只要 2 字节响应头就够，不能为了预读白等 2MB；真正的数据请求再预读。
        let wanted: Int
        if loadingRequest.dataRequest == nil {
            wanted = 2
        } else if state.allToEnd {
            wanted = Self.readAheadBytes
        } else {
            wanted = max(2, Int(state.requestedEnd - state.requestedStart))
        }
        let length = min(Self.maxReadBytes, max(1, wanted))
        let end = state.requestedStart + Int64(length) - 1
        request.setValue("bytes=\(state.requestedStart)-\(end)", forHTTPHeaderField: "Range")

        let task = session.dataTask(with: request)
        state.task = task
        lock.lock()
        states[task.taskIdentifier] = state
        lock.unlock()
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
            target.task?.cancel()
            target.finished = true
            states.removeValue(forKey: target.task?.taskIdentifier ?? -1)
        }
        lock.unlock()
        loadingRequest.finishLoading(with: NSError(
            domain: "MOM.One.ResourceLoader",
            code: NSURLErrorCancelled,
            userInfo: [NSLocalizedDescriptionKey: "One 播放资源读取已取消"]
        ))
    }

    private func remoteURL(for url: URL?) -> URL? {
        guard let url else { return remoteURL }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return remoteURL }
        var originalScheme = "https"
        if let items = components.queryItems, let marker = items.first(where: { $0.name == "momone_scheme" })?.value {
            originalScheme = marker
        }
        components.scheme = originalScheme
        components.queryItems = components.queryItems?.filter { $0.name != "momone_scheme" }
        return components.url ?? remoteURL
    }

    // MARK: - URLSession

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        acceptServerTrust(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        acceptServerTrust(challenge, completionHandler: completionHandler)
    }

    private func acceptServerTrust(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        // One 媒体域使用 Volcengine alb-outbound-gateway CA；只对媒体请求接受，
        // API 仍走系统默认证书链。
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let state = states[dataTask.taskIdentifier]
        lock.unlock()
        guard let state, !state.finished else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(state, error: NSError(
                domain: "MOM.One.ResourceLoader",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "One 媒体没有 HTTP 响应"]
            ))
            return
        }
        state.statusCode = http.statusCode
        let rawType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        state.contentType = (rawType.contains("mp4") || rawType.contains("octet-stream") || rawType.isEmpty)
            ? "video/mp4"
            : rawType
        state.totalLength = Self.totalLength(from: http, fallback: 0)
        if http.statusCode == 206 {
            state.contentStart = Self.contentStart(from: http) ?? state.requestedStart
        } else {
            state.contentStart = 0
        }
        guard (200...299).contains(http.statusCode) else {
            completionHandler(.cancel)
            finish(state, error: NSError(
                domain: "MOM.One.ResourceLoader",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "One 媒体返回 HTTP \(http.statusCode)"]
            ))
            return
        }
        let info = state.loadingRequest.contentInformationRequest
        info?.contentType = state.contentType
        if state.totalLength > 0 { info?.contentLength = state.totalLength }
        info?.isByteRangeAccessSupported = true
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let state = states[dataTask.taskIdentifier]
        if let state, !state.finished {
            if state.data.count + data.count <= Self.maxReadBytes {
                state.data.append(data)
            } else {
                dataTask.cancel()
            }
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let state = states[task.taskIdentifier]
        lock.unlock()
        guard let state, !state.finished else { return }
        if let error, (error as NSError).code != NSURLErrorCancelled {
            finish(state, error: error)
            return
        }
        finish(state, error: nil)
    }

    // MARK: - 回吐

    private func finish(_ state: State, error: Error?) {
        lock.lock()
        if state.finished {
            lock.unlock()
            return
        }
        state.finished = true
        if let id = state.task?.taskIdentifier { states.removeValue(forKey: id) }
        lock.unlock()

        if let error {
            let ns = error as NSError
            OneRuntimeLog.write("媒体资源失败 domain=\(ns.domain) code=\(ns.code) host=\(remoteURL.host ?? "-")")
            state.loadingRequest.finishLoading(with: error)
            return
        }
        guard let dataRequest = state.loadingRequest.dataRequest else {
            state.loadingRequest.finishLoading()
            return
        }
        let requestStart = max(Int64(0), dataRequest.currentOffset)
        let requestEnd: Int64 = dataRequest.requestsAllDataToEndOfResource
            ? .max
            : requestStart + max(Int64(0), Int64(dataRequest.requestedLength))
        let availableStart = state.contentStart
        let availableEnd = availableStart + Int64(state.data.count)
        let lower = max(requestStart, availableStart)
        let upper = min(requestEnd, availableEnd)
        if upper > lower {
            let offset = Int(lower - availableStart)
            let length = Int(upper - lower)
            if offset >= 0, length > 0, offset + length <= state.data.count {
                dataRequest.respond(with: state.data.subdata(in: offset..<(offset + length)))
            }
        }
        state.loadingRequest.finishLoading()
    }

    private static func contentStart(from response: HTTPURLResponse) -> Int64? {
        guard let value = response.value(forHTTPHeaderField: "Content-Range") else { return nil }
        // bytes 123-456/789
        let parts = value.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let range = parts[1].split(separator: "-")
        guard let start = range.first.flatMap({ Int64($0) }) else { return nil }
        return start
    }

    private static func totalLength(from response: HTTPURLResponse, fallback: Int64) -> Int64 {
        if let value = response.value(forHTTPHeaderField: "Content-Range"),
           let total = value.split(separator: "/").last,
           let length = Int64(total) {
            return length
        }
        if let value = response.value(forHTTPHeaderField: "Content-Length"),
           let length = Int64(value) {
            return length
        }
        return fallback
    }
}