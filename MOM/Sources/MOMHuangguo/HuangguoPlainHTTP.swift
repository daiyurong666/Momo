import Foundation
import Network

/// 黄果媒体 DoH 解析：对齐 HGhubX Rust 端 `media_dns` / `PinnedDnsResolver`。
///
/// 黄果 `yd-lphu-hls.tjyyjk.cn` / `tp1–tp8.hfdqcn.cn` 在部分移动网络下会被
/// DNS 劫持：系统解析返回的节点对 HTTPS 表现为证书/握手失败（-1202 / -1200），
/// 对 HTTP 则返回固定长度的 200 拦截页（实测 11545 字节，而源站 key=16B、
/// 分片≈3MB）。GHhubX 能用是因为它用阿里 DoH 拿真实 IP 并固定直连；这里做同构处理：
/// - 先查 `https://dns.alidns.com/resolve`（JSON API），失败再查 `doh.pub`；
/// - 只接受公网 IPv4，缓存 60–300 秒；
/// - 调用方用解析出的 IP 建 TCP/TLS 连接，同时保留原 host 的 TCP 目标回退。
enum HGDoH {
    struct Entry {
        var ips: [String]
        let expires: Date
    }

    private static let lock = NSLock()
    private static var cache: [String: Entry] = [:]
    private static var workingIPs: [String: String] = [:]
    private static var hostQueues: [String: DispatchQueue] = [:]
    private static var resolving = Set<String>()
    private static var pendingLate: [String: [String]] = [:]
    private static let queue = DispatchQueue(
        label: "mom.huangguo.doh",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let logLock = NSLock()
    private static var lastLogged: [String: String] = [:]

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 2.0
        configuration.timeoutIntervalForResource = 3
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    /// HTTP 223.5.5.5 为阿里公共 DNS 的 IP 直连明文接口，省掉系统 DNS + TLS 握手；
    /// HTTPS 两个端点作为兜底。三路并行，先到先用，晚到的结果继续合并进缓存。
    static let providers: [(name: String, endpoint: String)] = [
        ("doh.pub", "https://doh.pub/dns-query"),
        ("alidns_http", "http://223.5.5.5/resolve"),
        ("alidns", "https://dns.alidns.com/resolve"),
    ]

    static func resolve(_ host: String, completion: @escaping ([String]) -> Void) {
        queue.async {
            let ips = resolveSync(host, timeout: 2.6, waitAll: true)
            completion(ips)
        }
    }

    static func resolveSync(_ host: String, timeout: TimeInterval = 2.6, force: Bool = false, waitAll: Bool = false) -> [String] {
        let normalized = host.lowercased()
        if !force, let cached = cachedIPs(normalized) { return cached }
        let serial = hostQueue(normalized)
        var resolved: [String] = []
        serial.sync {
            if !force, let cached = cachedIPs(normalized) {
                resolved = cached
                return
            }
            lock.lock()
            resolving.insert(normalized)
            lock.unlock()
            let resultLock = NSLock()
            var byProvider: [String: [String]] = [:]
            let start = Date()
            for provider in providers {
                DispatchQueue.global(qos: .userInitiated).async {
                    let ips = fetch(endpoint: provider.endpoint, host: normalized)
                    resultLock.lock()
                    byProvider[provider.name] = ips
                    resultLock.unlock()
                    if !ips.isEmpty {
                        mergeLate(host: normalized, ips: ips)
                    }
                }
            }
            let deadline = start.addingTimeInterval(max(0.6, timeout))
            var firstSuccessAt: Date?
            while Date() < deadline {
                resultLock.lock()
                let snapshot = byProvider
                resultLock.unlock()
                if firstSuccessAt == nil,
                   providers.contains(where: { !(snapshot[$0.name] ?? []).isEmpty }) {
                    firstSuccessAt = Date()
                }
                let allDone = providers.allSatisfy { snapshot[$0.name] != nil }
                if waitAll {
                    if allDone { break }
                } else if let firstSuccessAt {
                    if allDone || Date().timeIntervalSince(firstSuccessAt) >= 0.30 { break }
                } else if allDone {
                    break
                }
                Thread.sleep(forTimeInterval: 0.03)
            }
            resultLock.lock()
            let snapshot = byProvider
            resultLock.unlock()
            var merged: [String] = []
            for provider in providers {
                for ip in snapshot[provider.name] ?? [] where !merged.contains(ip) {
                    merged.append(ip)
                }
            }
            if merged.count > 12 { merged = Array(merged.prefix(12)) }
            if !merged.isEmpty {
                lock.lock()
                let working = workingIPs[normalized]
                lock.unlock()
                if let working, merged.contains(working) {
                    merged.removeAll { $0 == working }
                    merged.insert(working, at: 0)
                }
                store(normalized, ips: merged, ttl: 180)
                let parts = providers.map { p -> String in
                    let list = (snapshot[p.name] ?? []).prefix(3).joined(separator: ",")
                    return "\(p.name)=[\(list)]"
                }.joined(separator: " ")
                logOnce(
                    host: normalized,
                    message: "DoH 解析成功 host=\(normalized) count=\(merged.count) \(parts)"
                )
            } else if providers.allSatisfy({ snapshot[$0.name] != nil }) {
                logOnce(host: normalized, message: "DoH 解析失败 host=\(normalized)，回退系统 DNS")
            }
            lock.lock()
            resolving.remove(normalized)
            let pending = pendingLate.removeValue(forKey: normalized) ?? []
            lock.unlock()
            if !pending.isEmpty {
                mergeLateDirect(host: normalized, ips: pending)
            }
            resolved = cachedIPs(normalized) ?? merged
        }
        return resolved
    }

    /// 晚到的 DoH 端点结果合并进已有缓存，不覆盖已固定可用 IP。
    private static func mergeLate(host: String, ips: [String]) {
        lock.lock()
        if resolving.contains(host) {
            pendingLate[host, default: []].append(contentsOf: ips)
            lock.unlock()
            return
        }
        lock.unlock()
        mergeLateDirect(host: host, ips: ips)
    }

    private static func mergeLateDirect(host: String, ips: [String]) {
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        let existing = cache[host]
        if existing == nil || (existing?.expires ?? .distantPast) <= now {
            var fresh: [String] = []
            for ip in ips where !fresh.contains(ip) { fresh.append(ip) }
            if let working = workingIPs[host], fresh.contains(working) {
                fresh.removeAll { $0 == working }
                fresh.insert(working, at: 0)
            }
            cache[host] = Entry(ips: Array(fresh.prefix(12)), expires: now.addingTimeInterval(180))
            return
        }
        guard var merged = existing?.ips else { return }
        for ip in ips where !merged.contains(ip) {
            merged.append(ip)
        }
        if let working = workingIPs[host], merged.contains(working) {
            merged.removeAll { $0 == working }
            merged.insert(working, at: 0)
        }
        if merged.count > 12 { merged = Array(merged.prefix(12)) }
        if merged.count != existing?.ips.count {
            cache[host] = Entry(ips: merged, expires: now.addingTimeInterval(180))
        }
    }

    static func markWorking(host: String, ip: String) {
        let normalized = host.lowercased()
        guard !normalized.isEmpty, isValidPublicIPv4(ip) else { return }
        var changed = false
        lock.lock()
        workingIPs[normalized] = ip
        var ips = cache[normalized]?.ips ?? []
        if ips.first != ip {
            ips.removeAll { $0 == ip }
            ips.insert(ip, at: 0)
            cache[normalized] = Entry(ips: ips, expires: Date().addingTimeInterval(300))
            changed = true
        } else {
            cache[normalized] = Entry(ips: ips, expires: Date().addingTimeInterval(300))
        }
        lock.unlock()
        if changed {
            logOnce(host: "working:" + normalized, message: "DoH 固定可用 IP host=\(normalized) ip=\(ip)")
        }
    }

    static func workingIP(for host: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return workingIPs[host.lowercased()]
    }

    static func refreshSync(_ host: String, timeout: TimeInterval = 2.6) -> [String] {
        resolveSync(host, timeout: timeout, force: true, waitAll: true)
    }

    private static func hostQueue(_ host: String) -> DispatchQueue {
        lock.lock()
        defer { lock.unlock() }
        if let existing = hostQueues[host] { return existing }
        let created = DispatchQueue(label: "mom.huangguo.doh.host.\(host)")
        hostQueues[host] = created
        if hostQueues.count > 64 { hostQueues.removeAll() }
        return created
    }

    private static func cachedIPs(_ host: String) -> [String]? {
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        guard let entry = cache[host], entry.expires > now, !entry.ips.isEmpty else { return nil }
        return entry.ips
    }

    private static func store(_ host: String, ips: [String], ttl: TimeInterval) {
        lock.lock()
        cache[host] = Entry(ips: ips, expires: Date().addingTimeInterval(ttl))
        if cache.count > 64 {
            let now = Date()
            cache = cache.filter { $0.value.expires > now }
        }
        lock.unlock()
    }

    private static func logOnce(host: String, message: String) {
        logLock.lock()
        let changed = lastLogged[host] != message
        if changed {
            lastLogged[host] = message
            if lastLogged.count > 64 { lastLogged.removeAll() }
        }
        logLock.unlock()
        if changed { HGLog.write(message) }
    }

    private static func fetch(endpoint: String, host: String) -> [String] {
        guard var components = URLComponents(string: endpoint) else { return [] }
        components.queryItems = [
            URLQueryItem(name: "name", value: host),
            URLQueryItem(name: "type", value: "A"),
        ]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2.0)
        request.httpMethod = "GET"
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1 Momo/5.1", forHTTPHeaderField: "User-Agent")
        return perform(request) ?? []
    }

    private static func perform(_ request: URLRequest) -> [String]? {
        let semaphore = DispatchSemaphore(value: 0)
        let box = DataBox()
        let task = session.dataTask(with: request) { data, response, error in
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                box.data = data
            }
            box.error = error
            semaphore.signal()
        }
        task.resume()
        guard semaphore.wait(timeout: .now() + 2.3) == .success else {
            task.cancel()
            return nil
        }
        guard let data = box.data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = json["Answer"] as? [[String: Any]] else { return nil }
        var ips: [String] = []
        for answer in answers {
            guard let type = answer["type"] as? NSNumber, type.intValue == 1,
                  let value = answer["data"] as? String else { continue }
            let ip = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidPublicIPv4(ip), !ips.contains(ip) else { continue }
            ips.append(ip)
        }
        guard !ips.isEmpty else { return nil }
        return Array(ips.prefix(12))
    }

    static func isValidPublicIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [Int] = []
        for part in parts {
            guard let value = Int(part), value >= 0, value <= 255 else { return false }
            octets.append(value)
        }
        let first = octets[0], second = octets[1]
        if first == 0 || first == 10 || first == 127 { return false }
        if first == 169 && second == 254 { return false }
        if first == 172 && (16...31).contains(second) { return false }
        if first == 192 && second == 168 { return false }
        if first == 198 && (18...19).contains(second) { return false }
        if first == 100 && (64...127).contains(second) { return false }
        if first >= 224 { return false }
        return true
    }

    private final class DataBox: @unchecked Sendable {
        var data: Data?
        var error: Error?
    }
}

/// 黄果媒体普通 HTTP 回源助手。
///
/// 5.1 `PeachPlaybackLoopbackGateway.m`（2.72 R5）与 HGhubX `media_dns` 的结论：
/// - 真机网络下 `yd-lphu-hls` / `tp1–tp8` 的系统 DNS 解析不可信，HTTPS 会被
///   证书/握手拦截（NSURLError -1200 / -1202），HTTP 则可能返回 200 拦截页；
/// - 这里先走 DoH 拿到真实 CDN IP 并固定直连，Host / SNI 仍使用原域名；
/// - 网络框架只建 TCP 明文 HTTP/1.1，避开 URLSession / ATS 对播放域的限制；
/// - 每个 DoH IP 都校验响应语义（播放列表必须 #EXTM3U，二进制拒绝 HTML 拦截页），
///   拦截页会换下一个 IP，而不是把 11545 字节 HTML 当成分片 / 密钥喂给 AVPlayer。
enum HGPlainHTTP {
    enum Expect {
        case any
        case playlist
        case binary
    }

    struct Response {
        let status: Int
        let headers: [String: String]
        let body: Data
        let finalURL: URL
        let connectedIP: String?
        let contentType: String
    }

    private static let queue = DispatchQueue(
        label: "mom.huangguo.plain-http",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let ioQueue = DispatchQueue(label: "mom.huangguo.plain-http.io")

    /// 5.1 2.72 R5 的 `tp1–tp8` 节点域判定。
    static func isTPNodeHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        guard let first = lower.split(separator: ".").first, lower.contains(".") else { return false }
        guard first.hasPrefix("tp") else { return false }
        let digits = first.dropFirst(2)
        guard digits.count == 1, let index = Int(digits), (1...8).contains(index) else { return false }
        return true
    }

    /// 保留 host / path / 签名 query，只替换 scheme 为 http，并移除 443 端口。
    static func plainURL(for url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https" else { return url }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "http"
        if components.port == 443 { components.port = nil }
        return components.url
    }

    static func get(
        url: URL,
        headers: [String: String],
        range: String?,
        method: String = "GET",
        maxBytes: Int = 64 * 1024 * 1024,
        expect: Expect = .any,
        completion: @escaping (Response?, String?) -> Void
    ) {
        queue.async {
            let result = perform(
                url: url,
                headers: headers,
                range: range,
                method: method,
                maxBytes: maxBytes,
                expect: expect
            )
            completion(result.response, result.error)
        }
    }

    private static func perform(
        url: URL,
        headers: [String: String],
        range: String?,
        method: String,
        maxBytes: Int,
        expect: Expect
    ) -> (response: Response?, error: String?) {
        var visited = Set<String>()
        var current = url

        // 第一次尽可能通过 DoH 固定真实 IP；重定向后若换 host 再重新解析。
        let initialHost = url.host?.lowercased() ?? ""
        var preferredIPs = candidateIPs(for: initialHost)

        for _ in 0..<6 {
            if isTPNodeHost(current.host ?? ""), current.scheme?.lowercased() == "https" {
                guard let forced = plainURL(for: current) else {
                    return (nil, "黄果普通 HTTP 地址无效")
                }
                current = forced
            }
            guard let scheme = current.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                return (nil, "黄果普通 HTTP 地址协议无效")
            }
            let visitKey = current.absoluteString
            if !visited.insert(visitKey).inserted {
                return (nil, "黄果普通 HTTP 回源重定向成环")
            }
            if scheme != "http" {
                return (nil, "黄果普通 HTTP 通道仅支持明文地址 host=\(current.host ?? "-")")
            }
            let host = current.host?.lowercased() ?? ""
            let latest = candidateIPs(for: host)
            if !latest.isEmpty { preferredIPs = latest }

            var lastHop: (response: Response?, error: String?) = (nil, "黄果普通 HTTP 未发起请求")
            var hopIPs = preferredIPs
            var didRefresh = false
            while true {
                if let working = HGDoH.workingIP(for: host), let idx = hopIPs.firstIndex(of: working), idx > 0 {
                    hopIPs.remove(at: idx)
                    hopIPs.insert(working, at: 0)
                }
                let targets: [String?] = hopIPs.isEmpty ? [nil] : (hopIPs + [nil])
                for selected in targets {
                    let candidate = performHop(
                        url: current,
                        headers: headers,
                        range: range,
                        method: method,
                        maxBytes: maxBytes,
                        connectHost: selected
                    )
                    guard let response = candidate.response else {
                        lastHop = candidate
                        HGLog.write("黄果明文候选失败 host=\(host) ip=\(selected ?? "system") detail=\(candidate.error ?? "-")")
                        continue
                    }
                    if !isAcceptable(response, expect: expect) {
                        let preview = String(data: response.body.prefix(96), encoding: .utf8) ?? ""
                        let flat = preview.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
                        lastHop = (nil, "黄果普通 HTTP 返回拦截页/非预期内容 host=\(host) ip=\(selected ?? "system") status=\(response.status) bytes=\(response.body.count) type=\(response.contentType) preview=\(flat)")
                        continue
                    }
                    if let ip = response.connectedIP {
                        HGDoH.markWorking(host: host, ip: ip)
                    }
                    lastHop = (response, nil)
                    break
                }
                if lastHop.response != nil { break }
                if !didRefresh && !hopIPs.isEmpty {
                    didRefresh = true
                    let fresh = HGDoH.refreshSync(host, timeout: 2.6)
                    if !fresh.isEmpty && fresh != hopIPs {
                        hopIPs = fresh
                        HGLog.write("黄果明文重新 DoH 刷新 host=\(host) count=\(fresh.count) 首选=\(fresh.first ?? "-")")
                        continue
                    }
                }
                break
            }
            guard let response = lastHop.response else {
                // 所有 DoH IP 都失败时，仍把最后一个错误带回上层走 HTTPS 兜底。
                return (nil, lastHop.error ?? "黄果普通 HTTP 回源失败 host=\(host)")
            }
            if [301, 302, 303, 307, 308].contains(response.status) {
                if let location = response.headers["location"],
                   let resolved = URL(string: location, relativeTo: current)?.absoluteURL,
                   let nextScheme = resolved.scheme?.lowercased(),
                   nextScheme == "http" || nextScheme == "https" {
                    current = resolved
                    continue
                }
                return (nil, "黄果普通 HTTP 重定向缺少有效 Location host=\(current.host ?? "-")")
            }
            return (response, nil)
        }
        return (nil, "黄果普通 HTTP 回源重定向次数超限")
    }

    /// 并行 TCP 预探测：把拒绝连接/黑洞 IP 一次性过滤掉，避免逐个等连接超时拖过播放器 10 秒起播门。
    private static func reachableIPs(_ ips: [String], port: UInt16, timeout: TimeInterval = 1.2) -> [String] {
        guard !ips.isEmpty, let endpointPort = NWEndpoint.Port(rawValue: port) else { return [] }
        let lock = NSLock()
        var ok = Set<String>()
        let group = DispatchGroup()
        for ip in ips {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let semaphore = DispatchSemaphore(value: 0)
                let connection = NWConnection(host: NWEndpoint.Host(ip), port: endpointPort, using: .tcp)
                let stateQueue = DispatchQueue(label: "mom.huangguo.probe.state")
                var settled = false
                connection.stateUpdateHandler = { state in
                    stateQueue.async {
                        guard !settled else { return }
                        switch state {
                        case .ready:
                            settled = true
                            lock.lock()
                            ok.insert(ip)
                            lock.unlock()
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
                _ = semaphore.wait(timeout: .now() + timeout)
                connection.cancel()
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + timeout + 0.5)
        lock.lock()
        let snapshot = ok
        lock.unlock()
        return ips.filter { snapshot.contains($0) }
    }

    private static func candidateIPs(for host: String) -> [String?] {
        guard !host.isEmpty, !isLiteralIP(host), host != "localhost" else { return [] }
        let ips = HGDoH.resolveSync(host, timeout: 2.6)
        return Array(ips.prefix(12))
    }

    private static func isLiteralIP(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { Int($0) != nil }
    }

    private static func isAcceptable(_ response: Response, expect: Expect) -> Bool {
        guard (200...299).contains(response.status) else { return true }
        let type = response.contentType.lowercased()
        let isHTML = type.contains("text/html") || type.contains("application/xhtml")
        switch expect {
        case .any:
            return !isHTML
        case .playlist:
            if isHTML { return false }
            let text = String(data: response.body.prefix(16), encoding: .utf8) ?? ""
            return text.hasPrefix("#EXTM3U")
        case .binary:
            if isHTML { return false }
            let prefix = String(data: response.body.prefix(32), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""
            if prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html") || prefix.hasPrefix("<head") || prefix.hasPrefix("<body") {
                return false
            }
            return !(response.body.isEmpty && response.status != 204 && response.status != 304)
        }
    }

    private static func performHop(
        url: URL,
        headers: [String: String],
        range: String?,
        method: String,
        maxBytes: Int,
        connectHost: String?
    ) -> (response: Response?, error: String?) {
        guard let host = url.host, !host.isEmpty else {
            return (nil, "黄果普通 HTTP host 缺失")
        }
        let portValue = url.port ?? 80
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: portValue)) else {
            return (nil, "黄果普通 HTTP 端口无效 host=\(host)")
        }
        var path = url.path
        if path.isEmpty { path = "/" }
        var target = path
        if let query = url.query, !query.isEmpty { target += "?" + query }

        var lines: [String] = []
        lines.append("\(method) \(target) HTTP/1.1")
        lines.append("Host: \(portValue == 80 ? host : "\(host):\(portValue)")")
        lines.append("Connection: close")
        for (field, value) in headers where !field.isEmpty && !value.isEmpty {
            let lower = field.lowercased()
            if lower == "host" || lower == "connection" || lower == "content-length"
                || lower == "range" || lower == "accept-encoding" {
                continue
            }
            lines.append("\(field): \(value)")
        }
        lines.append("Accept-Encoding: identity")
        if let range, !range.isEmpty {
            lines.append("Range: \(range)")
        }
        lines.append("")
        lines.append("")
        guard let requestData = lines.joined(separator: "\r\n").data(using: .utf8) else {
            return (nil, "黄果普通 HTTP 请求编码失败")
        }

        // 关键：DoH 解析出的真实 IP 直接建连，Host 头仍保留原域名以通过 CDN 虚拟主机校验。
        let endpointHost = connectHost ?? host
        let connection = NWConnection(host: NWEndpoint.Host(endpointHost), port: port, using: .tcp)
        let stateQueue = DispatchQueue(label: "mom.huangguo.plain-http.state")
        var stateSettled = false
        var ready = false
        var stateError: String?
        let readySemaphore = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { state in
            stateQueue.async {
                guard !stateSettled else { return }
                switch state {
                case .ready:
                    stateSettled = true
                    ready = true
                    readySemaphore.signal()
                case .failed(let error):
                    stateSettled = true
                    stateError = "连接失败: \(error.localizedDescription)"
                    readySemaphore.signal()
                case .waiting(let error):
                    stateError = "连接等待: \(error.localizedDescription)"
                default:
                    break
                }
            }
        }
        connection.start(queue: ioQueue)
        if readySemaphore.wait(timeout: .now() + 2) == .timedOut {
            connection.cancel()
            return (nil, "黄果普通 HTTP 连接超时 host=\(host) ip=\(endpointHost)")
        }
        guard ready else {
            connection.cancel()
            return (nil, stateError ?? "黄果普通 HTTP 连接失败 host=\(host) ip=\(endpointHost)")
        }
        defer { connection.cancel() }

        let sendSemaphore = DispatchSemaphore(value: 0)
        var sendError: String?
        connection.send(content: requestData, completion: .contentProcessed { error in
            if let error { sendError = "发送失败: \(error.localizedDescription)" }
            sendSemaphore.signal()
        })
        if sendSemaphore.wait(timeout: .now() + 10) == .timedOut {
            return (nil, "黄果普通 HTTP 请求发送超时 host=\(host) ip=\(endpointHost)")
        }
        if let sendError {
            return (nil, "黄果普通 HTTP \(sendError) host=\(host) ip=\(endpointHost)")
        }

        var buffer = Data()
        var completed = false
        var receiveError: String?
        while !completed {
            let receiveSemaphore = DispatchSemaphore(value: 0)
            var chunk: Data?
            var isComplete = false
            var errorText: String?
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
                if let data, !data.isEmpty { chunk = data }
                isComplete = complete
                if let error { errorText = error.localizedDescription }
                receiveSemaphore.signal()
            }
            if receiveSemaphore.wait(timeout: .now() + 20) == .timedOut {
                return (nil, "黄果普通 HTTP 读取超时 host=\(host) ip=\(endpointHost)")
            }
            if let chunk {
                if buffer.count + chunk.count > maxBytes + 256 * 1024 {
                    return (nil, "黄果普通 HTTP 响应体超过上限 \(maxBytes) 字节 host=\(host) ip=\(endpointHost)")
                }
                buffer.append(chunk)
            }
            if let errorText {
                receiveError = errorText
            }
            if let parsed = parseIfBodyReady(buffer, maxBytes: maxBytes, ended: isComplete || receiveError != nil) {
                return (parsed.response(url: url, connectedIP: connectHost), nil)
            }
            if isComplete || receiveError != nil {
                completed = true
            }
        }

        if let parsed = parseIfBodyReady(buffer, maxBytes: maxBytes, ended: true) {
            return (parsed.response(url: url, connectedIP: connectHost), nil)
        }
        if let receiveError {
            return (nil, "黄果普通 HTTP 读取失败: \(receiveError) host=\(host) ip=\(endpointHost)")
        }
        return (nil, "黄果普通 HTTP 响应不完整 host=\(host) ip=\(endpointHost)")
    }

    private struct ParsedResponse {
        let status: Int
        let headers: [String: String]
        let body: Data

        func response(url: URL, connectedIP: String?) -> Response {
            Response(
                status: status,
                headers: headers,
                body: body,
                finalURL: url,
                connectedIP: connectedIP,
                contentType: headers["content-type"] ?? ""
            )
        }
    }

    private static func parseIfBodyReady(_ buffer: Data, maxBytes: Int, ended: Bool) -> ParsedResponse? {
        guard let headerRange = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headData = buffer.subdata(in: buffer.startIndex..<headerRange.lowerBound)
        guard let headText = String(data: headData, encoding: .isoLatin1) else { return nil }
        let lines = headText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else { return nil }
        let statusParts = statusLine.split(separator: " ", maxSplits: 2).map(String.init)
        guard statusParts.count >= 2, let status = Int(statusParts[1]) else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let field = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !field.isEmpty { headers[field] = value }
        }
        let rawBody = buffer.subdata(in: headerRange.upperBound..<buffer.endIndex)
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            guard let decoded = decodeChunked(rawBody, maxBytes: maxBytes) else { return nil }
            if decoded.complete {
                return ParsedResponse(status: status, headers: headers, body: decoded.data)
            }
            return nil
        }
        if let lengthText = headers["content-length"], let length = Int(lengthText) {
            guard length >= 0, length <= maxBytes else { return nil }
            guard rawBody.count >= length else { return nil }
            return ParsedResponse(status: status, headers: headers, body: Data(rawBody.prefix(length)))
        }
        if status == 204 || status == 304 {
            return ParsedResponse(status: status, headers: headers, body: Data())
        }
        if ended {
            return ParsedResponse(status: status, headers: headers, body: rawBody)
        }
        return nil
    }

    private static func decodeChunked(_ raw: Data, maxBytes: Int) -> (data: Data, complete: Bool)? {
        var output = Data()
        var cursor = raw.startIndex
        while true {
            guard let lineEnd = raw[cursor...].range(of: Data("\r\n".utf8))?.lowerBound else {
                return (output, false)
            }
            let line = String(data: raw[cursor..<lineEnd], encoding: .isoLatin1) ?? ""
            let sizeText = line.split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16) else { return nil }
            cursor = raw.index(lineEnd, offsetBy: 2)
            if size == 0 {
                return (output, true)
            }
            guard size >= 0, output.count + size <= maxBytes else { return nil }
            guard raw.endIndex >= cursor + size + 2 else { return (output, false) }
            output.append(raw[cursor..<(cursor + size)])
            cursor = raw.index(cursor, offsetBy: size + 2)
        }
    }

    // MARK: - 分片流式回源

    struct StreamHead {
        let status: Int
        let headers: [String: String]
        let contentType: String
        let connectedIP: String?
    }

    /// 分片/二进制资源流式回源：拿到上游响应头和首块数据后立即回调 onHead/onBody，
    /// 不再等整段 2.9MB 下载完才交给 AVPlayer，避免 10 秒起播门把首片憋死。
    static func stream(
        url: URL,
        headers: [String: String],
        range: String?,
        method: String = "GET",
        maxBytes: Int = 64 * 1024 * 1024,
        onHead: @escaping (StreamHead) -> Bool,
        onBody: @escaping (Data) -> Void,
        completion: @escaping (String?) -> Void
    ) {
        queue.async {
            let error = performStream(
                url: url,
                headers: headers,
                range: range,
                method: method,
                maxBytes: maxBytes,
                onHead: onHead,
                onBody: onBody
            )
            completion(error)
        }
    }

    private static func performStream(
        url: URL,
        headers: [String: String],
        range: String?,
        method: String,
        maxBytes: Int,
        onHead: @escaping (StreamHead) -> Bool,
        onBody: @escaping (Data) -> Void
    ) -> String? {
        var current = url
        if isTPNodeHost(current.host ?? ""), current.scheme?.lowercased() == "https" {
            guard let forced = plainURL(for: current) else { return "黄果流式 HTTP 地址无效" }
            current = forced
        }
        guard current.scheme?.lowercased() == "http" else {
            return "黄果流式 HTTP 通道仅支持明文地址 host=\(current.host ?? "-")"
        }
        let host = current.host?.lowercased() ?? ""
        guard !host.isEmpty else { return "黄果流式 HTTP host 缺失" }
        var ips = candidateIPs(for: host).compactMap { $0 }
        if let working = HGDoH.workingIP(for: host) {
            ips.removeAll { $0 == working }
            ips.insert(working, at: 0)
        }
        var didRefresh = false
        var lastError = "黄果流式 HTTP 未发起请求"
        while true {
            let targets: [String?] = ips.isEmpty ? [nil] : (ips + [nil])
            for selected in targets {
                var headSent = false
                let outcome = streamHop(
                    url: current,
                    headers: headers,
                    range: range,
                    method: method,
                    maxBytes: maxBytes,
                    connectHost: selected,
                    onHead: { head in
                        let accepted = onHead(head)
                        if accepted { headSent = true }
                        return accepted
                    },
                    onBody: onBody
                )
                if outcome.ok {
                    if let ip = outcome.connectedIP {
                        HGDoH.markWorking(host: host, ip: ip)
                    }
                    return nil
                }
                lastError = outcome.error ?? "黄果流式回源失败"
                HGLog.write("黄果流式候选失败 host=\(host) ip=\(selected ?? "system") headSent=\(headSent) detail=\(lastError)")
                if headSent {
                    return lastError
                }
            }
            if !didRefresh && !ips.isEmpty {
                didRefresh = true
                let fresh = HGDoH.refreshSync(host, timeout: 2.6)
                if !fresh.isEmpty && fresh != ips {
                    ips = fresh
                    HGLog.write("黄果流式重新 DoH 刷新 host=\(host) count=\(fresh.count) 首选=\(fresh.first ?? "-")")
                    continue
                }
            }
            break
        }
        return lastError
    }

    private struct StreamHopOutcome {
        let ok: Bool
        let connectedIP: String?
        let error: String?
    }

    private static func streamHop(
        url: URL,
        headers: [String: String],
        range: String?,
        method: String,
        maxBytes: Int,
        connectHost: String?,
        onHead: @escaping (StreamHead) -> Bool,
        onBody: @escaping (Data) -> Void
    ) -> StreamHopOutcome {
        guard let host = url.host, !host.isEmpty else {
            return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP host 缺失")
        }
        let portValue = url.port ?? 80
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: portValue)) else {
            return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 端口无效")
        }
        var path = url.path
        if path.isEmpty { path = "/" }
        var target = path
        if let query = url.query, !query.isEmpty { target += "?" + query }

        var lines: [String] = []
        lines.append("\(method) \(target) HTTP/1.1")
        lines.append("Host: \(portValue == 80 ? host : "\(host):\(portValue)")")
        lines.append("Connection: close")
        for (field, value) in headers where !field.isEmpty && !value.isEmpty {
            let lower = field.lowercased()
            if lower == "host" || lower == "connection" || lower == "content-length"
                || lower == "range" || lower == "accept-encoding" {
                continue
            }
            lines.append("\(field): \(value)")
        }
        lines.append("Accept-Encoding: identity")
        if let range, !range.isEmpty {
            lines.append("Range: \(range)")
        }
        lines.append("")
        lines.append("")
        guard let requestData = lines.joined(separator: "\r\n").data(using: .utf8) else {
            return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 请求编码失败")
        }

        let endpointHost = connectHost ?? host
        let connection = NWConnection(host: NWEndpoint.Host(endpointHost), port: port, using: .tcp)
        let stateQueue = DispatchQueue(label: "mom.huangguo.stream.state")
        var stateSettled = false
        var ready = false
        var stateError: String?
        let readySemaphore = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { state in
            stateQueue.async {
                guard !stateSettled else { return }
                switch state {
                case .ready:
                    stateSettled = true
                    ready = true
                    readySemaphore.signal()
                case .failed(let error):
                    stateSettled = true
                    stateError = "连接失败: \(error.localizedDescription)"
                    readySemaphore.signal()
                case .waiting(let error):
                    stateError = "连接等待: \(error.localizedDescription)"
                default:
                    break
                }
            }
        }
        connection.start(queue: ioQueue)
        if readySemaphore.wait(timeout: .now() + 2) == .timedOut {
            connection.cancel()
            return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 连接超时 host=\(host) ip=\(endpointHost)")
        }
        guard ready else {
            connection.cancel()
            return StreamHopOutcome(ok: false, connectedIP: connectHost, error: stateError ?? "黄果流式 HTTP 连接失败 host=\(host) ip=\(endpointHost)")
        }
        defer { connection.cancel() }

        let sendSemaphore = DispatchSemaphore(value: 0)
        var sendError: String?
        connection.send(content: requestData, completion: .contentProcessed { error in
            if let error { sendError = "发送失败: \(error.localizedDescription)" }
            sendSemaphore.signal()
        })
        if sendSemaphore.wait(timeout: .now() + 10) == .timedOut {
            return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 请求发送超时")
        }
        if let sendError {
            return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP \(sendError)")
        }

        var buffer = Data()
        var headerParsed = false
        var status = 0
        var responseHeaders: [String: String] = [:]
        var contentType = ""
        var expectedLength: Int?
        var isChunked = false
        var receivedBody = 0
        var headSent = false
        var firstBodyChecked = false

        func processBody(_ incoming: Data) -> (complete: Bool, error: String?) {
            var piece = incoming
            if let expected = expectedLength {
                let remaining = expected - receivedBody
                if remaining <= 0 { return (true, nil) }
                if piece.count > remaining { piece = piece.prefix(remaining) }
            }
            if piece.isEmpty {
                return (expectedLength == 0, nil)
            }
            if !firstBodyChecked {
                let text = String(data: piece.prefix(32), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased() ?? ""
                if text.hasPrefix("<!doctype html") || text.hasPrefix("<html") || text.hasPrefix("<head") || text.hasPrefix("<body") {
                    return (false, "黄果流式 HTTP 返回拦截页/HTML")
                }
                if !headSent {
                    let ok = onHead(StreamHead(status: status, headers: responseHeaders, contentType: contentType, connectedIP: connectHost))
                    if !ok { return (false, "黄果流式回调拒绝响应头") }
                    headSent = true
                }
                firstBodyChecked = true
            }
            receivedBody += piece.count
            if receivedBody > maxBytes {
                return (false, "黄果流式响应体超过上限")
            }
            onBody(piece)
            if let expected = expectedLength, receivedBody >= expected {
                return (true, nil)
            }
            return (false, nil)
        }

        while true {
            let receiveSemaphore = DispatchSemaphore(value: 0)
            var chunk: Data?
            var isComplete = false
            var errorText: String?
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
                if let data, !data.isEmpty { chunk = data }
                isComplete = complete
                if let error { errorText = error.localizedDescription }
                receiveSemaphore.signal()
            }
            if receiveSemaphore.wait(timeout: .now() + 20) == .timedOut {
                return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 读取超时")
            }
            if !headerParsed {
                if let chunk { buffer.append(chunk) }
                if buffer.count > 128 * 1024 && buffer.range(of: Data("\r\n\r\n".utf8)) == nil {
                    return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 响应头过大")
                }
                guard let headerRange = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                    if isComplete || errorText != nil {
                        return StreamHopOutcome(ok: false, connectedIP: connectHost, error: errorText.map { "读取失败: \($0)" } ?? "黄果流式 HTTP 响应不完整")
                    }
                    continue
                }
                let headData = buffer.subdata(in: buffer.startIndex..<headerRange.lowerBound)
                guard let headText = String(data: headData, encoding: .isoLatin1) else {
                    return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 响应头解码失败")
                }
                let headLines = headText.components(separatedBy: "\r\n")
                guard let statusLine = headLines.first else {
                    return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 状态行缺失")
                }
                let statusParts = statusLine.split(separator: " ", maxSplits: 2).map(String.init)
                guard statusParts.count >= 2, let parsedStatus = Int(statusParts[1]) else {
                    return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 状态行非法")
                }
                status = parsedStatus
                for line in headLines.dropFirst() {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let field = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if !field.isEmpty { responseHeaders[field] = value }
                }
                contentType = responseHeaders["content-type"] ?? ""
                let lowerType = contentType.lowercased()
                if lowerType.contains("text/html") || lowerType.contains("application/xhtml") {
                    return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 返回 text/html status=\(status)")
                }
                guard (200...299).contains(status) else {
                    return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 上游状态异常 status=\(status)")
                }
                isChunked = responseHeaders["transfer-encoding"]?.lowercased().contains("chunked") == true
                if !isChunked, let lengthText = responseHeaders["content-length"], let length = Int(lengthText) {
                    guard length >= 0, length <= maxBytes else {
                        return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP Content-Length 非法")
                    }
                    expectedLength = length
                }
                let leftover = buffer.subdata(in: headerRange.upperBound..<buffer.endIndex)
                buffer = Data()
                headerParsed = true
                if !leftover.isEmpty {
                    let processed = processBody(leftover)
                    if let error = processed.error {
                        return StreamHopOutcome(ok: false, connectedIP: connectHost, error: error)
                    }
                    if processed.complete {
                        if !headSent, let expected = expectedLength, expected == 0 {
                            _ = onHead(StreamHead(status: status, headers: responseHeaders, contentType: contentType, connectedIP: connectHost))
                        }
                        return StreamHopOutcome(ok: true, connectedIP: connectHost, error: nil)
                    }
                }
                if isComplete || errorText != nil {
                    if !firstBodyChecked {
                        if !headSent {
                            _ = onHead(StreamHead(status: status, headers: responseHeaders, contentType: contentType, connectedIP: connectHost))
                            headSent = true
                        }
                        return StreamHopOutcome(ok: true, connectedIP: connectHost, error: nil)
                    }
                    return StreamHopOutcome(ok: true, connectedIP: connectHost, error: nil)
                }
                continue
            }
            if let chunk, !chunk.isEmpty {
                let processed = processBody(chunk)
                if let error = processed.error {
                    return StreamHopOutcome(ok: false, connectedIP: connectHost, error: error)
                }
                if processed.complete {
                    return StreamHopOutcome(ok: true, connectedIP: connectHost, error: nil)
                }
            }
            if isComplete || errorText != nil {
                if let expected = expectedLength, receivedBody < expected {
                    return StreamHopOutcome(ok: false, connectedIP: connectHost, error: "黄果流式 HTTP 响应提前结束 \(receivedBody)/\(expected)")
                }
                if !firstBodyChecked {
                    if !headSent {
                        _ = onHead(StreamHead(status: status, headers: responseHeaders, contentType: contentType, connectedIP: connectHost))
                    }
                }
                return StreamHopOutcome(ok: true, connectedIP: connectHost, error: nil)
            }
        }
    }

}