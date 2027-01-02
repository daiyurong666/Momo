import Foundation
#if canImport(Network)
import Network
#endif
import MOMDesign

/// 115 CDN 专用原始 HTTPS/1.1 回源客户端。
///
/// 背景：iOS 27 的 URLSession 即使设置 `httpShouldHandleCookies = false` 与
/// `httpCookieStorage = nil`，仍可能在发往 115 CDN 的请求中剥离手动 `Cookie` 头，
/// CDN 直接返回 403 `{"message":"no cookie"}`。这里不再经过 URLSession，
/// 用 Network.framework 建立 TLS(http/1.1) 连接并自己拼接请求报文，
/// 保证 `Cookie` / `Referer` / `User-Agent` 与 downurl 当次响应 Cookie 逐字节发出。
///
/// 115 直链媒体统一交给 `Peach115DirectBlockEngine` 做 4MB 分块 Range 回源：
/// 全局最多 2 条上游短连接，彻底避开 115 的并发上限 403 `pmt`，并支持拖动插队与首尾块预热。
/// HLS 清单/分片与其它小请求仍走单条 Worker 直连。
public final class Peach115RawMediaClient: @unchecked Sendable {
    public static let shared = Peach115RawMediaClient()

    public struct Head: Sendable {
        public let status: Int
        /// 键统一转小写。
        public let headers: [String: String]
        /// 非 2xx 时的响应正文片段（最多 2048 字节），用于诊断 403 原因。
        public let errorBody: String?
        public let url: URL

        public func value(_ name: String) -> String? {
            headers[name.lowercased()]
        }
    }

    public final class Task: @unchecked Sendable {
        public let id = UUID()
        private let cancelClosure: () -> Void
        private let lock = NSLock()
        private var cancelled = false

        init(cancel: @escaping () -> Void) {
            self.cancelClosure = cancel
        }

        public func cancel() {
            lock.lock()
            if cancelled {
                lock.unlock()
                return
            }
            cancelled = true
            lock.unlock()
            cancelClosure()
        }
    }

    private let engine: Peach115DirectBlockEngine

    private init() {
        let blockLimit = Peach115DirectBlockEngine.defaultBlockSize + 256 * 1024
        self.engine = Peach115DirectBlockEngine(
            fetcher: { remote, headers, range, queue, completion in
                Peach115RawMediaClient.fetchBlockWithWorker(
                    remote: remote,
                    headers: headers,
                    range: range,
                    queue: queue,
                    maxBytes: blockLimit,
                    completion: completion
                )
            },
            log: { message in
                MOMRuntimeLog.log(message)
            }
        )
    }

    /// 流式回源：收到 200/206 响应头后立即回调 `onHead`，随后逐块回调 `onData`。
    /// 所有回调都在传入的 `queue` 上执行。
    public func stream(
        remote: URL,
        headers: [String: String],
        range: String?,
        queue: DispatchQueue,
        onHead: @escaping (Head) -> Void,
        onData: @escaping (Data) -> Void,
        onComplete: @escaping (Error?) -> Void
    ) -> Task {
        if Self.isDirect115Media(remote) {
            let cancel = engine.stream(
                remote: remote,
                headers: headers,
                range: range,
                queue: queue,
                onHead: { status, responseHeaders in
                    onHead(Head(status: status, headers: responseHeaders, errorBody: nil, url: remote))
                },
                onData: onData,
                onComplete: onComplete
            )
            return Task(cancel: cancel)
        }
        let worker = Worker(
            remote: remote,
            headers: headers,
            range: range,
            queue: queue,
            onHead: onHead,
            onData: onData,
            onComplete: onComplete
        )
        let task = Task(cancel: { worker.cancel() })
        worker.start()
        return task
    }

    /// 缓冲回源：整段读完后一次回调。仅用于 HEAD/小清单/HLS 分片等场景。
    public func fetch(
        remote: URL,
        headers: [String: String],
        range: String?,
        queue: DispatchQueue,
        completion: @escaping (Head?, Data?, Error?) -> Void
    ) -> Task {
        var collected = Data()
        var head: Head?
        return stream(
            remote: remote,
            headers: headers,
            range: range,
            queue: queue,
            onHead: { head = $0 },
            onData: { collected.append($0) },
            onComplete: { error in completion(head, collected, error) }
        )
    }

    /// 详情页拿到 115 直链后调用：预热首块与尾块（mp4 moov），进入播放器前就绪。
    public func prewarmDirect(remote: URL, headers: [String: String]) {
        guard Self.isDirect115Media(remote) else { return }
        engine.prewarm(remote: remote, headers: headers)
    }

    // MARK: - 直链判定

    public static func is115Host(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased()
        return host == "115.com" || host.hasSuffix(".115.com")
            || host == "115cdn.com" || host.hasSuffix(".115cdn.com")
            || host == "115cdn.net" || host.hasSuffix(".115cdn.net")
    }

    public static func isDirect115Media(_ url: URL) -> Bool {
        guard let host = url.host, is115Host(host) else { return false }
        let path = url.path.lowercased()
        if path.contains("/api/video/") || path.contains("/transcode/") { return false }
        let ext = url.pathExtension.lowercased()
        if ["m3u8", "m3u", "ts", "m4s", "key", "mpd", "json"].contains(ext) { return false }
        if host.lowercased().hasSuffix("115cdn.net") || host.lowercased().hasSuffix("115cdn.com") {
            return true
        }
        // 115.com 主站只接管明确的视频文件直链，避免误拦列表/播放接口。
        return ["mp4", "mkv", "mov", "m4v", "avi", "wmv", "flv", "webm", "rmvb", "mpg", "mpeg", "m2ts"].contains(ext)
    }

    // MARK: - 分块 Worker 适配

    private static func fetchBlockWithWorker(
        remote: URL,
        headers: [String: String],
        range: String,
        queue: DispatchQueue,
        maxBytes: Int,
        completion: @escaping (Peach115DirectBlockHead?, Data?, Error?) -> Void
    ) -> () -> Void {
        var collected = Data()
        var head: Head?
        let worker = Worker(
            remote: remote,
            headers: headers,
            range: range,
            queue: queue,
            maxBodyBytes: maxBytes,
            onHead: { head = $0 },
            onData: { collected.append($0) },
            onComplete: { error in
                let blockHead = head.map {
                    Peach115DirectBlockHead(status: $0.status, headers: $0.headers, errorBody: $0.errorBody)
                }
                completion(blockHead, collected, error)
            }
        )
        worker.start()
        return { worker.cancel() }
    }

    // MARK: - Worker

    final class Worker: @unchecked Sendable {
        private let remote: URL
        private let headers: [String: String]
        private let range: String?
        private let queue: DispatchQueue
        private let maxBodyBytes: Int?
        private var onHead: ((Head) -> Void)?
        private var onData: ((Data) -> Void)?
        private var onComplete: ((Error?) -> Void)?

        private var connection: NWConnection?
        private var currentURL: URL
        private var redirects = 0
        private var transientRetries = 0
        private var headBuffer = Data()
        private var gotHead = false
        private var headNotified = false
        private var isErrorStatus = false
        private var errorStatus = 0
        private var errorHeaders: [String: String] = [:]
        private var errorBody = Data()
        private var chunkedDecoder: ChunkedDecoder?
        private var bodyBytes = 0
        private var finished = false
        private var cancelled = false
        /// 自持引用：fetch/stream 返回的 Task 即使被外部丢弃，也必须让 Worker 活到请求完成。
        private var selfRetain: Worker?

        init(
            remote: URL,
            headers: [String: String],
            range: String?,
            queue: DispatchQueue,
            maxBodyBytes: Int? = nil,
            onHead: @escaping (Head) -> Void,
            onData: @escaping (Data) -> Void,
            onComplete: @escaping (Error?) -> Void
        ) {
            self.remote = remote
            self.currentURL = remote
            self.headers = headers
            self.range = range
            self.queue = queue
            self.maxBodyBytes = maxBodyBytes
            self.onHead = onHead
            self.onData = onData
            self.onComplete = onComplete
        }

        func start() {
            selfRetain = self
            queue.async { [weak self] in
                guard let self else { return }
                Peach115RawMediaClientLog.log(remote: self.remote, headers: self.headers, range: self.range)
                self.open(self.currentURL)
                self.queue.asyncAfter(deadline: .now() + 45) { [weak self] in
                    // 只约束「拿到响应头」的阶段；流式播放本身可远超 45 秒，不能中途掐断。
                    guard let self, !self.finished, !self.headNotified else { return }
                    self.finish(Peach115RawError("115 CDN 回源响应头超时（45 秒）"))
                }
            }
        }

        func cancel() {
            queue.async {
                guard !self.finished else { return }
                self.cancelled = true
                self.finished = true
                self.connection?.cancel()
                self.connection = nil
                // 断开回调持有链，避免网关 StreamRelay ↔ Worker 互相强引用。
                self.onHead = nil
                self.onData = nil
                self.onComplete = nil
                self.selfRetain = nil
            }
        }

        private func open(_ url: URL) {
            guard !finished, !cancelled else { return }
            guard let host = url.host, !host.isEmpty else {
                finish(Peach115RawError("115 CDN 地址缺少主机名"))
                return
            }
            let isHTTPS = url.scheme?.lowercased() == "https"
            let port = url.port ?? (isHTTPS ? 443 : 80)
            guard let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
                finish(Peach115RawError("115 CDN 端口无效"))
                return
            }
            let parameters: NWParameters
            if isHTTPS {
                let tls = NWProtocolTLS.Options()
                let security = tls.securityProtocolOptions
                sec_protocol_options_set_tls_server_name(security, host)
                sec_protocol_options_set_peer_authentication_required(security, true)
                sec_protocol_options_add_tls_application_protocol(security, "http/1.1")
                parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            } else {
                parameters = NWParameters.tcp
            }
            let conn = NWConnection(host: NWEndpoint.Host(host), port: endpointPort, using: parameters)
            connection = conn
            conn.stateUpdateHandler = { [weak self, weak conn] state in
                guard let self, let conn, self.connection === conn, !self.finished else { return }
                switch state {
                case .ready:
                    self.sendRequest(on: conn, url: url)
                case .failed(let error):
                    self.finish(error)
                case .waiting(let error):
                    self.finish(error)
                case .cancelled:
                    if !self.finished { self.finish(Peach115RawError("115 CDN 连接已取消")) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }

        private func sendRequest(on conn: NWConnection, url: URL) {
            guard !finished, connection === conn else { return }
            let payload = Self.buildRequest(url: url, method: "GET", headers: headers, range: range)
            conn.send(content: payload, completion: .contentProcessed { [weak self, weak conn] error in
                guard let self, let conn, self.connection === conn, !self.finished else { return }
                if let error {
                    self.finish(error)
                    return
                }
                self.receive(on: conn)
            })
        }

        private func receive(on conn: NWConnection) {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak conn] data, _, isComplete, error in
                guard let self, let conn, self.connection === conn, !self.finished else { return }
                if let data, !data.isEmpty {
                    self.consume(data)
                }
                if self.finished { return }
                if let error {
                    self.finish(error)
                    return
                }
                if isComplete {
                    self.handleEOF()
                    return
                }
                self.receive(on: conn)
            }
        }

        private func consume(_ data: Data) {
            if !gotHead {
                headBuffer.append(data)
                guard let split = headBuffer.range(of: Data("\r\n\r\n".utf8)) else {
                    if headBuffer.count > 128 * 1024 {
                        finish(Peach115RawError("115 CDN 响应头过大"))
                    }
                    return
                }
                let headLength = headBuffer.distance(from: headBuffer.startIndex, to: split.lowerBound)
                let tailOffset = headBuffer.distance(from: headBuffer.startIndex, to: split.upperBound)
                let headData = Data(headBuffer.prefix(headLength))
                let remainder = Data(headBuffer.dropFirst(tailOffset))
                headBuffer = Data()
                guard let parsed = Self.parseHead(headData) else {
                    finish(Peach115RawError("115 CDN 响应头无法解析"))
                    return
                }
                let status = parsed.status
                let responseHeaders = parsed.headers
                MOMRuntimeLog.log("[115原始回源] 响应 host=\(currentURL.host ?? "-") status=\(status) contentLength=\(responseHeaders["content-length"] ?? "-") contentType=\(responseHeaders["content-type"] ?? "-")")

                // 跨主机重定向：重建请求，保留 Cookie / Referer / UA / Range。
                if [301, 302, 303, 307, 308].contains(status),
                   let location = responseHeaders["location"], !location.isEmpty,
                   redirects < 4,
                   let next = URL(string: location, relativeTo: currentURL)?.absoluteURL {
                    redirects += 1
                    MOMRuntimeLog.log("[115原始回源] 重定向 \(status) from=\(currentURL.host ?? "-") to=\(next.host ?? "-")")
                    let old = connection
                    connection = nil
                    old?.cancel()
                    currentURL = next
                    headBuffer.removeAll(keepingCapacity: false)
                    open(next)
                    return
                }

                // CDN 偶发 503/429 等瞬时状态：在收到响应头前自动重连重试，避免 AVPlayer 直接报错。
                if [408, 429, 500, 502, 503, 504].contains(status), transientRetries < 2 {
                    transientRetries += 1
                    MOMRuntimeLog.log("[115原始回源] 瞬时状态重试 host=\(currentURL.host ?? "-") status=\(status) attempt=\(transientRetries)")
                    let old = connection
                    connection = nil
                    old?.cancel()
                    headBuffer.removeAll(keepingCapacity: false)
                    let target = currentURL
                    queue.asyncAfter(deadline: .now() + 0.4 * Double(transientRetries)) { [weak self] in
                        guard let self, !self.finished, !self.cancelled else { return }
                        self.open(target)
                    }
                    return
                }

                gotHead = true
                if status == 200 || status == 206 {
                    if responseHeaders["transfer-encoding"]?.lowercased().contains("chunked") == true {
                        chunkedDecoder = ChunkedDecoder()
                    }
                    headNotified = true
                    onHead?(Head(status: status, headers: responseHeaders, errorBody: nil, url: currentURL))
                    if !remainder.isEmpty { emitBody(remainder) }
                } else {
                    isErrorStatus = true
                    errorStatus = status
                    errorHeaders = responseHeaders
                    errorBody.append(remainder.prefix(2048))
                }
                return
            }

            if isErrorStatus {
                if errorBody.count < 2048 {
                    errorBody.append(data.prefix(2048 - errorBody.count))
                }
                return
            }
            emitBody(data)
        }

        private func emitBody(_ data: Data) {
            guard !data.isEmpty, !finished else { return }
            if let decoder = chunkedDecoder {
                decoder.feed(data) { [weak self] decoded in
                    guard let self, !decoded.isEmpty, !self.finished else { return }
                    self.emitChunk(decoded)
                }
            } else {
                emitChunk(data)
            }
        }

        private func emitChunk(_ chunk: Data) {
            guard !chunk.isEmpty, !finished else { return }
            if let maxBodyBytes {
                bodyBytes += chunk.count
                if bodyBytes > maxBodyBytes {
                    finish(Peach115RawError("115 CDN 响应体超出分块上限（\(maxBodyBytes) 字节）"))
                    return
                }
            }
            onData?(chunk)
        }

        private func handleEOF() {
            if !gotHead {
                if isErrorStatus {
                    notifyErrorHead()
                    finish(nil)
                } else {
                    finish(Peach115RawError("115 CDN 连接提前关闭，未收到响应头"))
                }
                return
            }
            if isErrorStatus && !headNotified {
                notifyErrorHead()
            }
            finish(nil)
        }

        private func notifyErrorHead() {
            guard !headNotified else { return }
            headNotified = true
            let text = String(data: errorBody, encoding: .utf8) ?? String(decoding: errorBody, as: UTF8.self)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            onHead?(Head(status: errorStatus, headers: errorHeaders, errorBody: trimmed, url: currentURL))
        }

        private func finish(_ error: Error?) {
            guard !finished else { return }
            finished = true
            let conn = connection
            connection = nil
            conn?.cancel()
            let completion = onComplete
            onHead = nil
            onData = nil
            onComplete = nil
            if cancelled {
                selfRetain = nil
                return
            }
            completion?(error)
            selfRetain = nil
        }

        private static func parseHead(_ data: Data) -> (status: Int, headers: [String: String])? {
            let text = String(data: data, encoding: .isoLatin1)
            guard let text else { return nil }
            let lines = text.components(separatedBy: "\r\n")
            guard let first = lines.first else { return nil }
            let parts = first.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, let status = Int(parts[1]) else { return nil }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { headers[name] = value }
            }
            return (status, headers)
        }

        private static func buildRequest(url: URL, method: String, headers: [String: String], range: String?) -> Data {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            var target = components?.percentEncodedPath ?? "/"
            if target.isEmpty { target = "/" }
            if let query = components?.percentEncodedQuery, !query.isEmpty {
                target += "?" + query
            }
            let host = url.host ?? ""
            let isHTTPS = url.scheme?.lowercased() == "https"
            let port = url.port ?? (isHTTPS ? 443 : 80)
            let hostHeader = (isHTTPS && port == 443) || (!isHTTPS && port == 80) ? host : "\(host):\(port)"

            func clean(_ value: String) -> String {
                value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            }
            var fields: [(String, String)] = []
            var seen = Set<String>()
            func add(_ name: String, _ value: String) {
                let lower = name.lowercased()
                guard !value.isEmpty, !seen.contains(lower) else { return }
                seen.insert(lower)
                fields.append((name, clean(value)))
            }
            add("Host", hostHeader)
            // 115 CDN 防盗链核心三项：UA / Referer / Cookie 必须显式存在。
            add("User-Agent", headers.first { $0.key.lowercased() == "user-agent" }?.value ?? "Mozilla/5.0 115Browser/27.0.5.7")
            add("Referer", headers.first { $0.key.lowercased() == "referer" }?.value ?? "https://115.com/")
            add("Cookie", headers.first { $0.key.lowercased() == "cookie" }?.value ?? "")
            add("Accept", headers.first { $0.key.lowercased() == "accept" }?.value ?? "*/*")
            add("Accept-Encoding", "identity")
            if let range, !range.isEmpty { add("Range", range) }
            add("Connection", "close")
            for (key, value) in headers where !seen.contains(key.lowercased()) {
                add(key, value)
            }
            var text = "\(method) \(target) HTTP/1.1\r\n"
            for (name, value) in fields {
                text += "\(name): \(value)\r\n"
            }
            text += "\r\n"
            return Data(text.utf8)
        }
    }
}

public struct Peach115RawError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

private enum Peach115RawMediaClientLog {
    static func log(remote: URL, headers: [String: String], range: String?) {
        let cookie = headers.first { $0.key.lowercased() == "cookie" }?.value ?? ""
        let pairs = cookie.split(separator: ";").filter { $0.contains("=") }.count
        let names = headers.keys.sorted()
        MOMRuntimeLog.log("[115原始回源] 请求 host=\(remote.host ?? "-") cookieLen=\(cookie.count) cookiePairs=\(pairs) headers=\(names) range=\(range ?? "-")")
    }
}

/// HTTP/1.1 Transfer-Encoding: chunked 增量解码器。
private final class ChunkedDecoder {
    private var buffer = Data()
    private var remaining = 0
    private var needCRLF = false
    private var finished = false

    func feed(_ data: Data, emit: (Data) -> Void) {
        guard !finished else { return }
        buffer.append(data)
        let crlf = Data([13, 10])
        while !finished {
            if needCRLF {
                guard buffer.count >= 2 else { return }
                buffer = Data(buffer.dropFirst(2))
                needCRLF = false
                continue
            }
            if remaining > 0 {
                guard !buffer.isEmpty else { return }
                let take = min(remaining, buffer.count)
                let chunk = Data(buffer.prefix(take))
                buffer = Data(buffer.dropFirst(take))
                remaining -= take
                if !chunk.isEmpty { emit(chunk) }
                if remaining == 0 { needCRLF = true }
                continue
            }
            guard let lineEnd = buffer.range(of: crlf) else { return }
            let lineLength = buffer.distance(from: buffer.startIndex, to: lineEnd.lowerBound)
            let removeCount = buffer.distance(from: buffer.startIndex, to: lineEnd.upperBound)
            let lineData = Data(buffer.prefix(lineLength))
            buffer = Data(buffer.dropFirst(removeCount))
            let line = String(data: lineData, encoding: .ascii) ?? ""
            let sizeText = line.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let size = Int(sizeText, radix: 16) else {
                finished = true
                return
            }
            if size == 0 {
                finished = true
                return
            }
            remaining = size
        }
    }
}
