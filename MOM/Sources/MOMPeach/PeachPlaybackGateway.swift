import Foundation
import Network
import MOMDesign

/// 媒体库播放回环网关（对齐 5.1 PeachPlaybackLoopbackGateway 的职责边界）：
/// 1) 115 downurl 返回的 CDN 直链同时要求 UA / Referer / 当次响应 Cookie，AVPlayer 无法为 HLS
///    子清单、密钥与分片逐个注入这些头，直连会出现 403 或只出首屏；
///    这里把每条线路换成 `http://127.0.0.1:<port>/<lease>/<base64>`，所有请求由本机带齐请求头回源。
/// 2) HLS 清单逐行改写：嵌套 m3u8、EXT-X-KEY/MEDIA/MAP 的 URI、相对分片全部改写成回环短路由，
///    AVPlayer 只看见 localhost，不再受 CDN 重定向与跨域 Cookie 影响。
/// 3) 普通 MP4/TS 分片流式透传，保留 Range / 206 / Content-Range，拖动进度条不会整段重下。
/// 4) 回声环健康探测：退后台后端口可能失效，取租约前 TCP 探测失败就重建监听。
public final class PeachPlaybackGateway: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public static let shared = PeachPlaybackGateway()

    public struct Lease: Sendable {
        public let token: String
        public let url: URL
    }

    private struct Session {
        let remote: URL
        let headers: [String: String]
    }

    private final class LeaseRoutes {
        var map: [String: URL] = [:]
        var reverse: [String: String] = [:]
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
        var rawTask: Peach115RawMediaClient.Task?
        init(connection: NWConnection, remote: URL) {
            self.connection = connection
            self.remote = remote
        }
    }

    private let queue = DispatchQueue(label: "mom.peach.playback.gateway", qos: .userInitiated)
    /// 回环监听探测/启动可能等待 0.6~8 秒，异步入口统一放到独立队列，避免阻塞主线程或网络回调队列。
    private let leaseQueue = DispatchQueue(label: "mom.peach.playback.gateway.lease", qos: .userInitiated)
    /// 强持有 115 原始回源的 Task 到请求结束，避免 Worker 因返回值被丢弃而提前释放。
    private var rawFetchTasks: [UUID: Peach115RawMediaClient.Task] = [:]
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var listenerHealthy = false
    private var starting = false
    private var lastLoopbackProbeAt = Date.distantPast
    private var sessions: [String: Session] = [:]
    private var sessionOrder: [String] = []
    private var sessionRoutes: [String: LeaseRoutes] = [:]
    private var cache: [String: CacheEntry] = [:]
    private var cacheOrder: [String] = []
    private var streamRelays: [Int: StreamRelay] = [:]
    private let cacheByteLimit = 32 * 1024 * 1024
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
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        urlSession = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)

        let streamConfiguration = URLSessionConfiguration.ephemeral
        streamConfiguration.timeoutIntervalForRequest = 25
        streamConfiguration.timeoutIntervalForResource = 300
        streamConfiguration.httpMaximumConnectionsPerHost = 8
        streamConfiguration.requestCachePolicy = .reloadIgnoringLocalCacheData
        streamConfiguration.httpShouldSetCookies = false
        streamConfiguration.httpCookieStorage = nil
        streamConfiguration.httpCookieAcceptPolicy = .never
        let operationQueue = OperationQueue()
        operationQueue.name = "mom.peach.playback.stream"
        operationQueue.maxConcurrentOperationCount = 1
        streamSession = URLSession(configuration: streamConfiguration, delegate: self, delegateQueue: operationQueue)
    }

    // MARK: - 115 回源请求头隔离

    private static func is115Host(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "115.com" || lower.hasSuffix(".115.com")
            || lower == "115cdn.com" || lower.hasSuffix(".115cdn.com")
            || lower == "115cdn.net" || lower.hasSuffix(".115cdn.net")
    }

    /// 115 CDN 的防盗链校验只认 downurl 当次 UA / Referer / Cookie；
    /// 其他来源的 Origin / Accept-Language 等头混入会触发 403。
    /// 同时强制 `Accept-Encoding: identity`，避免 URLSession 自动解压缩与 Range 字节偏移错位。
    private static func upstreamHeaders(_ rawHeaders: [String: String], for remote: URL) -> [String: String] {
        let host = remote.host ?? ""
        let is115 = is115Host(host)
        let allowed115: Set<String> = ["user-agent", "referer", "cookie", "accept", "accept-encoding"]
        var result: [String: String] = [:]
        for (key, value) in rawHeaders where !value.isEmpty {
            let lower = key.lowercased()
            if is115 && !allowed115.contains(lower) { continue }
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
            result[canonical] = value
        }
        if is115 {
            if result["User-Agent"] == nil { result["User-Agent"] = "Mozilla/5.0 115Browser/27.0.5.7" }
            if result["Referer"] == nil { result["Referer"] = "https://115.com/" }
        }
        if result["Accept"] == nil { result["Accept"] = "*/*" }
        if result["Accept-Encoding"] == nil { result["Accept-Encoding"] = "identity" }
        return result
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
        // 关键：手动 Cookie 头必须关闭 URLSession 的 Cookie 处理，否则系统 Cookie 存储会覆盖/剥离该头，
        // 115 CDN 因缺少登录 Cookie + downurl 响应 Cookie（acw_tc 等）直接返回 403。
        request.httpShouldHandleCookies = false
        for (field, value) in upstreamHeaders(headers, for: remote) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let range, !range.isEmpty {
            request.setValue(range, forHTTPHeaderField: "Range")
        }
        return request
    }

    // MARK: - 租约

    public func lease(for remote: URL, headers: [String: String]) -> Lease? {
        guard let scheme = remote.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        ensureHealthy()
        lock.lock()
        let currentPort = port
        lock.unlock()
        guard currentPort > 0,
              let component = PeachPlaybackRewriter.leaseComponent(for: remote) else { return nil }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let preparedHeaders = Self.upstreamHeaders(headers, for: remote)
        lock.lock()
        sessions[token] = Session(remote: remote, headers: preparedHeaders)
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
        MOMRuntimeLog.log("[Peach网关] 租约 host=\(remote.host ?? "-") path=\(remote.path.prefix(60)) ext=\(remote.pathExtension.lowercased()) headers=\(preparedHeaders.keys.sorted())")
        return Lease(token: token, url: local)
    }

    /// 异步取租约：把回环健康探测与监听启动移出调用线程（主线程调用方必须走这里）。
    public func leaseAsync(for remote: URL, headers: [String: String]) async -> Lease? {
        await withCheckedContinuation { continuation in
            leaseQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: self.lease(for: remote, headers: headers))
            }
        }
    }

    /// 异步预热：避免主线程触发 prepare() 的阻塞等待。
    public func prewarmAsync(for remote: URL, headers: [String: String]) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            leaseQueue.async { [weak self] in
                self?.prewarm(for: remote, headers: headers)
                continuation.resume()
            }
        }
    }

    /// 115 云播预热入口：仅由 Peach 网关处理，Jav 网关不再接管 115 线路。
    /// 直链交给分块 Range 引擎预热首块/尾块；HLS 清单与分片不在此阶段额外占并发连接。
    public func prewarm(for remote: URL, headers: [String: String]) {
        guard let scheme = remote.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return }
        prepare()
        let preparedHeaders = Self.upstreamHeaders(headers, for: remote)
        guard Self.is115Host(remote.host ?? "") else { return }
        if Peach115RawMediaClient.isDirect115Media(remote) {
            Peach115RawMediaClient.shared.prewarmDirect(remote: remote, headers: preparedHeaders)
            MOMRuntimeLog.log("[Peach网关] 115 直链预热 host=\(remote.host ?? "-") ext=\(remote.pathExtension.lowercased())")
        } else {
            MOMRuntimeLog.log("[Peach网关] 115 清单/分片跳过预热 host=\(remote.host ?? "-") ext=\(remote.pathExtension.lowercased())")
        }
    }

    // MARK: - 启动与健康检查

    private func ensureHealthy() {
        prepare()
        lock.lock()
        let currentPort = port
        let currentListener = listener
        let now = Date()
        // 每次租约都做 0.6s 回环探测会拖慢首帧；健康端口 5 秒内只复检一次，失败再重建。
        if currentListener != nil, currentPort > 0, now.timeIntervalSince(lastLoopbackProbeAt) < 5 {
            lock.unlock()
            return
        }
        if currentListener != nil, currentPort > 0 {
            lastLoopbackProbeAt = now
        }
        lock.unlock()
        guard currentListener != nil, currentPort > 0 else { return }
        if !Self.probeLoopback(port: currentPort) {
            MOMRuntimeLog.log("[Peach网关] 回环探测失败，重建监听 127.0.0.1:\(currentPort)")
            restartListener()
            lock.lock()
            lastLoopbackProbeAt = Date()
            lock.unlock()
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
        let stateQueue = DispatchQueue(label: "mom.peach.playback.gateway.probe")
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
        // 只绑定 loopback，避免全接口监听触发 iOS 本地网络权限弹窗。
        if let (candidate, actual) = startAttempt() {
            lock.lock()
            listener = candidate
            port = actual
            listenerHealthy = true
            lastLoopbackProbeAt = Date()
            lock.unlock()
            MOMRuntimeLog.log("[Peach网关] 已启动 127.0.0.1:\(actual)")
            return
        }
        lock.lock()
        listener = nil
        port = 0
        listenerHealthy = false
        lock.unlock()
        MOMRuntimeLog.log("[Peach网关] 启动失败：无可用回环端口")
    }

    private func startAttempt() -> (NWListener, UInt16)? {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let candidate = try? NWListener(using: parameters) else { return nil }
        let ready = DispatchSemaphore(value: 0)
        let box = PeachPortBox()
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
                MOMRuntimeLog.log("[Peach网关] 监听已失效，将在下次取线路前重建")
            } else {
                self.lock.unlock()
            }
        }
    }

    // MARK: - 连接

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
            respond(connection, status: 400, reason: Self.reason(for: 400), headers: [:], body: Data(), headOnly: false)
            return
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            connection.cancel()
            return
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            respond(connection, status: 400, reason: Self.reason(for: 400), headers: [:], body: Data(), headOnly: false)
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
            respond(connection, status: 405, reason: Self.reason(for: 405), headers: [:], body: Data(), headOnly: false)
            return
        }
        guard let components = URLComponents(string: request.target) else {
            respond(connection, status: 404, reason: Self.reason(for: 404), headers: [:], body: Data(), headOnly: false)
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
                respond(connection, status: 404, reason: Self.reason(for: 404), headers: [:], body: Data(), headOnly: false)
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
            respond(connection, status: 404, reason: Self.reason(for: 404), headers: [:], body: Data(), headOnly: false)
            return
        }
        lock.lock()
        let session = sessions[token]
        lock.unlock()
        guard let session else {
            respond(connection, status: 410, reason: Self.reason(for: 410), headers: [:], body: Data(), headOnly: false)
            return
        }
        let range = request.headers["range"]
        let playlistLike = Self.looksLikePlaylistURL(remoteURL)

        // 普通媒体：缓存命中先答（预热/重复 seek），否则流式透传，边下边喂给 AVPlayer。
        if request.method == "GET", !playlistLike {
            if let cached = cacheValue(for: remoteURL.absoluteString), cached.contentType != Self.playlistMIME {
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
                respond(connection, status: status, reason: Self.reason(for: status), headers: headers, body: payload, headOnly: false)
                return
            }
            streamPassthrough(remote: remoteURL, headers: session.headers, range: range, connection: connection)
            return
        }

        if request.method == "HEAD", !playlistLike, Self.is115Host(remoteURL.host ?? "") {
            streamPassthrough115(remote: remoteURL, headers: session.headers, range: range ?? "bytes=0-1", connection: connection, headOnly: true)
            return
        }

        fetchBuffered(remote: remoteURL, headers: session.headers, range: range, token: token, retry: 2) { [weak self] result in
            guard let self else {
                connection.cancel()
                return
            }
            guard let result else {
                MOMRuntimeLog.log("[Peach网关] 回源失败 host=\(remoteURL.host ?? "-") file=\(remoteURL.lastPathComponent.prefix(40))")
                self.respond(connection, status: 502, reason: Self.reason(for: 502), headers: [:], body: Data(), headOnly: request.method == "HEAD")
                return
            }
            var payload = result.data
            var status = result.status
            var contentRange = result.contentRange
            let isPlaylist = result.contentType == Self.playlistMIME
            if let range, !range.isEmpty, !isPlaylist {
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
            if let contentRange, !contentRange.isEmpty { headers["Content-Range"] = contentRange }
            self.respond(connection, status: status, reason: Self.reason(for: status), headers: headers, body: payload, headOnly: request.method == "HEAD")
        }
    }

    private static let playlistMIME = "application/vnd.apple.mpegurl"

    // MARK: - 流式回源

    private func streamPassthrough(remote: URL, headers: [String: String], range: String?, connection: NWConnection) {
        if Self.is115Host(remote.host ?? "") {
            streamPassthrough115(remote: remote, headers: headers, range: range, connection: connection, headOnly: false)
            return
        }
        let request = Self.makeUpstreamRequest(remote: remote, headers: headers, range: range)
        let task = streamSession.dataTask(with: request)
        let relay = StreamRelay(connection: connection, remote: remote)
        lock.lock()
        streamRelays[task.taskIdentifier] = relay
        lock.unlock()
        task.resume()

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

    /// 115 CDN 直链必须绕开 URLSession：系统会在发送阶段剥离手动 Cookie 头，CDN 返回 403 `no cookie`。
    private func streamPassthrough115(remote: URL, headers: [String: String], range: String?, connection: NWConnection, headOnly: Bool) {
        let relay = StreamRelay(connection: connection, remote: remote)
        // 本地连接关闭（拖动/切集/退出）时立刻取消分块流，释放 115 上游并发槽位。
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, isComplete, error in
            if isComplete || error != nil {
                relay.rawTask?.cancel()
                connection.cancel()
            }
        }
        let raw = Peach115RawMediaClient.shared.stream(
            remote: remote,
            headers: headers,
            range: range,
            queue: queue,
            onHead: { head in
                relay.upstreamStatus = head.status
                guard head.status == 200 || head.status == 206 else {
                    let body = (head.errorBody ?? "").prefix(260)
                    MOMRuntimeLog.log("[Peach网关] 115 回源拒绝 host=\(remote.host ?? "-") status=\(head.status) body=\(body)")
                    connection.cancel()
                    return
                }
                let headerType = (head.value("Content-Type") ?? "").lowercased()
                // 115 CDN 成功响应返回泛型 application/octet-stream；AVPlayer 对本地 HTTP
                // 媒体源需要 video/mp4 等媒体 MIME，否则报「无法打开」。按扩展名纠正。
                let inferredType = Self.contentType(remote, data: Data())
                let type = (headerType.isEmpty || headerType == "application/octet-stream") ? inferredType : headerType
                var status = head.status
                var contentLength = head.value("Content-Length")
                var contentRange = head.value("Content-Range")
                if headOnly {
                    // HEAD 探测：本地回 200 + 完整长度，避免把整段媒体读入内存。
                    status = 200
                    if let cr = contentRange, let slash = cr.lastIndex(of: "/") {
                        let total = cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)
                        if !total.isEmpty, total != "*" { contentLength = total }
                    }
                    contentRange = nil
                }
                var all: [String: String] = [
                    "Content-Type": type,
                    "Accept-Ranges": "bytes",
                    "Cache-Control": "no-store",
                    "Connection": "close",
                ]
                if let contentRange, !contentRange.isEmpty { all["Content-Range"] = contentRange }
                if let contentLength, !contentLength.isEmpty { all["Content-Length"] = contentLength }
                var text = "HTTP/1.1 \(status) \(Self.reason(for: status))\r\n"
                for key in all.keys.sorted() { text += "\(key): \(all[key]!)\r\n" }
                text += "\r\n"
                relay.sentHead = true
                connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in
                    if headOnly { connection.cancel() }
                })
                if headOnly { relay.rawTask?.cancel() }
            },
            onData: { data in
                guard !headOnly, relay.sentHead, !data.isEmpty else { return }
                relay.bytes += data.count
                connection.send(content: data, completion: .contentProcessed { error in
                    if error != nil { relay.rawTask?.cancel() }
                })
            },
            onComplete: { error in
                if relay.sentHead {
                    if let error, !headOnly {
                        MOMRuntimeLog.log("[Peach网关] 115 流式中断 host=\(remote.host ?? "-") bytes=\(relay.bytes) error=\(error.localizedDescription)")
                    }
                    connection.send(content: Data(), completion: .contentProcessed { _ in connection.cancel() })
                } else if relay.upstreamStatus == 0 {
                    MOMRuntimeLog.log("[Peach网关] 115 流式回源失败 host=\(remote.host ?? "-") error=\(error?.localizedDescription ?? "未返回可转发响应")")
                    connection.cancel()
                } else {
                    connection.cancel()
                }
            }
        )
        relay.rawTask = raw
        queue.asyncAfter(deadline: .now() + 45) {
            if !relay.sentHead {
                raw.cancel()
                connection.cancel()
            }
        }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard session === streamSession else {
            // 缓冲回源（urlSession + completionHandler）由闭包处理响应，这里必须放行。
            completionHandler(.allow)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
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
                MOMRuntimeLog.log("[Peach网关] 流式分片中断 bytes=\(relay.bytes) error=\(error.localizedDescription)")
            }
            relay.connection.send(content: Data(), completion: .contentProcessed { _ in relay.connection.cancel() })
        } else {
            MOMRuntimeLog.log("[Peach网关] 流式回源失败 host=\(relay.remote.host ?? "-") status=\(relay.upstreamStatus) error=\(error?.localizedDescription ?? "未返回可转发响应")")
            relay.connection.cancel()
        }
    }

    /// 跨主机 302/307（CDN 调度）时手动重建请求，保证 UA / Referer / Cookie 不被系统丢弃。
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
        for (field, value) in Self.upstreamHeaders(originalHeaders, for: target) {
            rebuilt.setValue(value, forHTTPHeaderField: field)
        }
        if let range = original.value(forHTTPHeaderField: "Range") {
            rebuilt.setValue(range, forHTTPHeaderField: "Range")
        }
        MOMRuntimeLog.log("[Peach网关] 跟随重定向 from=\(original.url?.host ?? "-") to=\(target.host ?? "-") status=\(response.statusCode)")
        completionHandler(rebuilt)
    }

    // MARK: - 缓冲回源 + 播放列表改写

    private func fetchBuffered(
        remote: URL,
        headers: [String: String],
        range: String?,
        token: String,
        retry: Int,
        completion: @escaping (BufferedResponse?) -> Void
    ) {
        let cacheKey = remote.absoluteString
        if let cached = cacheValue(for: cacheKey) {
            if cached.contentType == Self.playlistMIME, let text = String(data: cached.data, encoding: .utf8) {
                let rewritten = rewritePlaylist(text, base: remote, token: token)
                completion(BufferedResponse(data: Data(rewritten.utf8), contentType: Self.playlistMIME, status: 200, contentRange: nil))
            } else {
                completion(BufferedResponse(data: cached.data, contentType: cached.contentType, status: 200, contentRange: nil))
            }
            return
        }

        if Self.is115Host(remote.host ?? "") {
            fetchBuffered115(remote: remote, headers: headers, range: range, token: token, cacheKey: cacheKey, retry: retry, completion: completion)
            return
        }

        let request = Self.makeUpstreamRequest(remote: remote, headers: headers, range: range)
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
                MOMRuntimeLog.log("[Peach网关] 回源失败 host=\(remote.host ?? "-") status=\(status) error=\(error?.localizedDescription ?? "-")")
                completion(nil)
                return
            }
            let headerType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let contentRange = http.value(forHTTPHeaderField: "Content-Range")

            if headerType.contains("mpegurl") || headerType.contains("m3u8"),
               let text = String(data: raw, encoding: .utf8) {
                let rewritten = self.rewritePlaylist(text, base: remote, token: token)
                self.storeCache(key: cacheKey, data: raw, contentType: Self.playlistMIME)
                completion(BufferedResponse(data: Data(rewritten.utf8), contentType: Self.playlistMIME, status: 200, contentRange: nil))
                return
            }
            if let text = Self.playlistText(raw), Self.looksLikePlaylist(text) {
                let rewritten = self.rewritePlaylist(text, base: remote, token: token)
                self.storeCache(key: cacheKey, data: raw, contentType: Self.playlistMIME)
                completion(BufferedResponse(data: Data(rewritten.utf8), contentType: Self.playlistMIME, status: 200, contentRange: nil))
                return
            }

            let type = headerType.isEmpty ? Self.contentType(remote, data: raw) : headerType
            // 普通小分片（密钥、图片）缓存，避免同一直播会话反复回源；大媒体不缓存，保持流式。
            if raw.count <= 2 * 1024 * 1024 {
                self.storeCache(key: cacheKey, data: raw, contentType: type)
            }
            completion(BufferedResponse(data: raw, contentType: type, status: http.statusCode, contentRange: contentRange))
        }
        task.resume()
    }

    private func fetchBuffered115(
        remote: URL,
        headers: [String: String],
        range: String?,
        token: String,
        cacheKey: String,
        retry: Int,
        completion: @escaping (BufferedResponse?) -> Void
    ) {
        let taskKey = UUID()
        let task = Peach115RawMediaClient.shared.fetch(remote: remote, headers: headers, range: range, queue: queue) { [weak self] head, data, error in
            guard let self else { return }
            self.rawFetchTasks.removeValue(forKey: taskKey)
            guard error == nil, let head, let raw = data, (200...299).contains(head.status) else {
                let status = head?.status ?? 0
                let transient = error != nil || status == 408 || status == 429 || status >= 500
                if retry > 0 && transient {
                    self.queue.asyncAfter(deadline: .now() + 0.35) {
                        self.fetchBuffered115(remote: remote, headers: headers, range: range, token: token, cacheKey: cacheKey, retry: retry - 1, completion: completion)
                    }
                    return
                }
                let detail: String
                if let body = head?.errorBody, !body.isEmpty {
                    detail = String(body.prefix(260))
                } else {
                    detail = error?.localizedDescription ?? "-"
                }
                MOMRuntimeLog.log("[Peach网关] 回源失败 host=\(remote.host ?? "-") status=\(status) detail=\(detail)")
                completion(nil)
                return
            }
            let headerType = (head.value("Content-Type") ?? "").lowercased()
            let contentRange = head.value("Content-Range")
            if headerType.contains("mpegurl") || headerType.contains("m3u8") || raw.count < 4096 {
                MOMRuntimeLog.log("[Peach网关] 回源响应 host=\(remote.host ?? "-") status=\(head.status) bytes=\(raw.count) type=\(headerType.isEmpty ? "-" : headerType)")
            }
            if headerType.contains("mpegurl") || headerType.contains("m3u8"),
               let text = String(data: raw, encoding: .utf8) {
                let rewritten = self.rewritePlaylist(text, base: remote, token: token)
                self.storeCache(key: cacheKey, data: raw, contentType: Self.playlistMIME)
                completion(BufferedResponse(data: Data(rewritten.utf8), contentType: Self.playlistMIME, status: 200, contentRange: nil))
                return
            }
            if let text = Self.playlistText(raw), Self.looksLikePlaylist(text) {
                let rewritten = self.rewritePlaylist(text, base: remote, token: token)
                self.storeCache(key: cacheKey, data: raw, contentType: Self.playlistMIME)
                completion(BufferedResponse(data: Data(rewritten.utf8), contentType: Self.playlistMIME, status: 200, contentRange: nil))
                return
            }
            let inferredType = Self.contentType(remote, data: raw)
            let type = (headerType.isEmpty || headerType == "application/octet-stream") ? inferredType : headerType
            if raw.count <= 2 * 1024 * 1024 {
                self.storeCache(key: cacheKey, data: raw, contentType: type)
            }
            completion(BufferedResponse(data: raw, contentType: type, status: head.status, contentRange: contentRange))
        }
        rawFetchTasks[taskKey] = task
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
        guard !data.isEmpty, data.count <= 16 * 1024 * 1024 else { return }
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

    // MARK: - 播放列表改写（纯逻辑，Linux 模拟测试同源编译）

    static func playlistText(_ data: Data) -> String? {
        PeachPlaybackRewriter.playlistText(data)
    }

    static func looksLikePlaylist(_ text: String) -> Bool {
        PeachPlaybackRewriter.looksLikePlaylist(text)
    }

    static func looksLikePlaylistURL(_ url: URL) -> Bool {
        PeachPlaybackRewriter.looksLikePlaylistURL(url)
    }

    private func rewritePlaylist(_ text: String, base: URL, token: String) -> String {
        PeachPlaybackRewriter.rewritePlaylist(text, base: base) { [weak self] absolute in
            self?.proxyURL(for: absolute, token: token)
        }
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

    // MARK: - 响应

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

    static func reason(for status: Int) -> String {
        PeachPlaybackRewriter.reason(for: status)
    }

    // MARK: - 工具

    static func contentType(_ url: URL, data: Data) -> String {
        PeachPlaybackRewriter.contentType(url, data: data)
    }

    /// Range 切片（bytes=a-b / a- / -n），供缓存命中与回源 206 共用。
    static func slice(data: Data, range: String) -> (data: Data, start: Int, end: Int, total: Int)? {
        PeachPlaybackRewriter.slice(data: data, range: range)
    }

    static func encode(_ text: String) -> String? {
        PeachPlaybackRewriter.encode(text)
    }

    static func decode(_ text: String) -> String? {
        PeachPlaybackRewriter.decode(text)
    }

}

private final class PeachPortBox: @unchecked Sendable {
    var port: UInt16?
    var failed = false
}