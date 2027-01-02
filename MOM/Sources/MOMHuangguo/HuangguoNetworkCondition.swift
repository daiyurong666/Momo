import Foundation
import Network
import CFNetwork

/// 5.1 `PeachNetworkConditionClassifier` 的系统代理判活子集。
/// iOS 只暴露 HTTP 系统代理键；HTTPS/SOCKS 键在 iOS SDK 标记为不可用。
/// 这里只做「系统代理是否配置 + TCP 是否可达」两件事，用来把笼统的 cannotConnect
/// 细分为「代理不可用」与「代理节点失效」；不做完整的环境级弹窗。
enum HGNetworkCondition {
    struct ProxyEndpoint {
        let host: String
        let port: UInt16
        let kind: String
    }

    static func activeSystemProxy() -> ProxyEndpoint? {
        guard let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let settings = raw as? [String: Any] else { return nil }
        let enabled = (settings[kCFNetworkProxiesHTTPEnable as String] as? NSNumber)?.intValue ?? 0
        guard enabled != 0 else { return nil }
        let host = (settings[kCFNetworkProxiesHTTPProxy as String] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let port = (settings[kCFNetworkProxiesHTTPPort as String] as? NSNumber)?.intValue ?? 0
        guard !host.isEmpty, port > 0, port <= 65_535 else { return nil }
        return ProxyEndpoint(host: host, port: UInt16(port), kind: "HTTP")
    }

    static func probe(_ proxy: ProxyEndpoint, timeout: TimeInterval = 1.5) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: proxy.port) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(proxy.host), port: port, using: .tcp)
        let queue = DispatchQueue(label: "mom.huangguo.proxy.probe")

        return await withCheckedContinuation { continuation in
            let gate = ProbeGate(connection: connection, continuation: continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.finish(true)
                case .failed, .cancelled:
                    gate.finish(false)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                gate.finish(false)
            }
        }
    }

    /// 只细化传输层失败；HTTP 4xx/5xx、离线、DNS、TLS 等保持原分类。
    static func refine(_ failure: HGPlaybackFailure) async -> HGPlaybackFailure {
        switch failure {
        case .cannotConnect, .timeout, .connectionLost:
            break
        default:
            return failure
        }
        guard let proxy = activeSystemProxy() else { return failure }
        let reachable = await probe(proxy)
        if !reachable {
            return .proxyUnavailable
        }
        if case .cannotConnect = failure {
            return .proxyNodeFailure
        }
        return failure
    }
}

private final class ProbeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let connection: NWConnection
    private let continuation: CheckedContinuation<Bool, Never>

    init(connection: NWConnection, continuation: CheckedContinuation<Bool, Never>) {
        self.connection = connection
        self.continuation = continuation
    }

    func finish(_ value: Bool) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        connection.cancel()
        continuation.resume(returning: value)
    }
}