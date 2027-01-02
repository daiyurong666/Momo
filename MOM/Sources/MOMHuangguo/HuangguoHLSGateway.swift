import Foundation
import Network

/// 黄果 HLS 回环网关：AVPlayer 只读 127.0.0.1，网关回源到真实 CDN 并做播放列表改写。
/// 与 5.1 `PeachHuangguoResourceLoader` + 回环代理同职责：
/// - 保留远端 host/path/query，不破坏签名
/// - `#EXT-X-KEY` / `#EXT-X-MAP` / 分片 / 子播放列表统一改写为本机地址
/// - 转发 Referer / UA / 授信域 Bearer，支持 Range
final class HGHLSGateway: @unchecked Sendable {
    static let shared = HGHLSGateway()

    struct Lease: Sendable {
        let token: String
        let url: URL
    }

    private let queue = DispatchQueue(label: "mom.huangguo.hls.gateway", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var listenerHealthy = false
    private var starting = false
    private var activeTokens = Set<String>()
    private var plainHosts = Set<String>()

    private struct PlaylistEntry {
        let data: Data
        let contentType: String
        let status: Int
        let contentRange: String?
        let createdAt: Date
    }
    private typealias PlaylistCompletion = (Data?, String, Int, String?) -> Void
    private var playlistCache: [String: PlaylistEntry] = [:]
    private var playlistWaiters: [String: [PlaylistCompletion]] = [:]
    private static let playlistPrefetchTTL: TimeInterval = 25
    private let urlSession: URLSession

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // 5.1 `PeachPlaybackLoopbackGateway.m` 对黄果回源固定 tlsMax = TLS 1.2
        // （2.72 的兼容措施，JavDay 才放开到 1.3）。iOS 27 的 URLSession 默认会
        // 协商 TLS 1.3，真机日志里黄果播放列表域直接 -1200；AVPlayer 直连同域
        // 也 -1200，所以必须由网关按 5.1 的 TLS 1.2 上限回源。
        configuration.tlsMaximumSupportedProtocolVersion = .TLSv12
        urlSession = URLSession(configuration: configuration)
    }

    var endpoint: String? {
        lock.lock()
        defer { lock.unlock() }
        return port > 0 ? "127.0.0.1:\(port)" : nil
    }

    func lease(for remote: URL) -> Lease? {
        ensureHealthy()
        lock.lock()
        let currentPort = port
        lock.unlock()
        guard currentPort > 0 else {
            HGLog.write("HLS 网关未启动")
            return nil
        }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        lock.lock()
        activeTokens.insert(token)
        lock.unlock()
        guard let encoded = Self.encode(remote.absoluteString),
              let url = URL(string: "http://127.0.0.1:\(currentPort)/\(token)/\(encoded)") else {
            return nil
        }
        HGLog.write("HLS 网关会话 \(token.prefix(8)) → \(remote.absoluteString)")
        // 抢在 AVPlayer 首次请求前预取并改写播放列表：与播放器页面转场并行，
        // 同时提前预热 key/分片媒体域 DoH；请求到达时命中缓存或加入同一在途请求。
        prefetchPlaylist(remote: remote, token: token)
        return Lease(token: token, url: url)
    }

    /// 资源加载器改写播放列表时，把子资源（key / 分片 / 子播放列表）也交回本机网关。
    /// 这样 AVFoundation 永远不会直连黄果 CDN（不再触发系统 TLS -1200/-1202），
    /// 所有回源统一走网关的 DoH + 固定 IP HTTP 通道。
    func proxyURLForResource(_ remote: URL) -> URL? {
        ensureHealthy()
        lock.lock()
        let currentPort = port
        if currentPort > 0 { activeTokens.insert("shared") }
        lock.unlock()
        guard currentPort > 0,
              let encoded = Self.encode(remote.absoluteString) else { return nil }
        return URL(string: "http://127.0.0.1:\(currentPort)/shared/\(encoded)")
    }

    func stop() {
        lock.lock()
        let current = listener
        listener = nil
        port = 0
        listenerHealthy = false
        activeTokens.removeAll()
        playlistCache.removeAll()
        lock.unlock()
        current?.cancel()
    }

    // MARK: 启动

    /// iOS 退后台/锁屏后回环监听可能被系统回收，但 listener 对象仍在、port 未变；
    /// 每次取会话/改写播放列表前对 127.0.0.1:port 做一次轻量 TCP 探测，失败立即重建监听。
    private func ensureHealthy() {
        prepare()
        lock.lock()
        let currentPort = port
        let currentListener = listener
        lock.unlock()
        guard currentListener != nil, currentPort > 0 else { return }
        if !Self.probeLoopback(port: currentPort) {
            HGLog.write("HLS 网关回环探测失败，重建监听 127.0.0.1:\(currentPort)")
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
        let stateQueue = DispatchQueue(label: "mom.huangguo.gateway.probe")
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
        // 只绑定 loopback。旧实现失败后退回 all interfaces，会触发 iOS
        // “查找本地网络中的设备”权限弹窗；黄果播放只需要 127.0.0.1。
        if let (candidate, actual) = startAttempt(loopbackOnly: true) {
            lock.lock()
            listener = candidate
            port = actual
            listenerHealthy = true
            activeTokens.insert("shared")
            lock.unlock()
            HGLog.write("HLS 网关已启动 127.0.0.1:\(actual)")
            return
        }
        lock.lock()
        listener = nil
        port = 0
        listenerHealthy = false
        lock.unlock()
        HGLog.write("HLS 网关 loopback 启动失败，播放计划保留远端直连兜底")
    }

    private func startAttempt(loopbackOnly: Bool) -> (NWListener, UInt16)? {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false
        if loopbackOnly {
            parameters.requiredInterfaceType = .loopback
            // 只绑定 127.0.0.1，避免 iOS 把监听当成“查找本地网络中的设备”而弹权限框。
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        }
        guard let candidate = try? NWListener(using: parameters) else { return nil }
        let ready = DispatchSemaphore(value: 0)
        let box = PortBox()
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
                HGLog.write("HLS 网关监听已失效，将在下次播放前重建")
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

    private struct Request {
        let method: String
        let target: String
        let headers: [String: String]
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
        route(
            Request(
                method: String(parts[0]).uppercased(),
                target: String(parts[1]),
                headers: headers
            ),
            connection: connection
        )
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
        guard pieces.count == 2,
              let token = pieces.first.map(String.init),
              let encoded = pieces.last.map(String.init),
              let remoteText = Self.decode(encoded),
              let remote = URL(string: remoteText),
              let scheme = remote.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            HGLog.write("HLS 网关拒绝请求 404 targetLen=\(request.target.count) pieces=\(pieces.count)")
            respond(connection, status: 404, reason: "Not Found", headers: [:], body: Data(), headOnly: false)
            return
        }
        lock.lock()
        let tokenValid = activeTokens.contains(token)
        lock.unlock()
        guard tokenValid else {
            HGLog.write("HLS 网关拒绝请求 tokenInvalid host=\(remote.host ?? "-") ext=\(remote.pathExtension.lowercased())")
            respond(connection, status: 403, reason: "Forbidden", headers: [:], body: Data(), headOnly: false)
            return
        }
        let playlistRequest = Self.isPlaylist(remote)
        let rangeHeader = request.headers["range"]
        HGLog.write("HLS 网关客户端请求 method=\(request.method) host=\(remote.host ?? "-") file=\(remote.lastPathComponent.prefix(48)) playlist=\(playlistRequest) range=\(rangeHeader ?? "-")")
        if request.method == "GET", !playlistRequest {
            streamResource(remote: remote, range: rangeHeader, connection: connection)
            return
        }
        if playlistRequest {
            loadPlaylist(remote: remote, token: token) { [weak self] data, contentType, status, contentRange in
                guard let self else { return }
                guard let data else {
                    let code = (400...599).contains(status) ? status : 502
                    self.respond(connection, status: code, reason: Self.reason(for: code), headers: [:], body: Data(), headOnly: request.method == "HEAD")
                    return
                }
                var headers = ["Content-Type": contentType, "Accept-Ranges": "bytes", "Cache-Control": "no-store"]
                if let contentRange, !contentRange.isEmpty {
                    headers["Content-Range"] = contentRange
                }
                self.respond(connection, status: status, reason: Self.reason(for: status), headers: headers, body: data, headOnly: request.method == "HEAD")
            }
            return
        }
        fetch(remote: remote, token: token, range: rangeHeader, isPlaylist: false) { [weak self] data, contentType, status, contentRange, _ in
            guard let self else { return }
            guard let data else {
                let code = (400...599).contains(status) ? status : 502
                self.respond(connection, status: code, reason: Self.reason(for: code), headers: [:], body: Data(), headOnly: request.method == "HEAD")
                return
            }
            var headers = ["Content-Type": contentType, "Accept-Ranges": "bytes", "Cache-Control": "no-store"]
            if let contentRange, !contentRange.isEmpty { headers["Content-Range"] = contentRange }
            self.respond(connection, status: status, reason: Self.reason(for: status), headers: headers, body: data, headOnly: request.method == "HEAD")
        }
    }

    // MARK: 播放列表预取与在途合并

    private func prefetchPlaylist(remote: URL, token: String) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.loadPlaylist(remote: remote, token: token) { _, _, _, _ in }
        }
    }

    private func playlistCacheKey(token: String, remote: URL) -> String {
        // lease token 与会话一一对应；shared token 被资源加载器多个播放列表复用，需带远程地址。
        token == "shared" ? "\(token)|\(remote.absoluteString)" : token
    }

    private func loadPlaylist(remote: URL, token: String, completion: @escaping PlaylistCompletion) {
        let now = Date()
        let key = playlistCacheKey(token: token, remote: remote)
        lock.lock()
        if let entry = playlistCache[key], now.timeIntervalSince(entry.createdAt) < Self.playlistPrefetchTTL {
            lock.unlock()
            HGLog.write("HLS 网关命中播放列表预取 host=\(remote.host ?? "-") bytes=\(entry.data.count)")
            completion(entry.data, entry.contentType, entry.status, entry.contentRange)
            return
        }
        if playlistWaiters[key] != nil {
            playlistWaiters[key]?.append(completion)
            lock.unlock()
            return
        }
        playlistWaiters[key] = [completion]
        lock.unlock()
        HGLog.write("HLS 网关预取播放列表 host=\(remote.host ?? "-") file=\(remote.lastPathComponent.prefix(48))")
        fetch(remote: remote, token: token, range: nil, isPlaylist: true) { [weak self] data, contentType, status, contentRange, _ in
            guard let self else { return }
            self.lock.lock()
            let waiters = self.playlistWaiters.removeValue(forKey: key) ?? []
            if let data, (200...299).contains(status) {
                let cutoff = Date().addingTimeInterval(-Self.playlistPrefetchTTL)
                self.playlistCache = self.playlistCache.filter { $0.value.createdAt > cutoff }
                if self.playlistCache.count >= 12 {
                    if let oldest = self.playlistCache.min(by: { $0.value.createdAt < $1.value.createdAt })?.key {
                        self.playlistCache.removeValue(forKey: oldest)
                    }
                }
                self.playlistCache[key] = PlaylistEntry(data: data, contentType: contentType, status: status, contentRange: contentRange, createdAt: Date())
            }
            self.lock.unlock()
            if let data, (200...299).contains(status) {
                HGLog.write("HLS 网关播放列表预取完成 host=\(remote.host ?? "-") bytes=\(data.count)")
            }
            for waiter in waiters {
                waiter(data, contentType, status, contentRange)
            }
        }
    }

    // MARK: 流式分片

    private func streamResource(remote: URL, range: String?, connection: NWConnection) {
        guard let plain = Self.plainHTTPURL(remote) ?? (remote.scheme?.lowercased() == "http" ? remote : nil) else {
            fetch(remote: remote, token: "", range: range, isPlaylist: false) { [weak self] data, contentType, status, contentRange, _ in
                guard let self else { connection.cancel(); return }
                guard let data else {
                    let code = (400...599).contains(status) ? status : 502
                    self.respond(connection, status: code, reason: Self.reason(for: code), headers: [:], body: Data(), headOnly: false)
                    return
                }
                var headers = ["Content-Type": contentType, "Accept-Ranges": "bytes", "Cache-Control": "no-store"]
                if let contentRange, !contentRange.isEmpty { headers["Content-Range"] = contentRange }
                self.respond(connection, status: status, reason: Self.reason(for: status), headers: headers, body: data, headOnly: false)
            }
            return
        }
        let host = remote.host ?? "-"
        let headers = HGService.shared.mediaHeaders(for: remote)
        let box = StreamBox()
        HGLog.write("HLS 网关流式回源尝试 host=\(host) range=\(range ?? "-")")
        HGPlainHTTP.stream(
            url: plain,
            headers: headers,
            range: range,
            method: "GET",
            maxBytes: 64 * 1024 * 1024,
            onHead: { head in
                guard !box.sent else { return true }
                box.sent = true
                box.status = head.status
                box.contentType = head.contentType
                let type = head.contentType.isEmpty ? "application/octet-stream" : head.contentType
                var all: [String: String] = [
                    "Content-Type": type,
                    "Accept-Ranges": "bytes",
                    "Cache-Control": "no-store",
                    "Connection": "close",
                ]
                if let contentRange = head.headers["content-range"], !contentRange.isEmpty {
                    all["Content-Range"] = contentRange
                }
                let chunked = head.headers["transfer-encoding"]?.lowercased().contains("chunked") == true
                if chunked {
                    all["Transfer-Encoding"] = "chunked"
                } else if let length = head.headers["content-length"], !length.isEmpty {
                    all["Content-Length"] = length
                }
                var text = "HTTP/1.1 \(head.status) \(Self.reason(for: head.status))\r\n"
                for key in all.keys.sorted() {
                    text += "\(key): \(all[key]!)\r\n"
                }
                text += "\r\n"
                connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
                return true
            },
            onBody: { data in
                box.bytes += data.count
                connection.send(content: data, completion: .contentProcessed { _ in })
            },
            completion: { [weak self] error in
                guard let self else { connection.cancel(); return }
                if box.sent {
                    HGLog.write("HLS 网关流式回源完成 host=\(host) status=\(box.status) bytes=\(box.bytes) type=\(box.contentType) range=\(range ?? "-") error=\(error ?? "none")")
                    connection.send(content: Data(), completion: .contentProcessed { _ in connection.cancel() })
                } else {
                    HGLog.write("HLS 网关流式回源失败 host=\(host) detail=\(error ?? "未知")，转缓冲回源")
                    self.fetch(remote: remote, token: "", range: range, isPlaylist: false) { [weak self] data, contentType, status, contentRange, _ in
                        guard let self else { connection.cancel(); return }
                        guard let data else {
                            let code = (400...599).contains(status) ? status : 502
                            self.respond(connection, status: code, reason: Self.reason(for: code), headers: [:], body: Data(), headOnly: false)
                            return
                        }
                        var headers = ["Content-Type": contentType, "Accept-Ranges": "bytes", "Cache-Control": "no-store"]
                        if let contentRange, !contentRange.isEmpty { headers["Content-Range"] = contentRange }
                        self.respond(connection, status: status, reason: Self.reason(for: status), headers: headers, body: data, headOnly: false)
                    }
                }
            }
        )
    }

    private func fetch(
        remote: URL,
        token: String,
        range: String?,
        isPlaylist: Bool,
        completion: @escaping (Data?, String, Int, String?, URL?) -> Void
    ) {
        let host = remote.host ?? "-"
        if remote.scheme?.lowercased() == "http" {
            fetchPlain(remote: remote, token: token, range: range, isPlaylist: isPlaylist, completion: completion)
            return
        }
        guard let plain = Self.plainHTTPURL(remote) else {
            fetchTLS(remote: remote, token: token, range: range, isPlaylist: isPlaylist, completion: completion)
            return
        }
        // 黄果媒体域的真机问题是系统 DNS 劫持：先走 DoH + 固定 IP 的 HTTP 明文通道，
        // 避免每次先撞 URLSession TLS -1200/-1202 再降级，既更稳也省掉 2–3 秒起播延迟。
        HGLog.write("HLS 网关尝试 DoH 明文回源 host=\(host) playlist=\(isPlaylist)")
        fetchPlain(remote: plain, token: token, range: range, isPlaylist: isPlaylist) { [weak self] data, contentType, status, contentRange, responseURL in
            guard let self else { return }
            if data != nil {
                completion(data, contentType, status, contentRange, responseURL)
                return
            }
            // 源站若只放行 HTTPS，再用系统 TLS 兜底一次。
            self.fetchTLS(remote: remote, token: token, range: range, isPlaylist: isPlaylist, completion: completion)
        }
    }

    /// URLSession HTTPS 兜底：HTTP 明文 + DoH 都失败时的最后路径。
    private func fetchTLS(
        remote: URL,
        token: String,
        range: String?,
        isPlaylist: Bool,
        tlsRetryDone: Bool = false,
        completion: @escaping (Data?, String, Int, String?, URL?) -> Void
    ) {
        var request = URLRequest(url: remote)
        request.timeoutInterval = 30
        for (field, value) in HGService.shared.mediaHeaders(for: remote) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let range, !range.isEmpty, !isPlaylist {
            request.setValue(range, forHTTPHeaderField: "Range")
        }
        let host = remote.host ?? "-"
        let scheme = remote.scheme ?? "-"
        let task = urlSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            // TLS 握手失败时 URLSession 返回 error（无 HTTP 响应），必须先按 error 分支处理。
            if let error {
                let ns = error as NSError
                HGLog.write("HLS 网关 HTTPS 兜底失败 host=\(host) scheme=\(scheme) code=\(ns.code) isPlaylist=\(isPlaylist)")
                if Self.isTLSTransportFailure(error), !tlsRetryDone {
                    HGLog.write("HLS 网关 HTTPS 兜底同 host 重试一次 host=\(host)")
                    self.fetchTLS(remote: remote, token: token, range: range, isPlaylist: isPlaylist, tlsRetryDone: true, completion: completion)
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 502
                completion(nil, "application/octet-stream", status >= 400 ? status : 502, nil, response?.url ?? remote)
                return
            }
            guard let http = response as? HTTPURLResponse else {
                HGLog.write("HLS 网关 HTTPS 兜底无 HTTP 响应 host=\(host)")
                completion(nil, "application/octet-stream", 502, nil, nil)
                return
            }
            let contentRange = http.value(forHTTPHeaderField: "Content-Range")
            let responseURL = http.url ?? remote
            guard let raw = data, (200...299).contains(http.statusCode) else {
                HGLog.write("HLS 网关 HTTPS 上游拒绝 host=\(host) status=\(http.statusCode) isPlaylist=\(isPlaylist)")
                completion(nil, "application/octet-stream", http.statusCode, contentRange, responseURL)
                return
            }
            let headerType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
            self.finishFetchedResponse(
                raw: raw,
                headerType: headerType,
                status: http.statusCode,
                contentRange: contentRange,
                responseURL: responseURL,
                remote: remote,
                token: token,
                isPlaylist: isPlaylist,
                completion: completion
            )
        }
        task.resume()
    }

    /// HTTP 明文回源：DoH 固定真实 IP，避开系统 DNS 劫持与 URLSession/ATS。
    private func fetchPlain(
        remote: URL,
        token: String,
        range: String?,
        isPlaylist: Bool,
        completion: @escaping (Data?, String, Int, String?, URL?) -> Void
    ) {
        let host = remote.host ?? "-"
        let headers = HGService.shared.mediaHeaders(for: remote)
        HGPlainHTTP.get(
            url: remote,
            headers: headers,
            range: (!isPlaylist && !(range ?? "").isEmpty) ? range : nil,
            method: "GET",
            maxBytes: 64 * 1024 * 1024,
            expect: isPlaylist ? .playlist : .binary
        ) { [weak self] result, failure in
            guard let self else { return }
            guard let result else {
                HGLog.write("HLS 网关 DoH 明文回源失败 host=\(host) isPlaylist=\(isPlaylist) detail=\(failure ?? "未知")")
                completion(nil, "application/octet-stream", 502, nil, remote)
                return
            }
            let contentType = result.contentType.isEmpty
                ? (result.headers["content-type"] ?? "")
                : result.contentType
            let contentRange = result.headers["content-range"]
            guard (200...299).contains(result.status) else {
                HGLog.write("HLS 网关 DoH 明文上游拒绝 host=\(host) status=\(result.status) isPlaylist=\(isPlaylist)")
                completion(nil, contentType.isEmpty ? "application/octet-stream" : contentType,
                           result.status, contentRange, result.finalURL)
                return
            }
            self.markPlainOnlyHost(host)
            HGLog.write("HLS 网关 HTTP 明文回源成功 host=\(host) ip=\(result.connectedIP ?? "system") status=\(result.status) bytes=\(result.body.count) type=\(contentType) isPlaylist=\(isPlaylist)")
            self.finishFetchedResponse(
                raw: result.body,
                headerType: contentType,
                status: result.status,
                contentRange: contentRange,
                responseURL: result.finalURL,
                remote: remote,
                token: token,
                isPlaylist: isPlaylist,
                completion: completion
            )
        }
    }

    private func finishFetchedResponse(
        raw: Data,
        headerType: String,
        status: Int,
        contentRange: String?,
        responseURL: URL,
        remote: URL,
        token: String,
        isPlaylist: Bool,
        completion: @escaping (Data?, String, Int, String?, URL?) -> Void
    ) {
        let playlistByHeader = headerType.lowercased().contains("mpegurl")
        let playlistByBody = raw.prefix(7) == Data("#EXTM3U".utf8)
        if (isPlaylist || playlistByHeader || playlistByBody),
           let text = String(data: raw, encoding: .utf8) {
            let remoteHost = remote.host?.lowercased() ?? ""
            for mediaHost in Self.mediaHosts(in: text) where mediaHost != remoteHost {
                HGDoH.resolve(mediaHost) { _ in }
            }
            let rewritten = self.rewritePlaylist(text, base: responseURL, token: token)
            completion(Data(rewritten.utf8), "application/vnd.apple.mpegurl", status, nil, responseURL)
        } else {
            let type = headerType.isEmpty ? Self.contentType(remote) : headerType
            completion(raw, type, status, contentRange, responseURL)
        }
    }

    private func isPlainOnlyHost(_ host: String) -> Bool {
        let key = host.lowercased()
        lock.lock()
        let contains = plainHosts.contains(key)
        lock.unlock()
        return contains
    }

    private func markPlainOnlyHost(_ host: String) {
        let key = host.lowercased()
        guard !key.isEmpty else { return }
        lock.lock()
        plainHosts.insert(key)
        lock.unlock()
    }

    // MARK: 播放列表改写

    private func rewritePlaylist(_ text: String, base: URL, token: String) -> String {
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
                    output.append(rewriteURIAttributes(line, base: base, token: token))
                } else {
                    output.append(line)
                }
                continue
            }
            if let absolute = URL(string: line, relativeTo: base)?.absoluteURL,
               let scheme = absolute.scheme?.lowercased(),
               scheme == "http" || scheme == "https",
               let proxy = proxyURL(for: absolute, token: token) {
                output.append(proxy.absoluteString)
            } else {
                output.append(line)
            }
        }
        return output.joined(separator: "\n")
    }

    private func rewriteURIAttributes(_ line: String, base: URL, token: String) -> String {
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
                  let proxy = proxyURL(for: absolute, token: token),
                  let fullRange = Range(match.range, in: result) else { continue }
            result.replaceSubrange(fullRange, with: "URI=\"\(proxy.absoluteString)\"")
        }
        return result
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
        lock.unlock()
        guard currentPort > 0,
              let encoded = Self.encode(remote.absoluteString) else { return nil }
        return URL(string: "http://127.0.0.1:\(currentPort)/\(token)/\(encoded)")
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

    // MARK: 工具

    private static func isTLSTransportFailure(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        return [-1200, -1201, -1202, -1203, -1205, -1206, -1004, -1005].contains(ns.code)
    }

    /// HTTPS 回源在 TLS 重试后仍失败时，降级同 host 的 HTTP 明文。
    /// 5.1 对 `tp1–tp8.adjykj.com` 用 CFNetwork 明文绕开 SNI 阻断；
    /// 本包 Info.plist 已有 `NSAllowsArbitraryLoads`，URLSession 明文回源可用。
    /// 保留原 host / path / 签名 query，只换 scheme，不扩大到其他地址。
    private static func plainHTTPURL(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = "http"
        components?.port = nil
        return components?.url
    }

    private static func isPlaylist(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "m3u8" || ext == "m3u"
    }

    private static func reason(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 304: return "Not Modified"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 410: return "Gone"
        case 416: return "Range Not Satisfiable"
        case 429: return "Too Many Requests"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        case 504: return "Gateway Timeout"
        default: return status >= 400 ? "Upstream Error" : "OK"
        }
    }

    private static func contentType(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "m3u8", "m3u": return "application/vnd.apple.mpegurl"
        case "ts": return "video/mp2t"
        case "m4s", "mp4", "m4v": return "video/mp4"
        case "key": return "application/octet-stream"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "webp": return "image/webp"
        default: return "application/octet-stream"
        }
    }

    private static func mediaHosts(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"https?://([A-Za-z0-9.-]+)"#) else { return [] }
        let ns = text as NSString
        var seen = Set<String>()
        var hosts: [String] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges > 1 else { continue }
            let host = ns.substring(with: match.range(at: 1)).lowercased()
            guard !host.isEmpty, !seen.contains(host) else { continue }
            seen.insert(host)
            hosts.append(host)
        }
        return hosts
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

private final class PortBox: @unchecked Sendable {
    var port: UInt16?
    var failed = false
}

private final class StreamBox: @unchecked Sendable {
    var sent = false
    var status = 0
    var contentType = ""
    var bytes = 0
}
