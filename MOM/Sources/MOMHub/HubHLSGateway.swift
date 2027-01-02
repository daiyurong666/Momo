import Foundation
import MOMSecurity
import Network

/// Hub 通用 HLS 回环网关。
///
/// 与旧版相比的关键差异：
/// - 不再只依赖系统 DNS：HTTPS 走 DoH + 固定 IP TLS（保留 SNI/Host/证书校验），HTTP 走 DoH 明文通道；
/// - 播放列表短超时 + 在途合并 + 预取，租约创建后立刻预热首条播放列表与首两个分片；
/// - 分片保留 Range / 206 / Content-Range，兼容 AVPlayer 的探测请求；
/// - 对首个分片做本地切片并缓存，减少起播等待。
public final class HubHLSGateway: @unchecked Sendable {
    public static let shared = HubHLSGateway()

    public struct Lease: Sendable {
        public let token: String
        public let url: URL
    }

    private struct Session {
        let remote: URL
        let headers: [String: String]
        let inlinePlaylist: String?
        let inlineBase: URL?

        init(remote: URL, headers: [String: String], inlinePlaylist: String? = nil, inlineBase: URL? = nil) {
            self.remote = remote
            self.headers = headers
            self.inlinePlaylist = inlinePlaylist
            self.inlineBase = inlineBase
        }
    }

    private struct FetchOutcome {
        let data: Data
        let contentType: String
        let status: Int
        let totalLength: Int
        let contentRange: String?
    }

    private struct CachedMedia {
        let data: Data
        let contentType: String
        let status: Int
        let expires: Date
    }

    private enum FetchResult {
        case success(FetchOutcome)
        case failure(String)
    }

    private let listenerQueue = DispatchQueue(label: "mom.hub.hls.listener", qos: .userInitiated)
    private let workerQueue = DispatchQueue(label: "mom.hub.hls.worker", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var starting = false
    private var sessions: [String: Session] = [:]
    private var playlistCache: [String: CachedMedia] = [:]
    private var playlistInflight: [String: [(FetchResult) -> Void]] = [:]
    private var segmentCache: [String: CachedMedia] = [:]
    private var segmentOrder: [String] = []
    private var segmentInflight: [String: [(FetchResult) -> Void]] = [:]
    private let urlSession: URLSession

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 30
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        urlSession = URLSession(configuration: configuration, delegate: MOMTrustedSessionDelegate.shared, delegateQueue: nil)
    }

    // MARK: 租约

    public func lease(for remote: URL, headers: [String: String], sourceID: String? = nil, prewarm: Bool = true) -> Lease? {
        prepare()
        lock.lock()
        let currentPort = port
        lock.unlock()
        guard currentPort > 0,
              let encoded = Self.encode(remote.absoluteString) else { return nil }

        // 内部键把源 ID 带到每个子请求；真正发请求前由 cookieHeaders 还原为按目标域名匹配的 Cookie 头。
        var sessionHeaders = headers.filter { $0.key.lowercased() != "x-mom-hub-cookie-source" }
        if let sourceID, !sourceID.isEmpty {
            sessionHeaders["X-MOM-Hub-Cookie-Source"] = sourceID
        }

        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        lock.lock()
        sessions[token] = Session(remote: remote, headers: sessionHeaders)
        if sessions.count > 96 {
            let overflow = sessions.keys.prefix(sessions.count - 64)
            for key in overflow { sessions.removeValue(forKey: key) }
        }
        lock.unlock()

        // 只预热最终选中的主候选；其余候选等切换时首请求按需加载，避免 8 路并发预热争抢带宽。
        if prewarm {
            workerQueue.async { [weak self] in
                self?.loadPlaylist(remote: remote, headers: sessionHeaders, token: token, depth: 0, force: false) { _ in }
            }
        }

        guard let local = URL(string: "http://127.0.0.1:\(currentPort)/\(token)/\(encoded)") else { return nil }
        return Lease(token: token, url: local)
    }

    /// 注册源直接返回的内联 `#EXTM3U` 播放列表（不落盘、不写日志），返回与远程租约一致的本地入口。
    public func lease(inlinePlaylist: String, baseURL: URL?, headers: [String: String], sourceID: String? = nil, prewarm: Bool = true) -> Lease? {
        let text = inlinePlaylist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains("#EXTM3U") else { return nil }
        prepare()
        lock.lock()
        let currentPort = port
        lock.unlock()
        guard currentPort > 0 else { return nil }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let syntheticText = "https://inline.mom.local/\(token)/index.m3u8"
        guard let synthetic = URL(string: syntheticText), let encoded = Self.encode(syntheticText) else { return nil }
        var sessionHeaders = headers.filter { $0.key.lowercased() != "x-mom-hub-cookie-source" }
        if let sourceID, !sourceID.isEmpty {
            sessionHeaders["X-MOM-Hub-Cookie-Source"] = sourceID
        }
        let base = baseURL ?? synthetic
        lock.lock()
        sessions[token] = Session(remote: synthetic, headers: sessionHeaders, inlinePlaylist: text, inlineBase: base)
        if sessions.count > 96 {
            let overflow = sessions.keys.prefix(sessions.count - 64)
            for key in overflow { sessions.removeValue(forKey: key) }
        }
        lock.unlock()
        if prewarm {
            workerQueue.async { [weak self] in
                self?.warm(from: text, base: base, headers: sessionHeaders, token: token, depth: 0)
            }
        }
        guard let local = URL(string: "http://127.0.0.1:\(currentPort)/\(token)/\(encoded)") else { return nil }
        return Lease(token: token, url: local)
    }

    // MARK: 启动

    private func prepare() {
        lock.lock()
        if listener != nil, port > 0 {
            lock.unlock()
            return
        }
        if starting {
            lock.unlock()
            for _ in 0..<80 {
                Thread.sleep(forTimeInterval: 0.1)
                lock.lock()
                let ready = listener != nil && port > 0
                lock.unlock()
                if ready { return }
            }
            return
        }
        starting = true
        lock.unlock()

        startListener()

        lock.lock()
        starting = false
        lock.unlock()
    }

    private func startListener() {
        for loopbackOnly in [true, false] {
            if let (candidate, actual) = startAttempt(loopbackOnly: loopbackOnly) {
                lock.lock()
                listener = candidate
                port = actual
                lock.unlock()
                return
            }
        }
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
        let box = PortBox()
        candidate.stateUpdateHandler = { state in
            switch state {
            case .ready:
                box.port = candidate.port?.rawValue
                ready.signal()
            case .failed:
                box.failed = true
                ready.signal()
            case .cancelled:
                ready.signal()
            default:
                break
            }
        }
        candidate.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        candidate.start(queue: listenerQueue)
        _ = ready.wait(timeout: .now() + 3)
        if let actual = box.port, actual > 0, !box.failed {
            return (candidate, actual)
        }
        candidate.cancel()
        return nil
    }

    // MARK: 本地 HTTP 连接

    private func accept(_ connection: NWConnection) {
        connection.start(queue: listenerQueue)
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
        guard pieces.count == 2,
              let token = pieces.first.map(String.init),
              let encoded = pieces.last.map(String.init),
              let remoteText = Self.decode(encoded),
              let remote = URL(string: remoteText),
              let scheme = remote.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            respond(connection, status: 404, reason: "Not Found", headers: [:], body: Data(), headOnly: false)
            return
        }

        lock.lock()
        let session = sessions[token]
        lock.unlock()
        guard let session else {
            respond(connection, status: 410, reason: "Gone", headers: [:], body: Data(), headOnly: false)
            return
        }

        let range = request.headers["range"]
        let headOnly = request.method == "HEAD"
        if let inline = session.inlinePlaylist, remote.host?.lowercased() == "inline.mom.local" {
            let base = session.inlineBase ?? remote
            let rewritten = rewritePlaylist(inline, base: base, token: token)
            let data = Data(rewritten.utf8)
            respond(connection, status: 200, reason: "OK",
                    headers: ["Content-Type": "application/vnd.apple.mpegurl", "Accept-Ranges": "bytes", "Cache-Control": "no-store"],
                    body: data, headOnly: headOnly)
            return
        }
        let isKey = components.queryItems?.contains(where: { $0.name == "hub-kind" && $0.value == "key" }) ?? false
        if isKey {
            fetchRemote(url: remote, headers: session.headers, range: nil, timeout: 6, isPlaylist: false) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let outcome):
                    self.respond(connection, status: 200, reason: "OK",
                                 headers: ["Content-Type": "application/octet-stream", "Cache-Control": "no-store"],
                                 body: outcome.data, headOnly: headOnly)
                case .failure(let reason):
                    HubLog.write("Hub 密钥失败 token=\(token.prefix(8)) url=\(HubLog.safeURL(remote.absoluteString)) detail=\(reason)")
                    self.respond(connection, status: 502, reason: "Bad Gateway", headers: [:], body: Data(), headOnly: headOnly)
                }
            }
            return
        }
        if Self.isPlaylist(remote) {
            loadPlaylist(remote: remote, headers: session.headers, token: token, depth: 0, force: false) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let outcome):
                    self.respond(connection, status: outcome.status, reason: outcome.status == 206 ? "Partial Content" : "OK",
                                 headers: ["Content-Type": "application/vnd.apple.mpegurl", "Accept-Ranges": "bytes", "Cache-Control": "no-store"],
                                 body: outcome.data, headOnly: headOnly)
                case .failure(let reason):
                    HubLog.write("Hub 播放列表失败 token=\(token.prefix(8)) url=\(HubLog.safeURL(remote.absoluteString)) detail=\(reason)")
                    self.respond(connection, status: 502, reason: "Bad Gateway", headers: [:], body: Data(), headOnly: headOnly)
                }
            }
            return
        }

        // 若首个分片已被预取，直接本地切片返回，避免 AVPlayer 探测请求再等一次网络。
        if let cached = lookupSegment(remote) {
            respondSegment(connection, remote: remote, cached: cached, range: range, headOnly: headOnly)
            return
        }

        fetchMedia(remote: remote, headers: session.headers, range: range, token: token) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let outcome):
                let content = outcome.contentType.isEmpty ? Self.contentType(remote) : outcome.contentType
                var fields = ["Content-Type": content, "Accept-Ranges": "bytes", "Cache-Control": "no-store"]
                if outcome.status == 206, let contentRange = outcome.contentRange {
                    fields["Content-Range"] = contentRange
                }
                self.respond(connection, status: outcome.status, reason: outcome.status == 206 ? "Partial Content" : "OK",
                             headers: fields, body: outcome.data, headOnly: headOnly)
            case .failure(let reason):
                HubLog.write("Hub 分片失败 token=\(token.prefix(8)) url=\(HubLog.safeURL(remote.absoluteString)) range=\(range ?? "-") detail=\(reason)")
                self.respond(connection, status: 502, reason: "Bad Gateway", headers: [:], body: Data(), headOnly: headOnly)
            }
        }
    }

    private func respondSegment(_ connection: NWConnection, remote: URL, cached: CachedMedia, range: String?, headOnly: Bool) {
        let total = cached.data.count
        var body = cached.data
        var status = 200
        var fields = ["Content-Type": cached.contentType, "Accept-Ranges": "bytes", "Cache-Control": "no-store"]
        if let range, let bounds = Self.parseRange(range, total: total) {
            let start = bounds.lowerBound
            let end = bounds.upperBound
            body = cached.data.subdata(in: start..<(end + 1))
            status = 206
            fields["Content-Range"] = "bytes \(start)-\(end)/\(total)"
        }
        respond(connection, status: status, reason: status == 206 ? "Partial Content" : "OK", headers: fields, body: body, headOnly: headOnly)
    }

    // MARK: 播放列表

    private func loadPlaylist(
        remote: URL,
        headers: [String: String],
        token: String,
        depth: Int,
        force: Bool,
        completion: @escaping (FetchResult) -> Void
    ) {
        let key = token + "|" + remote.absoluteString
        if remote.isFileURL {
            guard let data = try? Data(contentsOf: remote),
                  let text = String(data: data, encoding: .utf8) else {
                completion(.failure("本地播放列表读取失败"))
                return
            }
            let rewritten = self.rewritePlaylist(text, base: remote, token: token)
            let output = Data(rewritten.utf8)
            completion(.success(FetchOutcome(data: output, contentType: "application/vnd.apple.mpegurl", status: 200, totalLength: output.count, contentRange: nil)))
            self.warm(from: text, base: remote, headers: headers, token: token, depth: depth)
            return
        }
        lock.lock()
        if !force, let cached = playlistCache[key], cached.expires > Date() {
            lock.unlock()
            completion(.success(FetchOutcome(data: cached.data, contentType: "application/vnd.apple.mpegurl", status: 200, totalLength: cached.data.count, contentRange: nil)))
            return
        }
        if !force, playlistInflight[key] != nil {
            playlistInflight[key]?.append(completion)
            lock.unlock()
            return
        }
        playlistInflight[key] = [completion]
        lock.unlock()

        fetchRemote(url: remote, headers: headers, range: nil, timeout: 5.5, isPlaylist: true) { [weak self] result in
            guard let self else { return }
            var finalResult = result
            switch result {
            case .success(let outcome):
                guard (200...299).contains(outcome.status) else {
                    finalResult = .failure("HTTP \(outcome.status)")
                    break
                }
                if let text = String(data: outcome.data, encoding: .utf8) {
                    let rewritten = self.rewritePlaylist(text, base: remote, token: token)
                    let data = Data(rewritten.utf8)
                    let cached = CachedMedia(data: data, contentType: "application/vnd.apple.mpegurl", status: 200, expires: Date().addingTimeInterval(45))
                    self.lock.lock()
                    self.playlistCache[key] = cached
                    if self.playlistCache.count > 32 {
                        let oldest = self.playlistCache.keys.prefix(self.playlistCache.count - 24)
                        for old in oldest { self.playlistCache.removeValue(forKey: old) }
                    }
                    self.lock.unlock()
                    finalResult = .success(FetchOutcome(data: data, contentType: "application/vnd.apple.mpegurl", status: 200, totalLength: data.count, contentRange: nil))
                    self.warm(from: text, base: remote, headers: headers, token: token, depth: depth)
                } else {
                    finalResult = .failure("播放列表编码无效")
                }
            case .failure:
                break
            }
            self.lock.lock()
            let callbacks = self.playlistInflight.removeValue(forKey: key) ?? []
            self.lock.unlock()
            for callback in callbacks { callback(finalResult) }
        }
    }

    /// 预取首条播放列表中的前两个媒体地址；若是 master playlist 则先预取首个子播放列表。
    private func warm(from rawPlaylist: String, base: URL, headers: [String: String], token: String, depth: Int) {
        var candidates: [URL] = []
        for line in rawPlaylist.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            if let url = URL(string: trimmed, relativeTo: base)?.absoluteURL { candidates.append(url) }
            if candidates.count >= 2 { break }
        }
        guard !candidates.isEmpty else { return }
        let first = candidates[0]
        if Self.isPlaylist(first), depth < 1 {
            workerQueue.async { [weak self] in
                self?.loadPlaylist(remote: first, headers: headers, token: token, depth: depth + 1, force: false) { _ in }
            }
            return
        }
        workerQueue.async { [weak self] in
            guard let self else { return }
            if let host = first.host { _ = HubDoH.resolveSync(host, timeout: 1.8) }
            for url in candidates.prefix(2) {
                if Self.isPlaylist(url) { continue }
                self.prefetchSegment(url: url, headers: headers) { _ in }
            }
        }
    }

    // MARK: 分片

    private func lookupSegment(_ remote: URL) -> CachedMedia? {
        let key = remote.absoluteString
        lock.lock()
        defer { lock.unlock() }
        guard let cached = segmentCache[key] else { return nil }
        if cached.expires < Date() {
            segmentCache.removeValue(forKey: key)
            return nil
        }
        return cached
    }

    private func storeSegment(_ remote: URL, outcome: FetchOutcome) {
        guard outcome.status == 200, !outcome.data.isEmpty, outcome.data.count <= 24 * 1024 * 1024 else { return }
        let key = remote.absoluteString
        let cached = CachedMedia(data: outcome.data, contentType: outcome.contentType, status: outcome.status, expires: Date().addingTimeInterval(180))
        lock.lock()
        segmentCache[key] = cached
        segmentOrder.removeAll { $0 == key }
        segmentOrder.append(key)
        var totalBytes = segmentCache.values.reduce(0) { $0 + $1.data.count }
        while (segmentOrder.count > 24 || totalBytes > 80 * 1024 * 1024), !segmentOrder.isEmpty {
            let oldest = segmentOrder.removeFirst()
            if let removed = segmentCache.removeValue(forKey: oldest) { totalBytes -= removed.data.count }
        }
        lock.unlock()
    }

    private func prefetchSegment(url: URL, headers: [String: String], completion: @escaping (FetchResult) -> Void) {
        if lookupSegment(url) != nil {
            completion(.success(FetchOutcome(data: Data(), contentType: Self.contentType(url), status: 200, totalLength: 0, contentRange: nil)))
            return
        }
        let key = "seg|" + url.absoluteString
        lock.lock()
        if segmentInflight[key] != nil {
            segmentInflight[key]?.append(completion)
            lock.unlock()
            return
        }
        segmentInflight[key] = [completion]
        lock.unlock()

        fetchRemote(url: url, headers: headers, range: nil, timeout: 8, isPlaylist: false) { [weak self] result in
            guard let self else { return }
            if case .success(let outcome) = result {
                self.storeSegment(url, outcome: outcome)
            }
            self.lock.lock()
            let callbacks = self.segmentInflight.removeValue(forKey: key) ?? []
            self.lock.unlock()
            for callback in callbacks { callback(result) }
        }
    }

    private func fetchMedia(remote: URL, headers: [String: String], range: String?, token: String, completion: @escaping (FetchResult) -> Void) {
        if range == nil, let cached = lookupSegment(remote) {
            completion(.success(FetchOutcome(data: cached.data, contentType: cached.contentType, status: 200, totalLength: cached.data.count, contentRange: nil)))
            return
        }
        if range == nil {
            prefetchSegment(url: remote, headers: headers, completion: completion)
            return
        }
        fetchRemote(url: remote, headers: headers, range: range, timeout: 9, isPlaylist: false) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(var outcome):
                // 上游忽略 Range 返回 200 时，本地切出请求区间，保持 206 语义。
                if outcome.status == 200, let range, let bounds = Self.parseRange(range, total: outcome.data.count) {
                    let full = outcome.data
                    let slice = full.subdata(in: bounds.lowerBound..<(bounds.upperBound + 1))
                    let contentRange = "bytes \(bounds.lowerBound)-\(bounds.upperBound)/\(full.count)"
                    // 只有完整分片适合缓存回放；这里仍缓存全量，后续 AVPlayer 请求可直接走本地。
                    self.storeSegment(remote, outcome: outcome)
                    outcome = FetchOutcome(data: slice, contentType: outcome.contentType, status: 206, totalLength: full.count, contentRange: contentRange)
                }
                completion(.success(outcome))
            case .failure:
                completion(result)
            }
        }
    }

    // MARK: 远端请求

    private func fetchRemote(
        url: URL,
        headers: [String: String],
        range: String?,
        timeout: TimeInterval,
        isPlaylist: Bool,
        completion: @escaping (FetchResult) -> Void
    ) {
        fetchRemoteOnce(url: url, headers: headers, range: range, timeout: timeout, isPlaylist: isPlaylist) { [weak self] first in
            switch first {
            case .success:
                completion(first)
            case .failure(let detail):
                guard let self else { completion(first); return }
                self.workerQueue.asyncAfter(deadline: .now() + 0.3) {
                    self.fetchRemoteOnce(url: url, headers: headers, range: range, timeout: timeout, isPlaylist: isPlaylist) { second in
                        switch second {
                        case .success:
                            completion(second)
                        case .failure(let secondDetail):
                            completion(.failure("\(detail) / 重试=\(secondDetail)"))
                        }
                    }
                }
            }
        }
    }

    private func fetchRemoteOnce(
        url: URL,
        headers: [String: String],
        range: String?,
        timeout: TimeInterval,
        isPlaylist: Bool,
        completion: @escaping (FetchResult) -> Void
    ) {
        let effectiveHeaders = cookieHeaders(headers, for: url)
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" {
            var plainHeaders = Self.sanitizedHeaders(effectiveHeaders)
            if isPlaylist { plainHeaders["Cache-Control"] = "no-cache" }
            HubPlainHTTP.get(url: url, headers: plainHeaders, range: range, expect: .any) { [weak self] response, error in
                if let response, (200...299).contains(response.status), !response.body.isEmpty {
                    let data = response.body
                    completion(.success(FetchOutcome(
                        data: data,
                        contentType: response.contentType,
                        status: response.status,
                        totalLength: data.count,
                        contentRange: nil
                    )))
                    return
                }
                let detail = error ?? (response.map { "HTTP \($0.status)" } ?? "empty")
                self?.urlSessionFetch(url: url, headers: effectiveHeaders, range: range, timeout: timeout) { fallback in
                    switch fallback {
                    case .success:
                        completion(fallback)
                    case .failure(let second):
                        completion(.failure("明文=\(detail) 系统=\(second)"))
                    }
                }
            }
            return
        }

        guard scheme == "https" else {
            completion(.failure("协议不支持"))
            return
        }
        HubPinnedTLS.get(url: url, headers: effectiveHeaders, range: range, timeout: timeout) { [weak self] response in
            if let response, (200...299).contains(response.status), !response.body.isEmpty {
                let type = response.headers["content-type"] ?? Self.contentType(url)
                let total: Int
                if let contentRange = response.headers["content-range"], let slash = contentRange.lastIndex(of: "/"), let parsed = Int(contentRange[contentRange.index(after: slash)...]) {
                    total = parsed
                } else {
                    total = response.body.count
                }
                completion(.success(FetchOutcome(
                    data: response.body,
                    contentType: type,
                    status: response.status,
                    totalLength: total,
                    contentRange: response.headers["content-range"]
                )))
                return
            }
            let first = response.map { "HTTP \($0.status)" } ?? "固定IP TLS 失败"
            self?.urlSessionFetch(url: url, headers: effectiveHeaders, range: range, timeout: timeout) { fallback in
                switch fallback {
                case .success:
                    completion(fallback)
                case .failure(let second):
                    completion(.failure("TLS=\(first) 系统=\(second)"))
                }
            }
        }
    }

    private func urlSessionFetch(url: URL, headers: [String: String], range: String?, timeout: TimeInterval, completion: @escaping (FetchResult) -> Void) {
        var request = URLRequest(url: url)
        request.timeoutInterval = max(2, timeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (field, value) in Self.sanitizedHeaders(headers) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let range, !range.isEmpty { request.setValue(range, forHTTPHeaderField: "Range") }
        let task = urlSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  let raw = data,
                  [200, 206].contains(http.statusCode),
                  !raw.isEmpty else {
                completion(.failure(error?.localizedDescription ?? "系统请求失败"))
                return
            }
            let type = http.value(forHTTPHeaderField: "Content-Type") ?? Self.contentType(url)
            var total = raw.count
            let contentRange = http.value(forHTTPHeaderField: "Content-Range")
            if let contentRange, let slash = contentRange.lastIndex(of: "/"), let parsed = Int(contentRange[contentRange.index(after: slash)...]) {
                total = parsed
            }
            let outcome = FetchOutcome(data: raw, contentType: type, status: http.statusCode, totalLength: total, contentRange: contentRange)
            if http.statusCode == 200, !Self.isPlaylist(url) { self.storeSegment(url, outcome: outcome) }
            completion(.success(outcome))
        }
        task.resume()
    }

    /// 在真正发请求前按目标 URL 注入该源授权域名的 Cookie；不把 Cookie 泄漏给其它域。
    private func cookieHeaders(_ headers: [String: String], for url: URL) -> [String: String] {
        var out: [String: String] = [:]
        var sourceID = ""
        var explicit = ""
        for (key, value) in headers {
            let lower = key.lowercased()
            if lower == "x-mom-hub-cookie-source" {
                sourceID = value
                continue
            }
            if lower == "cookie" {
                explicit = value
                continue
            }
            out[key] = value
        }
        if !sourceID.isEmpty {
            let cookie = HubCookieJar.shared.cookieHeader(sourceID: sourceID, url: url, explicit: explicit)
            if !cookie.isEmpty { out["Cookie"] = cookie }
        } else if !explicit.isEmpty {
            out["Cookie"] = explicit
        }
        return out
    }

    private static func sanitizedHeaders(_ headers: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in headers {
            let lower = key.lowercased()
            if ["content-length", "connection", "accept-encoding", "host", "range"].contains(lower) { continue }
            out[key] = value
        }
        if out.keys.first(where: { $0.lowercased() == "user-agent" }) == nil {
            out["User-Agent"] = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
        }
        if out.keys.first(where: { $0.lowercased() == "accept" }) == nil {
            out["Accept"] = "*/*"
        }
        return out
    }

    // MARK: 播放列表改写

    private func rewritePlaylist(_ text: String, base: URL, token: String) -> String {
        var output: [String] = []
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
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
        let isKey = line.hasPrefix("#EXT-X-KEY:") || line.hasPrefix("#EXT-X-SESSION-KEY:")
        var result = line
        for match in matches.reversed() {
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: line) else { continue }
            let raw = String(line[range])
            guard let absolute = URL(string: raw, relativeTo: base)?.absoluteURL,
                  let proxy = proxyURL(for: absolute, token: token, kind: isKey ? "key" : nil),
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

    private func proxyURL(for remote: URL, token: String, kind: String? = nil) -> URL? {
        lock.lock()
        let currentPort = port
        lock.unlock()
        guard currentPort > 0,
              let encoded = Self.encode(remote.absoluteString) else { return nil }
        let suffix = kind.map { "?hub-kind=\($0)" } ?? ""
        return URL(string: "http://127.0.0.1:\(currentPort)/\(token)/\(encoded)\(suffix)")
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

    private static func second(from url: URL) -> String { url.absoluteString }

    private static func parseRange(_ header: String, total: Int) -> ClosedRange<Int>? {
        guard total > 0 else { return nil }
        let value = header.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard value.hasPrefix("bytes=") else { return nil }
        let spec = String(value.dropFirst(6)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty, let suffix = Int(parts[1]), suffix > 0 {
            let start = max(0, total - suffix)
            return start...(total - 1)
        }
        guard let start = Int(parts[0]), start >= 0, start < total else { return nil }
        let end = parts[1].isEmpty ? total - 1 : min(total - 1, Int(parts[1]) ?? total - 1)
        guard end >= start else { return nil }
        return start...end
    }

    private static func isPlaylist(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "m3u8" || ext == "m3u"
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
