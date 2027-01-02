import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct Real50ProbeMain {
    static func regexGroups(_ pattern: String, in text: String, options: NSRegularExpression.Options = [.caseInsensitive]) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (0..<match.numberOfRanges).map { index in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
        }
    }

    static func main() async {
        var failures = 0
        var checks = 0
        func expect(_ condition: Bool, _ name: String, _ detail: String = "") {
            checks += 1
            if !condition { failures += 1; print("  [FAIL] \(name)\(detail.isEmpty ? "" : " ← \(detail)")") }
            else { print("  [PASS] \(name)\(detail.isEmpty ? "" : " (\(detail))")") }
        }
        let proxy = ProcessInfo.processInfo.environment["MOM_PROBE_PROXY"] ?? "127.0.0.1:17890"
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.httpShouldSetCookies = false
        sessionConfig.httpCookieStorage = nil
        sessionConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        sessionConfig.timeoutIntervalForRequest = 25
        let session = URLSession(configuration: sessionConfig)
        let jar = PeachHTTPCookieJar()
        let throttle = PeachDomainThrottle(configuration: .init(startDelay: 0, maxDelay: 5, targetConcurrency: 1, blockBackoffFactor: 2, minimumBlockBackoff: 0.5, maxRetryAfter: 5))
        let proxyPool = PeachProxyPool(urlStrings: ["http://\(proxy)"], failureCooldown: 5, failureThreshold: 1, strategy: .stickyByDomain(ttl: 60))
        let client = PeachHTTPClient(
            session: session, jar: jar, throttle: throttle,
            configuration: .init(maxAttempts: 2, maxResponseBytes: 32 * 1024 * 1024, responseCacheEnabled: false),
            proxyPool: proxyPool
        )
        print("== MOM 真网随机 50 条真实资源探针：分类列表 → 详情 → 封面（PeachHTTPClient + PeachLinkExtractor）==")
        let listingURL = "https://javarchive.com/"
        var links: [String] = []
        do {
            let listing = try await client.fetch(urlString: listingURL, timeout: 25, allowBrowserFallback: false)
            let config = PeachLinkExtractorConfiguration(
                allowPatterns: ["^https://javarchive\\.com/[0-9]+-[^/?#]+\\.html(?:\\?.*)?$"],
                allowDomains: ["javarchive.com"], maxLinks: 500
            )
            links = PeachLinkExtractor.extract(from: listing.text, baseURL: listing.finalURL ?? URL(string: listingURL), configuration: config)
            print("  listing: status=\(listing.statusCode) bytes=\(listing.data.count) links=\(links.count)")
        } catch { print("  listing error: \(error.localizedDescription)") }
        expect(links.count >= 50, "真站分类/列表页解析出至少 50 条真实资源链接", "links=\(links.count)")
        guard links.count >= 50 else { print("real_50_probe: checks=\(checks) failures=\(failures + 1)"); exit(1) }

        // 只保留资源详情页（-pn.html），排除 /4-av-censored-cn.html 这类分类页；再随机打乱取前 50 条
        let detailLinks = links.filter { $0.hasSuffix("-pn.html") }
        print("  detail links after filter: \(detailLinks.count)")
        expect(detailLinks.count >= 50, "过滤分类页后仍有至少 50 条资源详情链接", "count=\(detailLinks.count)")
        let chosen = Array(detailLinks.shuffled().prefix(50))
        var detailOK = 0, coverOK = 0
        var detailTimes: [Int] = [], coverTimes: [Int] = []
        let coverPatterns = [
            "<div[^>]*class=\"[^\"]*fisrst_sc[^\"]*\"[^>]*>[\\s\\S]*?<img[^>]*src=\"([^\"]+)\"",
            "<img[^>]*itemprop=\"image\"[^>]*src=\"([^\"]+)\"",
            "<img[^>]*src=\"([^\"]+)\"[^>]*itemprop=\"image\"",
            "<meta[^>]+property=\"og:image\"[^>]+content=\"([^\"]+)\"",
            "<meta[^>]+content=\"([^\"]+)\"[^>]+property=\"og:image\"",
            "<img[^>]*data-src=\"([^\"]+)\"",
            "<img[^>]*src=\"(https?://[^\"]*javstore[^\"]*)\"",
            "<img[^>]*src=\"(//[^\"]*javstore[^\"]*)\"",
        ]
        for (index, link) in chosen.enumerated() {
            do {
                let t0 = ProcessInfo.processInfo.systemUptime
                let detail = try await client.fetch(urlString: link, timeout: 25, allowBrowserFallback: false)
                let detailMs = Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)
                detailTimes.append(detailMs)
                guard detail.statusCode == 200 && detail.text.count > 500 else {
                    print("  [item \(index + 1)] detail bad status=\(detail.statusCode) chars=\(detail.text.count)")
                    continue
                }
                detailOK += 1
                var covers: [String] = []
                for pattern in coverPatterns {
                    for group in regexGroups(pattern, in: detail.text) where group.count > 1 {
                        let value = group[1]
                        if !value.isEmpty && !covers.contains(value) { covers.append(value) }
                    }
                }
                guard var coverURL = covers.first else {
                    print("  [item \(index + 1)] no cover url=\(link)")
                    continue
                }
                if coverURL.hasPrefix("//") { coverURL = "https:" + coverURL }
                let c0 = ProcessInfo.processInfo.systemUptime
                let cover = try await client.fetch(urlString: coverURL, timeout: 25, allowBrowserFallback: false)
                let coverMs = Int((ProcessInfo.processInfo.systemUptime - c0) * 1000)
                coverTimes.append(coverMs)
                if cover.statusCode == 200 && cover.data.count > 1000 {
                    coverOK += 1
                } else {
                    print("  [item \(index + 1)] cover bad status=\(cover.statusCode) bytes=\(cover.data.count)")
                }
                if (index + 1) % 10 == 0 { print("  progress \(index + 1)/50 detailOK=\(detailOK) coverOK=\(coverOK)") }
            } catch {
                print("  [item \(index + 1)] error=\(error.localizedDescription) url=\(link)")
            }
        }
        func median(_ values: [Int]) -> Int {
            guard !values.isEmpty else { return -1 }
            let sorted = values.sorted(); return sorted[sorted.count / 2]
        }
        print("  detail: ok=\(detailOK)/50 median=\(median(detailTimes))ms max=\(detailTimes.max() ?? -1)ms")
        print("  cover: ok=\(coverOK)/50 median=\(median(coverTimes))ms max=\(coverTimes.max() ?? -1)ms")
        if let s = proxyPool?.snapshot().first { print("  pool: uses=\(s.uses) successes=\(s.successes) failures=\(s.failures)") }
        expect(detailOK == 50, "随机 50 条资源详情页 200 且正文有效", "ok=\(detailOK)/50")
        expect(coverOK == 50, "随机 50 条资源封面图 200 且非空", "ok=\(coverOK)/50")
        print("real_50_probe: checks=\(checks) failures=\(failures)")
        exit(failures == 0 ? 0 : 1)
    }
}
