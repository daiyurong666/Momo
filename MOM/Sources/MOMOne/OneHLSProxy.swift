import Foundation
import CommonCrypto
import Network

// MARK: - 运行日志
/// MOMOne 不依赖 App target，但和 Diagnostics 写同一个 Documents/MOM/Logs/app.log，
/// 这样用户从「设置 → 崩溃与日志」导出的就是同一份文件。
enum OneRuntimeLog {
    private static let lock = NSLock()

    static func write(_ message: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] [One] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let folder = documents
            .appendingPathComponent("MOM", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("app.log")

        lock.lock()
        defer { lock.unlock() }
        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - HLS 解密
enum OneHLSDecryptor {
    /// 上游二进制里的 HLS 默认密钥，AES-128-ECB。
    static let builtinKeyText = "saIZXc4yMvq0Iz56"

    static func key(from override: String?) -> Data {
        let value = (override ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty {
            if value.count == 32,
               value.unicodeScalars.allSatisfy({
                   CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0)
               }),
               let data = hexData(value), data.count == 16 {
                return data
            }
            let utf8 = Data(value.utf8)
            if utf8.count == 16 { return utf8 }
        }
        return Data(builtinKeyText.utf8)
    }

    static func plainOrDecrypted(_ data: Data, key: Data, isManifest: Bool) throws -> Data {
        // 个别线路的清单/分片没有套 AES，直接以 ftyp/moof/#EXTM3U 开头；
        // 先识别明文，避免把本来能播的流二次解密成乱码。
        if isManifest,
           let text = String(data: data, encoding: .utf8),
           text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") {
            return data
        }
        if !isManifest, data.count >= 8 {
            let head = data.prefix(8)
            if head.starts(with: Data("ftyp".utf8))
                || head.starts(with: Data("moof".utf8))
                || head.starts(with: Data("mdat".utf8))
                || head.starts(with: Data("styp".utf8))
                || head.starts(with: Data("sidx".utf8)) {
                return data
            }
        }
        return try decrypt(data, key: key)
    }

    static func decrypt(_ data: Data, key: Data) throws -> Data {
        guard !data.isEmpty, data.count % kCCBlockSizeAES128 == 0 else {
            throw OneHLSProxyError.invalidCipher("密文长度不是 16 的倍数")
        }
        guard key.count == kCCKeySizeAES128 else {
            throw OneHLSProxyError.invalidCipher("HLS key 必须是 16 字节")
        }

        var output = Data(count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outputBuffer in
            data.withUnsafeBytes { inputBuffer in
                key.withUnsafeBytes { keyBuffer in
                    CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                        keyBuffer.baseAddress,
                        key.count,
                        nil,
                        inputBuffer.baseAddress,
                        data.count,
                        outputBuffer.baseAddress,
                        outputBuffer.count,
                        &moved
                    )
                }
            }
        }

        guard status == kCCSuccess, moved > 0 else {
            throw OneHLSProxyError.invalidCipher("CCCrypt 失败 \(status)")
        }
        output.removeSubrange(moved..<output.count)

        // 少数分片的填充值不是严格 PKCS#7，去掉尾部同值填充，避免 AVPlayer 读到脏字节。
        while let last = output.last, last > 0, last <= 16, output.count > Int(last) {
            let suffix = output.suffix(Int(last))
            if suffix.allSatisfy({ $0 == last }) {
                output.removeLast(Int(last))
            }
            break
        }
        return output
    }

    private static func hexData(_ value: String) -> Data? {
        var data = Data()
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            guard let byte = UInt8(value[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }
}

// MARK: - 本地回环 HLS 网关
/// 复刻上游 One 的 HLSProxyServer：
/// 加密清单/分片 → 127.0.0.1 临时端口网关解密 → AVPlayer 读明文 HLS。
/// 监听端口由系统分配；loopback 失败会退回所有接口，和上游的降级顺序一致。
final class OneHLSProxy: @unchecked Sendable {
    static let shared = OneHLSProxy()

    struct Lease {
        let token: String
        let url: URL
        let variant: String?
    }

    private final class Session: @unchecked Sendable {
        let token: String
        let playlistName: String
        let bases: [URL]
        let key: Data
        let variant: String?
        let createdAt = Date()
        let lock = NSLock()
        var preferred = 0
        var cache: [String: Data] = [:]
        var cacheOrder: [String] = []
        var cacheBytes = 0
        var inflight: [String: Task<Data, Error>] = [:]
        var resources: [String] = []
        var resourceIndex = Set<String>()
        var closed = false

        init(token: String, playlistName: String, bases: [URL], key: Data, variant: String?) {
            self.token = token
            self.playlistName = playlistName
            self.bases = bases
            self.key = key
            self.variant = variant
        }

        func cached(_ resource: String) -> Data? {
            lock.lock()
            defer { lock.unlock() }
            return cache[resource]
        }

        func store(_ data: Data, for resource: String) {
            lock.lock()
            defer { lock.unlock() }
            if let old = cache[resource] {
                cacheBytes -= old.count
            } else {
                cacheOrder.append(resource)
            }
            cache[resource] = data
            cacheBytes += data.count
            while cacheBytes > 64 * 1024 * 1024, cacheOrder.count > 1 {
                let old = cacheOrder.removeFirst()
                if let value = cache.removeValue(forKey: old) {
                    cacheBytes -= value.count
                }
            }
        }

        func register(_ names: [String]) {
            lock.lock()
            defer { lock.unlock() }
            for name in names where resourceIndex.insert(name).inserted {
                resources.append(name)
            }
        }

        func currentBases() -> [URL] {
            lock.lock()
            defer { lock.unlock() }
            return bases
        }

        func currentPreferred() -> Int {
            lock.lock()
            defer { lock.unlock() }
            return preferred
        }

        func markPreferred(_ index: Int) {
            lock.lock()
            preferred = index
            lock.unlock()
        }

        func inflightTask(_ resource: String, make: () -> Task<Data, Error>) -> Task<Data, Error> {
            lock.lock()
            if let existing = inflight[resource] {
                lock.unlock()
                return existing
            }
            lock.unlock()

            // 先在锁外创建 Task，避免任务一启动就回头取锁造成死锁；
            // 两个请求同时创建时只保留先登记的那个，另一个取消。
            let task = make()
            lock.lock()
            if let existing = inflight[resource] {
                lock.unlock()
                task.cancel()
                return existing
            }
            inflight[resource] = task
            lock.unlock()
            return task
        }

        func clearInflight(_ resource: String) {
            lock.lock()
            inflight.removeValue(forKey: resource)
            lock.unlock()
        }

        func markClosed() {
            lock.lock()
            closed = true
            inflight.values.forEach { $0.cancel() }
            inflight.removeAll()
            cache.removeAll()
            cacheOrder.removeAll()
            cacheBytes = 0
            lock.unlock()
        }
    }

    private final class PortBox: @unchecked Sendable {
        var port: UInt16?
        var failed = false
    }

    private let queue = DispatchQueue(label: "com.hzs.mom.one.hls.gateway")
    private let lock = NSLock()
    private let session: URLSession
    private let trustDelegate = OneMediaTrustDelegate()
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var starting = false
    private var sessions: [String: Session] = [:]

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 18
        configuration.timeoutIntervalForResource = 45
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(
            configuration: configuration,
            delegate: trustDelegate,
            delegateQueue: nil
        )
    }

    // MARK: 生命周期

    /// 启动监听。每轮最多等 3 秒；端口由系统分配。
    func prepare() {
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

    /// 为远端 HLS 清单创建本地播放地址。
    /// bases 传入同一路 HLS 的所有候选域名；最多保留 4 个，和上游 HLSSession 一致。
    func lease(for remote: URL, hlsKey: String?, bases candidates: [URL] = [], variant: String? = nil) -> Lease? {
        prepare()
        lock.lock()
        defer { lock.unlock() }
        guard port > 0 else {
            OneRuntimeLog.write("HLS 网关未启动，无法创建本地地址")
            return nil
        }
        purgeIfNeededLocked()

        let playlistName: String = {
            let name = remote.lastPathComponent
            return name.isEmpty ? "index.m3u8" : name
        }()
        let baseList = Self.uniqueBases(
            candidates.isEmpty
                ? [remote.deletingLastPathComponent()]
                : candidates.map { $0.deletingLastPathComponent() }
        )
        guard !baseList.isEmpty else { return nil }

        let token = UUID().uuidString
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
        sessions[token] = Session(
            token: token,
            playlistName: playlistName,
            bases: baseList,
            key: OneHLSDecryptor.key(from: hlsKey),
            variant: variant
        )
        guard let url = URL(string: "http://127.0.0.1:\(port)/\(token)/\(playlistName)") else {
            sessions.removeValue(forKey: token)
            return nil
        }
        OneRuntimeLog.write("HLS 网关会话 \(token.prefix(8)) → \(remote.absoluteString)（\(baseList.count) 个 base）")
        return Lease(token: token, url: url, variant: variant)
    }

    func stop() {
        lock.lock()
        let current = listener
        listener = nil
        port = 0
        let all = sessions.values
        sessions.removeAll()
        lock.unlock()
        all.forEach { $0.markClosed() }
        current?.cancel()
    }

    var endpoint: String? {
        lock.lock()
        defer { lock.unlock() }
        guard port > 0 else { return nil }
        return "127.0.0.1:\(port)"
    }

    // MARK: 监听

    private func startListener() {
        // 顺序必须是：port 0 + loopback → port 0 + 非 loopback。
        // 上游在指定端口失败时也会先用 0，再降级；这里不再使用固定端口段。
        for loopbackOnly in [true, false] {
            if let (candidate, actual) = startAttempt(loopbackOnly: loopbackOnly) {
                lock.lock()
                listener = candidate
                port = actual
                lock.unlock()
                OneRuntimeLog.write("HLS 网关已启动 127.0.0.1:\(actual)（loopback=\(loopbackOnly)）")
                return
            }
        }
        lock.lock()
        listener = nil
        port = 0
        lock.unlock()
        OneRuntimeLog.write("HLS 网关启动失败：系统临时端口两轮都未就绪")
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
        candidate.start(queue: queue)

        _ = ready.wait(timeout: .now() + 3)
        if let actual = box.port, actual > 0, !box.failed {
            return (candidate, actual)
        }
        candidate.cancel()
        return nil
    }

    private func purgeIfNeededLocked() {
        let cutoff = Date().addingTimeInterval(-30 * 60)
        let expired = sessions.filter { $0.value.createdAt <= cutoff }.map(\.key)
        for key in expired {
            sessions.removeValue(forKey: key)?.markClosed()
        }
    }

    private static func uniqueBases(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            let value = url.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !value.isEmpty, seen.insert(value).inserted else { continue }
            if let clean = URL(string: value) {
                result.append(clean)
            }
            if result.count >= 4 { break }
        }
        return result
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
                let headerData = accumulated.subdata(in: 0..<headerRange.lowerBound)
                self.handle(headerData: headerData, connection: connection)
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
        let path: String
        let headers: [String: String]
    }

    private func handle(headerData: Data, connection: NWConnection) {
        guard let text = String(data: headerData, encoding: .utf8) else {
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
            let value = String(line[line.index(after: colon)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            headers[name] = value
        }
        route(
            Request(
                method: String(parts[0]).uppercased(),
                path: String(parts[1]),
                headers: headers
            ),
            connection: connection
        )
    }

    // MARK: 路由

    private func route(_ request: Request, connection: NWConnection) {
        guard request.method == "GET" || request.method == "HEAD" else {
            respond(connection, status: 405, reason: "Method Not Allowed", headers: [:], body: Data(), headOnly: false)
            return
        }

        if request.path == "/health" {
            respond(
                connection,
                status: 200,
                reason: "OK",
                headers: ["Content-Type": "text/plain; charset=utf-8"],
                body: Data("ok".utf8),
                headOnly: request.method == "HEAD"
            )
            return
        }

        guard let components = URLComponents(string: request.path) else {
            respond(connection, status: 404, reason: "Not Found", headers: [:], body: Data(), headOnly: false)
            return
        }
        let pieces = components.path.split(separator: "/", omittingEmptySubsequences: true)
        guard pieces.count >= 2 else {
            respond(connection, status: 404, reason: "Not Found", headers: [:], body: Data(), headOnly: false)
            return
        }
        let token = String(pieces[0])
        let resource = pieces.dropFirst().joined(separator: "/")
        guard Self.validResource(resource) else {
            respond(connection, status: 404, reason: "Not Found", headers: [:], body: Data(), headOnly: false)
            return
        }

        lock.lock()
        let current = sessions[token]
        lock.unlock()
        guard let current else {
            respond(connection, status: 404, reason: "Not Found", headers: [:], body: Data(), headOnly: false)
            return
        }

        let isManifest = resource.lowercased().hasSuffix(".m3u8")
        Task { [weak self] in
            guard let self else { return }
            do {
                let plain = try await self.loadResource(session: current, resource: resource)
                if isManifest {
                    let names = Self.manifestResources(plain)
                    current.register(names)
                    self.prefetch(session: current, names: names)
                }
                let type: String
                if isManifest {
                    type = "application/vnd.apple.mpegurl"
                } else if resource.lowercased().hasSuffix(".ts") {
                    type = "video/mp2t"
                } else {
                    type = "video/mp4"
                }
                self.respond(
                    connection,
                    status: 200,
                    reason: "OK",
                    headers: [
                        "Content-Type": type,
                        "Cache-Control": isManifest ? "no-cache" : "public, max-age=3600",
                        "Accept-Ranges": "bytes",
                    ],
                    body: plain,
                    headOnly: request.method == "HEAD",
                    rangeHeader: request.headers["range"]
                )
            } catch {
                let ns = error as NSError
                OneRuntimeLog.write("HLS 取流失败 \(resource)：\(error.localizedDescription) code=\(ns.code)")
                self.respond(
                    connection,
                    status: 502,
                    reason: "Bad Gateway",
                    headers: ["Content-Type": "text/plain; charset=utf-8"],
                    body: Data("HLS upstream failed".utf8),
                    headOnly: request.method == "HEAD"
                )
            }
        }
    }

    private static func validResource(_ value: String) -> Bool {
        guard !value.isEmpty, value.count < 201, !value.hasPrefix("/"), !value.contains("..") else {
            return false
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-/")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func manifestResources(_ data: Data) -> [String] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var result: [String] = []
        func add(_ raw: String) {
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let query = value.firstIndex(of: "?") {
                value = String(value[..<query])
            }
            if value.hasPrefix("http://") || value.hasPrefix("https://"),
               let url = URL(string: value) {
                value = url.path
            }
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if validResource(value), !result.contains(value) {
                result.append(value)
            }
        }
        for line in text.components(separatedBy: .newlines) {
            let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("#EXT-X-MAP:") {
                if let start = value.range(of: "URI=\"")?.upperBound,
                   let end = value[start...].firstIndex(of: "\"") {
                    add(String(value[start..<end]))
                }
            } else if !value.isEmpty, !value.hasPrefix("#") {
                add(value)
            }
        }
        return result
    }

    // MARK: 拉取/缓存

    private func loadResource(session current: Session, resource: String) async throws -> Data {
        if let cached = current.cached(resource) {
            return cached
        }

        let task = current.inflightTask(resource) {
            Task<Data, Error> { [weak self] in
                guard let self else { throw OneHLSProxyError.upstream("网关已释放") }
                return try await self.fetchResource(session: current, resource: resource)
            }
        }

        do {
            let data = try await task.value
            current.store(data, for: resource)
            current.clearInflight(resource)
            return data
        } catch {
            current.clearInflight(resource)
            throw error
        }
    }

    private func fetchResource(session current: Session, resource: String) async throws -> Data {
        let bases = current.currentBases()
        guard !bases.isEmpty else {
            throw OneHLSProxyError.upstream("HLS 没有可用 base")
        }
        let start = current.currentPreferred()
        let isManifest = resource.lowercased().hasSuffix(".m3u8")
        var lastError: Error?

        for offset in 0..<bases.count {
            let index = (start + offset) % bases.count
            let base = bases[index]
            guard let url = URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + resource) else {
                continue
            }
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 18
                request.setValue(OneEffectiveConfig.builtinUserAgent, forHTTPHeaderField: "User-Agent")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      !data.isEmpty else {
                    throw OneHLSProxyError.upstream("HTTP 响应异常")
                }
                current.markPreferred(index)
                let decoded = try OneHLSDecryptor.plainOrDecrypted(data, key: current.key, isManifest: isManifest)
                if isManifest {
                    guard let text = String(data: decoded, encoding: .utf8),
                          text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
                        throw OneHLSProxyError.invalidManifest
                    }
                }
                return decoded
            } catch {
                lastError = error
                continue
            }
        }
        throw lastError ?? OneHLSProxyError.upstream("全部 base 均失败")
    }

    private func prefetch(session current: Session, names: [String]) {
        let candidates = names.filter { !$0.lowercased().hasSuffix(".m3u8") }.prefix(3)
        for name in candidates {
            Task { [weak self] in
                _ = try? await self?.loadResource(session: current, resource: name)
            }
        }
    }

    // MARK: 响应

    private func respond(
        _ connection: NWConnection,
        status: Int,
        reason: String,
        headers: [String: String],
        body: Data,
        headOnly: Bool,
        rangeHeader: String? = nil
    ) {
        var payload = body
        var responseStatus = status
        var responseReason = reason
        var responseHeaders = headers

        if status == 200, let rangeHeader {
            if let range = parseRange(rangeHeader, total: body.count) {
                payload = body.subdata(in: range)
                responseStatus = 206
                responseReason = "Partial Content"
                responseHeaders["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(body.count)"
            } else {
                // 上游对非法 Range 返回 416，而不是退化成 200 全量。
                responseStatus = 416
                responseReason = "Range Not Satisfiable"
                responseHeaders["Content-Range"] = "bytes */\(body.count)"
                payload = Data()
            }
        }

        responseHeaders["Content-Length"] = "\(payload.count)"
        responseHeaders["Connection"] = "close"

        var head = "HTTP/1.1 \(responseStatus) \(responseReason)\r\n"
        for key in responseHeaders.keys.sorted() {
            head += "\(key): \(responseHeaders[key] ?? "")\r\n"
        }
        head += "\r\n"

        var output = Data(head.utf8)
        if !headOnly { output.append(payload) }
        connection.send(content: output, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func parseRange(_ value: String, total: Int) -> Range<Int>? {
        guard value.lowercased().hasPrefix("bytes="), total > 0 else { return nil }
        let spec = value.dropFirst(6).split(separator: ",", maxSplits: 1).first.map(String.init) ?? ""
        let pieces = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard pieces.count == 2 else { return nil }

        let startText = pieces[0].trimmingCharacters(in: .whitespaces)
        let endText = pieces[1].trimmingCharacters(in: .whitespaces)

        if startText.isEmpty, let suffix = Int(endText), suffix > 0 {
            let start = max(0, total - suffix)
            return start..<total
        }
        guard let start = Int(startText), start >= 0, start < total else { return nil }
        let end = endText.isEmpty ? total - 1 : min(total - 1, Int(endText) ?? total - 1)
        guard end >= start else { return nil }
        return start..<(end + 1)
    }
}

enum OneHLSProxyError: LocalizedError {
    case invalidCipher(String)
    case invalidManifest
    case upstream(String)

    var errorDescription: String? {
        switch self {
        case .invalidCipher(let text): return text
        case .invalidManifest: return "HLS 清单解密后不是 m3u8"
        case .upstream(let text): return text
        }
    }
}