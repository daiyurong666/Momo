import Foundation
import Network
import MOMDesign
import MOMPeach

/// JAV 原生线路专用回环网关（JavPlayPro / 123AV / JavDay / Jable）：
/// 0) 明确不接管 115 云播：115.com / 115cdn 的租约、预热与回源一律由 PeachPlaybackGateway 处理；
/// 1) 为 AVPlayer 注入 JAV 原生站点的 Referer、Origin、UA 与 Cookie；
/// 2) 改写 HLS 播放列表内全部相对/绝对 URI（嵌套 m3u8、密钥、分片均回环），
///    分片使用短路由 `/token/s/<序号>.<ext>`，避免把 2000+ 条长 base64 地址塞进播放列表，
///    显著降低 AVPlayer 解析与本地连接开销；
/// 3) 解包 JavPlayPro PNG 尾包（JPLP = HLS / JPVR = 直出媒体），向下游返回真实媒体字节；
/// 4) 普通 HLS 分片走流式透传（保留 Range / 206 / Content-Range），容器分片缓存解包结果并支持 Range；
/// 5) 详情页可调用 `prewarm` 提前拉取并缓存播放列表、首 3 个正片分片与解包结果，
///    用户点击播放时直接命中缓存，实现秒开。
public final class JavPlaybackGateway: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public static let shared = JavPlaybackGateway()

    public struct Lease: Sendable {
        public let token: String
        public let url: URL
    }

    private struct Session {
        let remote: URL
        let headers: [String: String]
        /// 播放器线路声明的根 HLS 地址；解决无后缀动态 m3u8 的冷启动识别。
        let playlistURLString: String?
    }

    private final class LeaseRoutes {
        var map: [String: URL] = [:]
        var reverse: [String: String] = [:]
        /// 主列表改写时登记 variant / 替代音频，供后续无后缀请求继续走播放列表改写。
        var playlistURLs: Set<String> = []
        var nextIndex = 0
    }

    private struct Request {
        let method: String
        let target: String
        let headers: [String: String]
    }

    private struct BufferedResponse {
        let data: Data
        let contentType: String
        let status: Int
        let contentRange: String?
    }

    private struct CacheEntry {
        let data: Data
        let contentType: String
        let createdAt: Date
    }

    private final class StreamRelay {
        let connection: NWConnection
        let remote: URL
        var sentHead = false
        var bytes = 0
        var upstreamStatus = 0
        init(connection: NWConnection, remote: URL) {
            self.connection = connection
            self.remote = remote
        }
    }

    private let queue = DispatchQueue(label: "mom.jav.playback.gateway", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var listenerHealthy = false
    private var starting = false
    private var sessions: [String: Session] = [:]
    private var sessionOrder: [String] = []
    private var sessionRoutes: [String: LeaseRoutes] = [:]
    private var cache: [String: CacheEntry] = [:]
    private var cacheOrder: [String] = []
    private var prewarmKeys: Set<String> = []
    private var streamRelays: [Int: StreamRelay] = [:]
    private let cacheByteLimit = 64 * 1024 * 1024
    private let maxSessions = 48

    private var urlSession: URLSession!
    private var streamSession: URLSession!

    private override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 120
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // 回环会话手动维护请求头，避免系统 Cookie 存储覆盖/丢弃显式 Cookie。
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        urlSession = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)

        let streamConfiguration = URLSessionConfiguration.ephemeral
        streamConfiguration.timeoutIntervalForRequest = 25
        streamConfiguration.timeoutIntervalForResource = 180
        streamConfiguration.httpMaximumConnectionsPerHost = 8
        streamConfiguration.requestCachePolicy = .reloadIgnoringLocalCacheData
        streamConfiguration.httpShouldSetCookies = false
        streamConfiguration.httpCookieStorage = nil
        streamConfiguration.httpCookieAcceptPolicy = .never
        let operationQueue = OperationQueue()
        operationQueue.name = "mom.jav.playback.stream"
        operationQueue.maxConcurrentOperationCount = 1
        streamSession = URLSession(configuration: streamConfiguration, delegate: self, delegateQueue: operationQueue)
    }

    /// 115 云播主机判定仅用于职责隔离：Jav 网关遇到这些主机一律拒绝，转交 PeachPlaybackGateway。
    private static func is115Host(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "115.com" || lower.hasSuffix(".115.com")
            || lower == "115cdn.com" || lower.hasSuffix(".115cdn.com")
            || lower == "115cdn.net" || lower.hasSuffix(".115cdn.net")
    }

    /// JAV 回环只负责本模块原生线路的请求头归一化；115 线路由 PeachPlaybackGateway 隔离。
    private static func sanitizedHeaders(_ headers: [String: String], for remote: URL) -> [String: String] {
        var clean: [String: String] = [:]
        for (key, value) in headers where !value.isEmpty {
            let lower = key.lowercased()
            let canonical: String
            switch lower {
            case "user-agent": canonical = "User-Agent"
            case "referer": canonical = "Referer"
            case "cookie": canonical = "Cookie"
            case "origin": canonical = "Origin"
            case "accept": canonical = "Accept"
            case "accept-encoding": canonical = "Accept-Encoding"
            case "accept-language": canonical = "Accept-Language"
            case "range": canonical = "Range"
            default: canonical = key
            }
            clean[canonical] = value
        }
        if clean["Accept"] == nil { clean["Accept"] = "*/*" }
        // 强制 identity：避免 URLSession 自动压缩解码改变字节长度，导致 Range / Content-Range 错位。
        if clean["Accept-Encoding"] == nil { clean["Accept-Encoding"] = "identity" }
        return clean
    }

    private static func makeUpstreamRequest(
        remote: URL,
        headers: [String: String],
        method: String = "GET",
        range: String? = nil,
        timeout: TimeInterval = 25
    ) -> URLRequest {
        var request = URLRequest(url: remote)
        request.httpMethod = method
        request.timeoutInterval = timeout
        // 手动 Cookie 头必须关闭 URLSession 的 Cookie 处理，避免系统 Cookie 存储覆盖回环会话头。
        request.httpShouldHandleCookies = false
        for (field, value) in sanitizedHeaders(headers, for: remote) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let range, !range.isEmpty {
            request.setValue(range, forHTTPHeaderField: "Range")
        }
        return request
    }

    // MARK: 租约

    public func lease(for remote: URL, headers: [String: String], isPlaylist: Bool = false) -> Lease? {
        // 职责边界：Jav 网关只服务 JavPlayPro / 123AV / JavDay / Jable 等 JAV 原生线路；
        // 115 云播（115.com / 115cdn）必须走 PeachPlaybackGateway，禁止混用。
        if Self.is115Host(remote.host ?? "") {
            MOMRuntimeLog.log("[Jav网关] 拒绝 115 租约 host=\(remote.host ?? "-")：115 云播必须使用 Peach网关")
            return nil
        }
        ensureHealthy()
        lock.lock()
        let currentPort = port
        lock.unlock()
        guard currentPort > 0,
              let component = PeachPlaybackRewriter.leaseComponent(for: remote) else { return nil }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let cleanHeaders = Self.sanitizedHeaders(headers, for: remote)
        lock.lock()
        sessions[token] = Session(
            remote: remote,
            headers: cleanHeaders,
            playlistURLString: isPlaylist ? remote.absoluteString : nil
        )
        sessionRoutes[token] = LeaseRoutes()
        sessionOrder.removeAll { $0 == token }
        sessionOrder.append(token)
        while sessionOrder.count > maxSessions {
            let oldest = sessionOrder.removeFirst()
            sessions.removeValue(forKey: oldest)
            sessionRoutes.removeValue(forKey: oldest)
        }
        lock.unlock()
        guard let local = URL(string: "http://127.0.0.1:\(currentPort)/\(token)/\(component)") else { return nil }
        MOMRuntimeLog.log("[Jav网关] 租约 host=\(remote.host ?? "-") path=\(remote.path.prefix(60)) ext=\(remote.pathExtension.lowercased())")
        return Lease(token: token, url: local)
    }

    // MARK: 预热

    /// 详情页拿到线路后调用：提前拉取主播放列表 → variant → 首 3 个正片分片（含 JPLP/JPVR 解包），
    /// 写入与正式播放共用的缓存；点击播放时网关直接命中缓存，减少 2~4 秒等待。
    public func prewarm(remote: URL, headers rawHeaders: [String: String], depth: Int = 0) {
        // 职责边界：115 线路的预热由 PeachPlaybackGateway.prewarm 负责，本网关不接管。
        if Self.is115Host(remote.host ?? "") {
            MOMRuntimeLog.log("[Jav网关] 拒绝 115 预热 host=\(remote.host ?? "-")：115 云播必须使用 Peach网关")
            return
        }
        prepare()
        let headers = Self.sanitizedHeaders(rawHeaders, for: remote)
        let key = remote.absoluteString
        lock.lock()
        if prewarmKeys.contains(key) {
            lock.unlock()
            return
        }
        prewarmKeys.insert(key)
        lock.unlock()

        let request = Self.makeUpstreamRequest(remote: remote, headers: headers, timeout: 20)
        let started = Date()
        urlSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  let raw = data,
                  (200...299).contains(http.statusCode) else {
                self.lock.lock()
                self.prewarmKeys.remove(key)
                self.lock.unlock()
                return
            }
            // 预热门控只用于合并同一时刻的重复预热请求，拿到回源结果后即释放，
            // 后续再次进入详情或缓存被淘汰时可以重新预热最新地址。
            self.lock.lock()
            self.prewarmKeys.remove(key)
            self.lock.unlock()
            let headerType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let ext = remote.pathExtension.lowercased()
            let mayBeContainer = JavContainer.isContainerURL(remote)

            var payload = raw
            var extractedContainer = false
            var isPlaylist = ext == "m3u8" || ext == "m3u" || headerType.contains("mpegurl") || headerType.contains("m3u8")
            if mayBeContainer || headerType.contains("image/png") || headerType.contains("octet-stream") {
                if let extracted = JavContainer.extractPayload(from: raw, magic: "JPLP")
                    ?? JavContainer.extractPayload(from: raw, magic: "JPVR") {
                    if let text = Self.playlistText(extracted), Self.looksLikePlaylist(text) {
                        payload = extracted
                        isPlaylist = true
                    } else if !extracted.isEmpty {
                        payload = extracted
                        isPlaylist = false
                        extractedContainer = true
                    }
                }
            }

            if isPlaylist, let text = Self.playlistText(payload), Self.looksLikePlaylist(text) {
                self.storeCache(key: key, data: payload, contentType: "application/vnd.apple.mpegurl")
                let isMaster = text.contains("#EXT-X-STREAM-INF") && !text.contains("#EXTINF")
                if isMaster {
                    let variants = Self.playlistURLs(in: text, base: remote).prefix(2)
                    let ms = Int(Date().timeIntervalSince(started) * 1000)
                    MOMRuntimeLog.log("[Jav网关] 预热主列表 host=\(remote.host ?? "-") variants=\(variants.count) ms=\(ms)")
                    for variant in variants {
                        self.prewarm(remote: variant, headers: headers, depth: depth + 1)
                    }
                } else {
                    let filtered = JavPlaylistFilter.filterAdSegments(text, baseURL: remote)
                    let segments = Self.playlistURLs(in: filtered.text, base: remote).prefix(3)
                    let ms = Int(Date().timeIntervalSince(started) * 1000)
                    MOMRuntimeLog.log("[Jav网关] 预热播放列表 host=\(remote.host ?? "-") segments=\(filtered.keptSegments) prefetch=\(segments.count) ms=\(ms)")
                    for segment in segments {
                        self.prewarm(remote: segment, headers: headers, depth: depth + 1)
                    }
                }
                return
            }

            let type: String
            if extractedContainer || headerType.isEmpty || headerType == "application/octet-stream" {
                type = Self.sniffMediaType(payload, fallbackURL: remote)
            } else {
                type = headerType
            }
            self.storeCache(key: key, data: payload, contentType: type)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            MOMRuntimeLog.log("[Jav网关] 预热分片 host=\(remote.host ?? "-") bytes=\(payload.count) ms=\(ms)")
        }.resume()
    }

    private static func playlistURLs(in text: String, base: URL) -> [URL] {
        var result: [URL] = []
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let url = URL(string: line, relativeTo: base)?.absoluteURL {
                result.append(url)
            }
        }
        return result
    }

    // MARK: 启动与健康检查

    /// iOS 退后台/锁屏或被系统回收后，NWListener 对象可能仍在、端口号未变，
    /// 但 127.0.0.1:port 已经无法连接（播放器报 NSURLErrorDomain -1004）。
    /// 每次取播放租约前做轻量 TCP 探测，失败立即重建回环监听（保留已有 session 路由与缓存）。
    private func ensureHealthy() {
        prepare()
        lock.lock()
        let currentPort = port
        let currentListener = listener
        lock.unlock()
        guard currentListener != nil, currentPort > 0 else { return }
        if !Self.probeLoopback(port: currentPort) {
            MOMRuntimeLog.log("[Jav网关] 回环探测失败，重建监听 127.0.0.1:\(currentPort)")
            restartListener()
        }
    }

    private func restartListener() {
        lock.lock()
        let old = listener
        listener = nil
        port = 0
        listenerHealthy = false
        starting = true
        lock.unlock()
        old?.cancel()
        startListener()
        lock.lock()
        starting = false
        lock.unlock()
    }

    private static func probeLoopback(port: UInt16) -> Bool {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return false }
        let connection = NWConnection(host: .ipv4(.loopback), port: endpointPort, using: .tcp)
        let semaphore = DispatchSemaphore(value: 0)
        let stateQueue = DispatchQueue(label: "mom.jav.playback.gateway.probe")
        var settled = false
        var reachable = false
        connection.stateUpdateHandler = { state in
            stateQueue.async {
                guard !settled else { return }
                switch state {
                case .ready:
                    settled = true
                    reachable = true
                    semaphore.signal()
                case .failed:
                    settled = true
                    semaphore.signal()
                default:
                    break
                }
            }
        }
        connection.start(queue: DispatchQueue.global(qos: .utility))
        _ = semaphore.wait(timeout: .now() + 0.6)
        connection.cancel()
        return reachable
    }

    private func prepare() {
        lock.lock()
        if listener != nil, port > 0, listenerHealthy {
            lock.unlock()
            return
        }
        if starting {
            lock.unlock()
            for _ in 0..<80 {
                Thread.sleep(forTimeInterval: 0.1)
                lock.lock()
                let ready = listener != nil && port > 0 && listenerHealthy
                lock.unlock()
                if ready { return }
            }
            return
        }
        let stale = listener
        listener = nil
        port = 0
        listenerHealthy = false
        starting = true
        lock.unlock()
        stale?.cancel()

        startListener()

        lock.lock()
        starting = false
        lock.unlock()
    }

    private func startListener() {
        // 只绑定 loopback，避免退回到全接口监听触发 iOS 本地网络权限弹窗。
        if let (candidate, actual) = startAttempt(loopbackOnly: true) {
            lock.lock()
            listener = candidate
            port = actual
            listenerHealthy = true
            lock.unlock()
            MOMRuntimeLog.log("[Jav网关] 已启动 127.0.0.1:\(actual)")
            return
        }
        lock.lock()
        listener = nil
        port = 0
        listenerHealthy = false
        lock.unlock()
        MOMRuntimeLog.log("[Jav网关] 启动失败：无可用回环端口")
    }

    private func startAttempt(loopbackOnly: Bool) -> (NWListener, UInt16)? {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false
        if loopbackOnly {
            parameters.requiredInterfaceType = .loopback
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        }
        guard let candidate = try? NWListener(using: parameters) else { return nil }
        let ready = DispatchSemaphore(value: 0)
        let box = JavPortBox()
        candidate.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                box.port = candidate.port?.rawValue
                ready.signal()
            case .failed:
                box.failed = true
                self?.markListenerUnhealthy(candidate)
                ready.signal()
            case .waiting:
                self?.markListenerUnhealthy(candidate)
            case .cancelled:
                self?.markListenerUnhealthy(candidate)
                ready.signal()
            default:
                break
            }
        }
        candidate.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        candidate.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
        if let actual = box.port, actual > 0, !box.failed {
            return (candidate, actual)
        }
        candidate.cancel()
        return nil
    }

    private func markListenerUnhealthy(_ candidate: NWListener) {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            if self.listener === candidate {
                self.listener = nil
                self.port = 0
                self.listenerHealthy = false
                self.lock.unlock()
                MOMRuntimeLog.log("[Jav网关] 监听已失效，将在下次取线路前重建")
            } else {
                self.lock.unlock()
            }
        }
    }

    // MARK: 连接

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data { accumulated.append(data) }
            if let headerRange = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let header = accumulated.subdata(in: 0..<headerRange.lowerBound)
                self.handle(header: header, connection: connection)
                return
            }
            if complete || error != nil || accumulated.count > 64 * 1024 {
                connection.cancel()
                return
            }
            self.receive(on: connection, buffer: accumulated)
        }
    }

    private func handle(header: Data, connection: NWConnection) {
        guard let text = String(data: header, encoding: .utf8) else {
            respond(connection, status: 400, reason: "Bad Request", headers: [:], body: Data(), headOnly: false)
            return
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            connection.cancel()
            return
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            respond(connection, status: 400, reason: "Bad Request", headers: [:], body: Data(), headOnly: false)
            return
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            headers[name] = value
        }
        route(Request(method: String(parts[0]).uppercased(), target: String(parts[1]), headers: headers), connection: connection)
    }

    private func route(_ request: Request, connection: NWConnection) {
        guard request.method == "GET" || request.method == "HEAD" else {
            respond(connection, status: 405, reason: "Method Not Allowed", headers: [:], body: Data(), headOnly: false)
            return
        }
        guard let components = URLComponents(string: request.target) else {
            respond(connection, status: 404, reason: "Not Found", headers: [:], body: Data(), headOnly: false)
            return
        }
        let pieces = components.path.split(separator: "/", omittingEmptySubsequences: true)
        var token = ""
        var remote: URL?
        if pieces.count == 3, pieces[1] == "s" {
            token = String(pieces[0])
            let routeKey = String(pieces[2])
            lock.lock()
            let session = sessions[token]
            remote = sessionRoutes[token]?.map[routeKey]
            lock.unlock()
            if remote == nil || session == nil {
                respond(connection, status: 404, reason: "Not Found", headers: [:], body: Data(), headOnly: false)
                return
            }
        } else if pieces.count == 2 {
            token = String(pieces[0])
            if let remoteText = PeachPlaybackRewriter.decodeLeaseComponent(String(pieces[1])),
               let parsed = URL(string: remoteText),
               let scheme = parsed.scheme?.lowercased(),
               scheme == "https" || scheme == "http" {
                remote = parsed
            }
        }
        guard let remoteURL = remote else {
            respond(connection, status: 404, reason: "Not Found", headers: [:], body: Data(), headOnly: false)
            return
        }
        lock.lock()
        let session = sessions[token]
        let routePlaylistHint = sessionRoutes[token]?.playlistURLs.contains(remoteURL.absoluteString) == true
        lock.unlock()
        guard let session else {
            respond(connection, status: 410, reason: "Gone", headers: [:], body: Data(), headOnly: false)
            return
        }
        if Self.is115Host(remoteURL.host ?? "") {
            MOMRuntimeLog.log("[Jav网关] 拒绝 115 回环请求 host=\(remoteURL.host ?? "-")：115 云播必须使用 Peach网关")
            respond(connection, status: 421, reason: "Misdirected Request", headers: [:], body: Data(), headOnly: request.method == "HEAD")
            return
        }
        let range = request.headers["range"]
        let cached = cacheValue(for: remoteURL.absoluteString)
        let explicitPlaylistHint = session.playlistURLString == remoteURL.absoluteString || routePlaylistHint
        let isPlaylistURL = JavPlaybackRoute.isPlaylist(
            remote: remoteURL,
            explicitHint: explicitPlaylistHint,
            cachedContentType: cached?.contentType
        )
        let mayBeContainer = JavContainer.isContainerURL(remoteURL)

        // 普通媒体分片：若预热缓存命中（首 3 个分片）直接回环响应；否则流式透传，边下边喂给 AVPlayer。
        if request.method == "GET", !isPlaylistURL, !mayBeContainer {
            if let cached {
                var payload = cached.data
                var status = 200
                var contentRange: String?
                if let range, !range.isEmpty, let slice = Self.slice(data: payload, range: range) {
                    payload = slice.data
                    status = 206
                    contentRange = "bytes \(slice.start)-\(slice.end)/\(slice.total)"
                }
                var headers = [
                    "Content-Type": cached.contentType,
                    "Accept-Ranges": "bytes",
                    "Cache-Control": "no-store",
                ]
                if let contentRange { headers["Content-Range"] = contentRange }
                respond(
                    connection,
                    status: status,
                    reason: Self.reason(for: status),
                    headers: headers,
                    body: payload,
                    headOnly: false
                )
                return
            }
            streamPassthrough(remote: remoteURL, headers: session.headers, range: range, token: token, connection: connection)
            return
        }

        fetchBuffered(remote: remoteURL, headers: session.headers, range: mayBeContainer ? nil : range, token: token, retry: 2) { [weak self] result in
            guard let self else {
                connection.cancel()
                return
            }
            guard let result else {
                MOMRuntimeLog.log("[Jav网关] 回源失败 host=\(remoteURL.host ?? "-") file=\(remoteURL.lastPathComponent.prefix(40))")
                self.respond(connection, status: 502, reason: "Bad Gateway", headers: [:], body: Data(), headOnly: request.method == "HEAD")
                return
            }
            var payload = result.data
            var status = result.status
            var contentRange = result.contentRange
            if let range, !range.isEmpty, !isPlaylistURL {
                if let slice = Self.slice(data: payload, range: range) {
                    payload = slice.data
                    status = 206
                    contentRange = "bytes \(slice.start)-\(slice.end)/\(slice.total)"
                }
            }
            var headers = [
                "Content-Type": result.contentType,
                "Accept-Ranges": "bytes",
                "Cache-Control": "no-store",
            ]
            if let contentRange, !contentRange.isEmpty {
                headers["Content-Range"] = contentRange
            }
            self.respond(
                connection,
                status: status,
                reason: Self.reason(for: status),
                headers: headers,
                body: payload,
                headOnly: request.method == "HEAD"
            )
        }
    }

    // MARK: 流式回源（非容器分片）

    private func streamPassthrough(remote: URL, headers: [String: String], range: String?, token: String, connection: NWConnection) {
        let request = Self.makeUpstreamRequest(remote: remote, headers: headers, range: range)
        let task = streamSession.dataTask(with: request)
        let relay = StreamRelay(connection: connection, remote: remote)
        lock.lock()
        streamRelays[task.taskIdentifier] = relay
        lock.unlock()
        task.resume()

        // 客户端提前断开时清理对应回源任务，避免继续占用连接。
        queue.asyncAfter(deadline: .now() + 35) { [weak self] in
            self?.lock.lock()
            let stale = self?.streamRelays[task.taskIdentifier]
            self?.lock.unlock()
            if let stale, !stale.sentHead {
                task.cancel()
                connection.cancel()
            }
        }
    }

    /// 跨主机 302/307（CDN 调度）时手动重建请求，保证 UA / Referer / Cookie / Range 不被系统丢弃。
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let original = task.originalRequest else {
            completionHandler(request)
            return
        }
        let target = request.url ?? original.url
        guard let target else {
            completionHandler(request)
            return
        }
        var rebuilt = request
        rebuilt.httpShouldHandleCookies = false
        let originalHeaders = original.allHTTPHeaderFields ?? [:]
        for (field, value) in Self.sanitizedHeaders(originalHeaders, for: target) {
            rebuilt.setValue(value, forHTTPHeaderField: field)
        }
        if let range = original.value(forHTTPHeaderField: "Range") {
            rebuilt.setValue(range, forHTTPHeaderField: "Range")
        }
        let fromHost = original.url?.host?.lowercased() ?? "-"
        let toHost = target.host?.lowercased() ?? "-"
        MOMRuntimeLog.log("[Jav网关] 跟随重定向 from=\(fromHost) to=\(toHost) status=\(response.statusCode)")
        completionHandler(rebuilt)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        guard session === streamSession else {
            completionHandler(.allow)
            return
        }
        lock.lock()
        let relay = streamRelays[dataTask.taskIdentifier]
        lock.unlock()
        guard let relay else {
            completionHandler(.cancel)
            return
        }
        relay.upstreamStatus = http.statusCode
        guard http.statusCode == 200 || http.statusCode == 206 else {
            completionHandler(.cancel)
            return
        }
        let headerType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let type = headerType.isEmpty ? Self.contentType(relay.remote, data: Data()) : headerType
        var all: [String: String] = [
            "Content-Type": type,
            "Accept-Ranges": "bytes",
            "Cache-Control": "no-store",
            "Connection": "close",
        ]
        if let contentRange = http.value(forHTTPHeaderField: "Content-Range"), !contentRange.isEmpty {
            all["Content-Range"] = contentRange
        }
        if let length = http.value(forHTTPHeaderField: "Content-Length"), !length.isEmpty {
            all["Content-Length"] = length
        }
        var head = "HTTP/1.1 \(http.statusCode) \(Self.reason(for: http.statusCode))\r\n"
        for key in all.keys.sorted() {
            head += "\(key): \(all[key]!)\r\n"
        }
        head += "\r\n"
        relay.sentHead = true
        relay.connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard session === streamSession, !data.isEmpty else { return }
        lock.lock()
        let relay = streamRelays[dataTask.taskIdentifier]
        lock.unlock()
        guard let relay, relay.sentHead else { return }
        relay.bytes += data.count
        relay.connection.send(content: data, completion: .contentProcessed { _ in })
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard session === streamSession else { return }
        lock.lock()
        let relay = streamRelays.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let relay else { return }
        if relay.sentHead {
            if let error {
                MOMRuntimeLog.log("[Jav网关] 流式分片中断 bytes=\(relay.bytes) error=\(error.localizedDescription)")
            }
            relay.connection.send(content: Data(), completion: .contentProcessed { _ in relay.connection.cancel() })
        } else {
            MOMRuntimeLog.log("[Jav网关] 流式回源失败 host=\(relay.remote.host ?? "-") status=\(relay.upstreamStatus) error=\(error?.localizedDescription ?? "未返回可转发响应")")
            relay.connection.cancel()
        }
    }

    // MARK: 缓冲回源 + 容器解包 + 播放列表改写

    private func fetchBuffered(
        remote: URL,
        headers: [String: String],
        range: String?,
        token: String,
        retry: Int,
        completion: @escaping (BufferedResponse?) -> Void
    ) {
        let ext = remote.pathExtension.lowercased()
        let predictablePlaylist = ext == "m3u8" || ext == "m3u"
        let mayBeContainer = JavContainer.isContainerURL(remote)
        let cacheKey = remote.absoluteString

        if let cached = cacheValue(for: cacheKey) {
            if cached.contentType.contains("mpegurl"), let text = String(data: cached.data, encoding: .utf8) {
                MOMRuntimeLog.log("[Jav网关] 播放列表命中预热缓存 host=\(remote.host ?? "-") bytes=\(cached.data.count)")
                let rewritten = rewritePlaylist(text, base: remote, token: token)
                completion(BufferedResponse(data: Data(rewritten.utf8), contentType: "application/vnd.apple.mpegurl", status: 200, contentRange: nil))
            } else {
                completion(BufferedResponse(data: cached.data, contentType: cached.contentType, status: 200, contentRange: nil))
            }
            return
        }

        let request = Self.makeUpstreamRequest(
            remote: remote,
            headers: headers,
            range: (!predictablePlaylist && !mayBeContainer) ? range : nil
        )
        let task = urlSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  let raw = data,
                  (200...299).contains(http.statusCode) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let transient = error != nil || status == 408 || status == 429 || status >= 500
                if retry > 0 && transient {
                    self.queue.asyncAfter(deadline: .now() + 0.35) {
                        self.fetchBuffered(remote: remote, headers: headers, range: range, token: token, retry: retry - 1, completion: completion)
                    }
                    return
                }
                MOMRuntimeLog.log("[Jav网关] 回源失败 host=\(remote.host ?? "-") status=\(status) error=\(error?.localizedDescription ?? "-")")
                completion(nil)
                return
            }
            let headerType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let contentRange = http.value(forHTTPHeaderField: "Content-Range")

            // 1) PNG 尾包：JPLP / JPVR 解包
            if mayBeContainer || headerType.contains("image/png") || headerType.contains("octet-stream") {
                let extracted = JavContainer.extractPayload(from: raw, magic: "JPLP")
                    ?? JavContainer.extractPayload(from: raw, magic: "JPVR")
                if let payload = extracted, !payload.isEmpty {
                    if let text = Self.playlistText(payload), Self.looksLikePlaylist(text) {
                        let rewritten = self.rewritePlaylist(text, base: remote, token: token)
                        self.storeCache(key: cacheKey, data: payload, contentType: "application/vnd.apple.mpegurl")
                        completion(BufferedResponse(data: Data(rewritten.utf8), contentType: "application/vnd.apple.mpegurl", status: 200, contentRange: nil))
                    } else {
                        let type = Self.sniffMediaType(payload, fallbackURL: remote)
                        self.storeCache(key: cacheKey, data: payload, contentType: type)
                        completion(BufferedResponse(data: payload, contentType: type, status: 200, contentRange: nil))
                    }
                    return
                }
            }

            // 2) Content-Type 明示 mpegurl 或正文首行为 #EXTM3U
            if predictablePlaylist || headerType.contains("mpegurl") || headerType.contains("m3u8") {
                if let text = String(data: raw, encoding: .utf8) {
                    let rewritten = self.rewritePlaylist(text, base: remote, token: token)
                    self.storeCache(key: cacheKey, data: raw, contentType: "application/vnd.apple.mpegurl")
                    completion(BufferedResponse(data: Data(rewritten.utf8), contentType: "application/vnd.apple.mpegurl", status: 200, contentRange: nil))
                    return
                }
            }
            if let text = Self.playlistText(raw), Self.looksLikePlaylist(text) {
                let rewritten = self.rewritePlaylist(text, base: remote, token: token)
                self.storeCache(key: cacheKey, data: raw, contentType: "application/vnd.apple.mpegurl")
                completion(BufferedResponse(data: Data(rewritten.utf8), contentType: "application/vnd.apple.mpegurl", status: 200, contentRange: nil))
                return
            }

            // 3) 普通媒体分片 / MP4
            let type = http.value(forHTTPHeaderField: "Content-Type") ?? Self.contentType(remote, data: raw)
            completion(BufferedResponse(data: raw, contentType: type, status: http.statusCode, contentRange: contentRange))
        }
        task.resume()
    }

    private func cacheValue(for key: String) -> CacheEntry? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = cache[key] else { return nil }
        if let index = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: index)
            cacheOrder.append(key)
        }
        return entry
    }

    private func storeCache(key: String, data: Data, contentType: String) {
        guard data.count > 0, data.count <= 16 * 1024 * 1024 else { return }
        lock.lock()
        cache[key] = CacheEntry(data: data, contentType: contentType, createdAt: Date())
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        var total = cache.values.reduce(0) { $0 + $1.data.count }
        while total > cacheByteLimit, let oldest = cacheOrder.first {
            cacheOrder.removeFirst()
            if let removed = cache.removeValue(forKey: oldest) {
                total -= removed.data.count
            }
        }
        lock.unlock()
    }

    private static func playlistText(_ data: Data) -> String? {
        guard data.count > 7 else { return nil }
        let head = data.prefix(16)
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXT") else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func looksLikePlaylist(_ text: String) -> Bool {
        let normalized = PeachPlaybackRewriter.normalizedLineEndings(text)
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("#EXTM3U") || trimmed.contains("\n#EXTINF:") || trimmed.contains("\n#EXT-X-")
    }

    private static func sniffMediaType(_ data: Data, fallbackURL: URL) -> String {
        if data.count >= 2 {
            let first = [UInt8](data.prefix(8))
            if first.first == 0x47 { return "video/mp2t" }
            if first.count >= 8 {
                let signature = String(bytes: first[4..<8], encoding: .ascii) ?? ""
                if ["ftyp", "styp", "moof", "moov", "mdat", "sidx"].contains(signature) { return "video/mp4" }
            }
        }
        return contentType(fallbackURL, data: data)
    }

    // MARK: Range 解析

    private static func slice(data: Data, range: String) -> (data: Data, start: Int, end: Int, total: Int)? {
        let trimmed = range.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.hasPrefix("bytes="), data.count > 0 else { return nil }
        let spec = trimmed.dropFirst("bytes=".count).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return nil }
        let total = data.count
        let start: Int
        let end: Int
        if parts[0].isEmpty {
            guard let suffix = Int(parts[1]), suffix > 0 else { return nil }
            start = max(total - suffix, 0)
            end = total - 1
        } else {
            guard let s = Int(parts[0]) else { return nil }
            start = max(s, 0)
            if parts[1].isEmpty {
                end = total - 1
            } else {
                guard let e = Int(parts[1]) else { return nil }
                end = min(max(e, start), total - 1)
            }
        }
        guard start <= end, start < total else { return nil }
        return (data.subdata(in: start..<(end + 1)), start, end, total)
    }

    // MARK: 播放列表改写

    private func rewritePlaylist(_ text: String, base: URL, token: String) -> String {
        let normalized = PeachPlaybackRewriter.normalizedLineEndings(text)
        let filtered = JavPlaylistFilter.filterAdSegments(normalized, baseURL: base)
        if filtered.removedSegments > 0 {
            MOMRuntimeLog.log("[Jav网关] 播放列表广告分片已剔除 host=\(base.host ?? "-") removed=\(filtered.removedSegments) kept=\(filtered.keptSegments)")
        }
        var output: [String] = []
        output.reserveCapacity(filtered.keptSegments * 2 + 16)
        var pendingVariantURL = false
        for rawLine in filtered.text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                output.append("")
                continue
            }
            if line.hasPrefix("#") {
                if line.hasPrefix("#EXT-X-STREAM-INF:") { pendingVariantURL = true }
                if line.hasPrefix("#EXT-X-CONTENT-STEERING:") { continue }
                // javcosmos 源站会在播放列表里插入私有 #EXT-X-TOKEN 行；
                // 分片地址本身已携带签名票据，剔除该非标准标签避免 AVPlayer 解析失败。
                if line.hasPrefix("#EXT-X-TOKEN=") || line.hasPrefix("#EXT-X-TOKEN:") { continue }
                if line.hasPrefix("#EXT-X-DATERANGE:") {
                    output.append(stripDaterangeURLs(line))
                    continue
                }
                if line.contains("URI=\"") {
                    let playlistAttribute = line.hasPrefix("#EXT-X-MEDIA:")
                        || line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:")
                    output.append(rewriteURIAttributes(
                        line,
                        base: base,
                        token: token,
                        playlistAttribute: playlistAttribute
                    ))
                } else {
                    output.append(line)
                }
                continue
            }
            let absolute = URL(string: line, relativeTo: base)?.absoluteURL
            if pendingVariantURL {
                if let absolute { markPlaylist(absolute, token: token) }
                pendingVariantURL = false
            }
            if let absolute,
               let proxy = proxyURL(for: absolute, token: token) {
                output.append(proxy.absoluteString)
            } else {
                output.append(line)
            }
        }
        return output.joined(separator: "\n")
    }

    private func rewriteURIAttributes(_ line: String, base: URL, token: String, playlistAttribute: Bool) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"URI="([^"]*)""#) else { return line }
        let matches = regex.matches(in: line, range: NSRange(line.startIndex..., in: line))
        var result = line
        for match in matches.reversed() {
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: line) else { continue }
            let raw = String(line[range])
            guard let absolute = URL(string: raw, relativeTo: base)?.absoluteURL else { continue }
            if playlistAttribute { markPlaylist(absolute, token: token) }
            guard let proxy = proxyURL(for: absolute, token: token),
                  let fullRange = Range(match.range, in: result) else { continue }
            result.replaceSubrange(fullRange, with: "URI=\"\(proxy.absoluteString)\"")
        }
        return result
    }

    private func markPlaylist(_ remote: URL, token: String) {
        lock.lock()
        sessionRoutes[token]?.playlistURLs.insert(remote.absoluteString)
        lock.unlock()
    }

    private func stripDaterangeURLs(_ line: String) -> String {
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

    private func proxyURL(for remote: URL, token: String) -> URL? {
        lock.lock()
        let currentPort = port
        var shortKey: String?
        if let routes = sessionRoutes[token] {
            if let existing = routes.reverse[remote.absoluteString] {
                shortKey = existing
            } else {
                let ext = remote.pathExtension.lowercased()
                let safeExt = ext.isEmpty ? "bin" : ext
                let key = "\(routes.nextIndex).\(safeExt)"
                routes.nextIndex += 1
                routes.map[key] = remote
                routes.reverse[remote.absoluteString] = key
                shortKey = key
            }
        }
        lock.unlock()
        guard currentPort > 0 else { return nil }
        if let shortKey {
            return URL(string: "http://127.0.0.1:\(currentPort)/\(token)/s/\(shortKey)")
        }
        guard let component = PeachPlaybackRewriter.leaseComponent(for: remote) else { return nil }
        return URL(string: "http://127.0.0.1:\(currentPort)/\(token)/\(component)")
    }

    // MARK: 响应

    private func respond(_ connection: NWConnection, status: Int, reason: String, headers: [String: String], body: Data, headOnly: Bool) {
        var all: [String: String] = [
            "Content-Length": "\(body.count)",
            "Connection": "close",
            "Access-Control-Allow-Origin": "*",
        ]
        for (key, value) in headers { all[key] = value }
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        for key in all.keys.sorted() {
            head += "\(key): \(all[key]!)\r\n"
        }
        head += "\r\n"
        var payload = Data(head.utf8)
        if !headOnly { payload.append(body) }
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func reason(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 410: return "Gone"
        case 416: return "Range Not Satisfiable"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return "OK"
        }
    }

    // MARK: 工具

    private static func contentType(_ url: URL, data: Data) -> String {
        switch url.pathExtension.lowercased() {
        case "m3u8", "m3u": return "application/vnd.apple.mpegurl"
        case "ts": return "video/mp2t"
        case "m4s", "mp4", "m4v", "jpvr": return "video/mp4"
        case "key": return "application/octet-stream"
        case "jpg", "jpeg": return "image/jpeg"
        case "png", "jplp": return "image/png"
        case "webp": return "image/webp"
        default:
            if data.count >= 1, data[data.startIndex] == 0x47 { return "video/mp2t" }
            return "application/octet-stream"
        }
    }

    private static func encode(_ text: String) -> String? {
        guard let data = text.data(using: .utf8) else { return nil }
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func decode(_ text: String) -> String? {
        var value = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value += "=" }
        guard let data = Data(base64Encoded: value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

private final class JavPortBox: @unchecked Sendable {
    var port: UInt16?
    var failed = false
}