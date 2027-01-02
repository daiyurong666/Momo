import Foundation
import Network
import Security
import MOMSecurity

/// hub 的 DoH + 固定 IP TLS 回源通道。
///
/// 解决移动网络常见的两类问题：
/// - 系统 DNS 被劫持到不可达/错误的 IP（表现为超时或 TLS 失败）；
/// - URLSession 无法在保留 SNI/Host 的同时指定连接 IP。
///
/// 这里先用阿里/腾讯 DoH 拿到真实 IP，再用 Network.framework 直接向该 IP 建 TLS，
/// 同时把 TLS server_name 设为原域名，保证 Host/SNI/证书校验都正确。
struct HubPinnedTLSResponse {
    let status: Int
    let headers: [String: String]
    let body: Data
    let finalURL: URL
    let connectedIP: String
}

final class HubPinnedTLS {
    private static let queue = DispatchQueue(label: "mom.hub.pinned-tls", qos: .userInitiated, attributes: .concurrent)

    static func get(
        url: URL,
        headers: [String: String],
        range: String?,
        timeout: TimeInterval = 6,
        maxBytes: Int = 64 * 1024 * 1024,
        completion: @escaping (HubPinnedTLSResponse?) -> Void
    ) {
        queue.async {
            let result = perform(url: url, headers: headers, range: range, timeout: timeout, maxBytes: maxBytes)
            completion(result)
        }
    }

    private static func perform(
        url: URL,
        headers: [String: String],
        range: String?,
        timeout: TimeInterval,
        maxBytes: Int
    ) -> HubPinnedTLSResponse? {
        var current = url
        let currentHeaders = headers
        let deadline = Date().addingTimeInterval(timeout)
        for _ in 0..<5 {
            guard let scheme = current.scheme?.lowercased(), scheme == "https",
                  let host = current.host, !host.isEmpty else { return nil }
            let port = current.port ?? 443
            var ips = HubDoH.resolveSync(host, timeout: 2.4)
            if let working = HubDoH.workingIP(for: host) {
                ips.removeAll { $0 == working }
                ips.insert(working, at: 0)
            }
            if ips.isEmpty { return nil }
            var lastError: String?
            var redirectTarget: URL?
            var response: HubPinnedTLSResponse?
            for ip in ips.prefix(4) {
                let remaining = deadline.timeIntervalSinceNow
                if remaining < 0.4 { break }
                let attempt = requestOnce(
                    url: current, host: host, port: port, ip: ip,
                    headers: currentHeaders, range: range,
                    timeout: min(remaining, 4.2), maxBytes: maxBytes
                )
                guard let result = attempt.response else {
                    lastError = attempt.error
                    HubLog.write("Hub TLS 候选失败 host=\(host) ip=\(ip) detail=\(attempt.error ?? "-")")
                    continue
                }
                if [301, 302, 303, 307, 308].contains(result.status),
                   let location = result.headers["location"],
                   let next = URL(string: location, relativeTo: current)?.absoluteURL {
                    HubDoH.markWorking(host: host, ip: ip)
                    redirectTarget = next
                    break
                }
                if (200...299).contains(result.status) {
                    HubDoH.markWorking(host: host, ip: ip)
                    response = result
                    break
                }
                // 拿到明确的 HTTP 错误响应时保留最后结果，避免把 404 误判为网络失败。
                lastError = "HTTP \(result.status)"
                response = result
                break
            }
            if let redirectTarget {
                current = redirectTarget
                continue
            }
            if let response { return response }
            HubLog.write("Hub TLS 全部候选失败 host=\(host) detail=\(lastError ?? "unknown")")
            return nil
        }
        return nil
    }

    private static func requestOnce(
        url: URL,
        host: String,
        port: Int,
        ip: String,
        headers: [String: String],
        range: String?,
        timeout: TimeInterval,
        maxBytes: Int
    ) -> (response: HubPinnedTLSResponse?, error: String?) {
        let tls = NWProtocolTLS.Options()
        let security = tls.securityProtocolOptions
        sec_protocol_options_set_tls_server_name(security, host)
        sec_protocol_options_set_peer_authentication_required(security, true)
        sec_protocol_options_add_tls_application_protocol(security, "http/1.1")
        let verifyQueue = DispatchQueue(label: "mom.hub.tls.verify", qos: .userInitiated)
        sec_protocol_options_set_verify_block(security, { _, secTrust, complete in
            let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
            switch MOMTrustPolicy.evaluate(trust, host: host) {
            case .trusted:
                complete(true)
            case .intercepted:
                MOMCaptureGuard.shared.reportInterception(host: host, detail: "Hub TLS 证书链未命中内置固定锚点")
                complete(false)
            case .failed:
                complete(false)
            }
        }, verifyQueue)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.allowLocalEndpointReuse = true
        guard let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return (nil, "bad port")
        }
        let connection = NWConnection(host: NWEndpoint.Host(ip), port: endpointPort, using: parameters)
        let ioQueue = DispatchQueue(label: "mom.hub.pinned-tls.io.\(UUID().uuidString)", qos: .userInitiated)
        let ready = DispatchSemaphore(value: 0)
        var readyFailed = false
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                ready.signal()
            case .failed, .cancelled:
                readyFailed = true
                ready.signal()
            default:
                break
            }
        }
        connection.start(queue: ioQueue)
        if ready.wait(timeout: .now() + min(4, timeout)) == .timedOut {
            connection.cancel()
            return (nil, "connect timeout")
        }
        if readyFailed { connection.cancel(); return (nil, "connect failed") }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var target = components?.percentEncodedPath ?? "/"
        if target.isEmpty { target = "/" }
        if let query = components?.percentEncodedQuery, !query.isEmpty { target += "?" + query }

        var fields: [String: String] = [:]
        for (key, value) in headers {
            let lower = key.lowercased()
            if ["host", "connection", "content-length", "accept-encoding"].contains(lower) { continue }
            fields[key] = value
        }
        fields["Host"] = port == 443 ? host : "\(host):\(port)"
        fields["Connection"] = "close"
        fields["Accept-Encoding"] = "identity"
        if fields.keys.first(where: { $0.lowercased() == "accept" }) == nil { fields["Accept"] = "*/*" }
        if fields.keys.first(where: { $0.lowercased() == "user-agent" }) == nil {
            fields["User-Agent"] = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
        }
        if let range, !range.isEmpty {
            fields["Range"] = range
        }
        var requestText = "GET \(target) HTTP/1.1\r\n"
        for key in fields.keys.sorted() { requestText += "\(key): \(fields[key]!)\r\n" }
        requestText += "\r\n"
        let sent = DispatchSemaphore(value: 0)
        connection.send(content: Data(requestText.utf8), completion: .contentProcessed { _ in sent.signal() })
        if sent.wait(timeout: .now() + 2) == .timedOut {
            connection.cancel()
            return (nil, "send timeout")
        }

        var buffer = Data()
        let finished = DispatchSemaphore(value: 0)
        var receiveError: String?
        var tooLarge = false
        func receiveMore() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
                if let data, !data.isEmpty {
                    buffer.append(data)
                    if buffer.count > maxBytes { tooLarge = true }
                }
                if complete || error != nil || tooLarge {
                    if let error { receiveError = error.localizedDescription }
                    finished.signal()
                    return
                }
                receiveMore()
            }
        }
        receiveMore()
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            connection.cancel()
            return (nil, "read timeout")
        }
        connection.cancel()
        if tooLarge { return (nil, "response too large") }
        if buffer.isEmpty { return (nil, receiveError ?? "empty response") }

        guard let split = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            return (nil, receiveError ?? "invalid response")
        }
        let headData = buffer.subdata(in: 0..<split.lowerBound)
        var body = buffer.subdata(in: split.upperBound..<buffer.count)
        guard let headText = String(data: headData, encoding: .isoLatin1) else { return (nil, "head decode failed") }
        let lines = headText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else { return (nil, "missing status") }
        let statusParts = statusLine.split(separator: " ", omittingEmptySubsequences: true)
        guard statusParts.count >= 2, let status = Int(statusParts[1]) else { return (nil, "bad status") }
        var responseHeaders: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            responseHeaders[name] = value
        }
        if responseHeaders["transfer-encoding"]?.lowercased().contains("chunked") == true {
            body = decodeChunked(body) ?? body
        } else if let lengthText = responseHeaders["content-length"], let length = Int(lengthText), body.count > length {
            body = body.prefix(length)
        }
        return (HubPinnedTLSResponse(status: status, headers: responseHeaders, body: body, finalURL: url, connectedIP: ip), nil)
    }

    private static func decodeChunked(_ data: Data) -> Data? {
        var output = Data()
        var index = data.startIndex
        while index < data.endIndex {
            guard let lineEnd = data[index...].range(of: Data("\r\n".utf8)) else { break }
            let line = String(data: data[index..<lineEnd.lowerBound], encoding: .ascii) ?? ""
            let sizeText = line.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let size = Int(sizeText, radix: 16) else { return output.isEmpty ? nil : output }
            index = lineEnd.upperBound
            if size == 0 { break }
            let end = data.index(index, offsetBy: size, limitedBy: data.endIndex) ?? data.endIndex
            output.append(data[index..<end])
            index = end
            if data[index...].starts(with: Data("\r\n".utf8)) {
                index = data.index(index, offsetBy: 2)
            }
        }
        return output
    }
}
