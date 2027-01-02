import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct RealProbeMain {
    static func main() async {
        var failures = 0
        let proxy = ProcessInfo.processInfo.environment["MOM_PROBE_PROXY"] ?? ""
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config)
        let jar = PeachHTTPCookieJar()
        let throttle = PeachDomainThrottle(configuration: .init(
            startDelay: 0,
            maxDelay: 5,
            targetConcurrency: 1,
            blockBackoffFactor: 2,
            minimumBlockBackoff: 0.5,
            maxRetryAfter: 5
        ))
        let proxyPool: PeachProxyPool?
        if proxy.isEmpty {
            proxyPool = nil
        } else if let pool = PeachProxyPool(urlStrings: ["http://\(proxy)"], failureCooldown: 5, failureThreshold: 1) {
            proxyPool = pool
        } else {
            print("  [FAIL] 无法解析代理地址 \(proxy)")
            exit(1)
        }
        let client = PeachHTTPClient(
            session: session,
            jar: jar,
            throttle: throttle,
            configuration: .init(maxAttempts: 2, maxResponseBytes: 32 * 1024 * 1024, responseCacheEnabled: false),
            proxyPool: proxyPool
        )
        print("== MOM PeachHTTPClient 真网探针（proxy=\(proxy.isEmpty ? "直连" : "代理池 \(proxy)")）==")
        let probes: [(String, String)] = [
            ("example.com", "https://example.com/"),
            ("javranking.cc", "https://javranking.cc/zh-hans/"),
            ("httpbin.org", "https://httpbin.org/html"),
        ]
        var passed = 0
        for (name, url) in probes {
            let started = ProcessInfo.processInfo.systemUptime
            do {
                let response = try await client.fetch(urlString: url, timeout: 20, allowBrowserFallback: false)
                let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                let text = response.text
                let lower = text.lowercased()
                let contentOK: Bool
                switch name {
                case "example.com": contentOK = lower.contains("example domain")
                case "javranking.cc": contentOK = lower.contains("javranking") && text.count > 2000
                default: contentOK = lower.contains("herman melville") && text.count > 500
                }
                let ok = response.statusCode == 200 && contentOK && !text.isEmpty
                if ok { passed += 1 } else { failures += 1 }
                print("  [\(ok ? "PASS" : "FAIL")] \(name) status=\(response.statusCode) bytes=\(response.data.count) chars=\(text.count) encoding=\(response.encoding) retry=\(response.retryCount) \(ms)ms")
                if let proxyPool {
                    let s = proxyPool.snapshot().first
                    print("    pool-after: uses=\(s?.uses ?? -1) successes=\(s?.successes ?? -1) failures=\(s?.failures ?? -1) cooling=\(s?.isCoolingDown ?? false)")
                }
            } catch {
                failures += 1
                print("  [FAIL] \(name) error=\(error.localizedDescription)")
            }
        }
        if let proxyPool {
            let snapshots = proxyPool.snapshot()
            let uses = snapshots.reduce(0) { $0 + $1.uses }
            let successes = snapshots.reduce(0) { $0 + $1.successes }
            let failed = snapshots.reduce(0) { $0 + $1.failures }
            print("  proxyPool: endpoints=\(snapshots.count) uses=\(uses) successes=\(successes) failures=\(failed) names=\(snapshots.map(\.endpoint.displayName).joined(separator: ","))")
            if uses < probes.count || successes < passed { failures += 1 }
        }
        print("  cookies=\(jar.allCookies().count)")
        for line in FetchSimLog.shared.recent { print("  log: \(line)") }
        print("real_probe: passed=\(passed)/\(probes.count) failures=\(failures)")
        exit(failures == 0 ? 0 : 1)
    }
}