import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - 小型测试辅助

var totalChecks = 0
var failures: [String] = []

func expect(_ condition: Bool, _ name: String, _ detail: String = "") {
    totalChecks += 1
    if !condition {
        let line = detail.isEmpty ? name : "\(name) ← \(detail)"
        failures.append(line)
        print("  [FAIL] \(line)")
    }
}

func section(_ title: String) { print("── \(title) ──") }

func approx(_ a: Double, _ b: Double, _ eps: Double = 0.001) -> Bool { abs(a - b) <= eps }

func makeTempDirectory(_ label: String) -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("mom-crawl-sim-\(label)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func makeResponse(_ request: PeachSpiderRequest, status: Int = 200, xml: String) -> PeachSpiderResponse {
    PeachSpiderResponse(request: request, finalURL: URL(string: request.urlString), statusCode: status, headers: ["Content-Type": "application/xml"], data: Data(xml.utf8), text: xml)
}

func makeResponse(_ request: PeachSpiderRequest, status: Int = 200, text: String) -> PeachSpiderResponse {
    PeachSpiderResponse(request: request, finalURL: URL(string: request.urlString), statusCode: status, headers: ["Content-Type": "text/csv"], data: Data(text.utf8), text: text)
}

func makeResponse(_ request: PeachSpiderRequest, status: Int = 200, html: String, headers: [String: String] = [:], fromCache: Bool = false) -> PeachSpiderResponse {
    PeachSpiderResponse(
        request: request,
        finalURL: URL(string: request.urlString),
        statusCode: status,
        headers: headers,
        data: Data(html.utf8),
        text: html,
        usedBrowserFallback: false,
        fromCache: fromCache,
        retryCount: 0
    )
}

final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Int] = [:]
    private var urls: [String] = []

    func increment(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        let next = (values[key] ?? 0) + 1
        values[key] = next
        return next
    }

    func append(_ url: String) {
        lock.lock(); urls.append(url); lock.unlock()
    }

    func requests() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return urls
    }

    func count(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return values[key] ?? 0
    }
}

// MARK: - Mock 隐身引擎

final class MockStealthEngine: PeachStealthBrowserEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var captured: [PeachBrowserRequest] = []
    private var outcomes: [Result<PeachBrowserSessionResult, Error>]

    init(outcomes: [Result<PeachBrowserSessionResult, Error>]) {
        self.outcomes = outcomes
    }

    private func record(_ request: PeachBrowserRequest) -> Result<PeachBrowserSessionResult, Error>? {
        lock.lock()
        defer { lock.unlock() }
        captured.append(request)
        return outcomes.isEmpty ? nil : outcomes.removeFirst()
    }

    func load(request: PeachBrowserRequest, configuration: PeachBrowserStealthConfiguration) async throws -> PeachBrowserSessionResult {
        guard let outcome = record(request) else { throw PeachBrowserError.message("mock exhausted") }
        return try outcome.get()
    }

    var requests: [PeachBrowserRequest] {
        lock.lock(); defer { lock.unlock() }
        return captured
    }
}

// MARK: - Mock Spider Fetcher

final class MockSpiderFetcher: PeachSpiderFetcher, @unchecked Sendable {
    typealias Handler = @Sendable (PeachSpiderRequest, Bool) async throws -> PeachSpiderResponse
    private let handler: Handler
    private let lock = NSLock()
    private var active = 0
    private var maxActive = 0
    private var requestedURLs: [String] = []
    private var stealthRequested = 0

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    private func begin(_ url: String, stealth: Bool) {
        lock.lock()
        active += 1
        if active > maxActive { maxActive = active }
        requestedURLs.append(url)
        if stealth { stealthRequested += 1 }
        lock.unlock()
    }

    private func end() {
        lock.lock()
        active = max(0, active - 1)
        lock.unlock()
    }

    func fetch(request: PeachSpiderRequest) async throws -> PeachSpiderResponse {
        begin(request.urlString, stealth: false)
        defer { end() }
        return try await handler(request, false)
    }

    func fetchStealth(request: PeachSpiderRequest) async throws -> PeachSpiderResponse {
        begin(request.urlString, stealth: true)
        defer { end() }
        return try await handler(request, true)
    }

    var peakActive: Int {
        lock.lock(); defer { lock.unlock() }
        return maxActive
    }

    var urls: [String] {
        lock.lock(); defer { lock.unlock() }
        return requestedURLs
    }

    var stealthCount: Int {
        lock.lock(); defer { lock.unlock() }
        return stealthRequested
    }
}

func linkParser() -> PeachSpiderParseHandler {
    { response in
        let html = response.text
        var links: [String] = []
        if let regex = try? NSRegularExpression(pattern: "<a[^>]+href=\"([^\"]+)\"", options: [.caseInsensitive]) {
            let ns = html as NSString
            for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
                links.append(ns.substring(with: match.range(at: 1)))
            }
        }
        let title: String
        if let regex = try? NSRegularExpression(pattern: "<title>([^<]*)</title>", options: [.caseInsensitive]),
           let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)),
           match.numberOfRanges > 1 {
            title = (html as NSString).substring(with: match.range(at: 1))
        } else {
            title = ""
        }
        var items: [PeachSpiderExtractedItem] = []
        if !title.isEmpty {
            items.append(PeachSpiderExtractedItem(url: response.finalURL?.absoluteString ?? response.request.urlString, title: title))
        }
        return PeachSpiderParseOutput(items: items, links: links)
    }
}

// MARK: - 主测试

@main
struct CrawlSimMain {
    static func main() async throws {
        // 1. 代理策略 / 粘性 / 覆盖 / 健康探测
        section("1. 代理轮换策略 / 域名粘性 / 显式覆盖 / 健康探测 / 平均延迟")
        do {
            let ep0 = PeachProxyEndpoint(scheme: "http", host: "127.0.0.1", port: 18081)
            let ep1 = PeachProxyEndpoint(scheme: "http", host: "127.0.0.1", port: 18082)
            let ep2 = PeachProxyEndpoint(scheme: "http", host: "127.0.0.1", port: 18083)
            let sticky = PeachProxyPool(endpoints: [ep0, ep1, ep2], strategy: .stickyByDomain(ttl: 60))
            let a1 = sticky.next(forDomain: "a.example", now: 100)
            let a2 = sticky.next(forDomain: "a.example", now: 101)
            let b1 = sticky.next(forDomain: "b.example", now: 101)
            expect(a1 != nil && a2 != nil && a1 == a2, "stickyByDomain 同域名保持代理", "\(String(describing: a1)) vs \(String(describing: a2))")
            expect(b1 != nil && b1 != a1, "stickyByDomain 不同域名独立分配")
            expect(sticky.override(forDomain: "a.example", endpoint: ep2, ttl: 30, now: 101), "显式覆盖设置成功")
            expect(sticky.next(forDomain: "a.example", now: 102) == ep2, "显式覆盖优先于粘性")
            expect(sticky.pinnedEndpoint(forDomain: "a.example", now: 102) == ep2, "pinnedEndpoint 可查询")
            expect(sticky.pinnedEndpoint(forDomain: "a.example", now: 140) == nil, "覆盖 TTL 到期失效")
            sticky.clearOverride(forDomain: "a.example")
            expect(sticky.pinnedEndpoint(forDomain: "a.example", now: 103) == nil, "clearOverride 清除覆盖")

            let rr = PeachProxyPool(endpoints: [ep0, ep1, ep2], strategy: .roundRobin)
            let rrSeq = [rr.next(now: 1), rr.next(now: 1), rr.next(now: 1), rr.next(now: 1)]
            expect(rrSeq == [ep0, ep1, ep2, ep0], "roundRobin 循环轮询", "\(rrSeq.map { $0?.port ?? -1 })")

            let rndA = PeachProxyPool(endpoints: [ep0, ep1, ep2], strategy: .random, randomSeed: 42)
            let rndB = PeachProxyPool(endpoints: [ep0, ep1, ep2], strategy: .random, randomSeed: 42)
            let seqA = (0..<6).map { _ in rndA.next(now: 1) }
            let seqB = (0..<6).map { _ in rndB.next(now: 1) }
            expect(seqA == seqB, "random 固定种子可复现")
            expect(Set(seqA.compactMap { $0?.port }).count >= 2, "random 覆盖多个代理")

            let probePool = PeachProxyPool(endpoints: [ep0, ep1], failureThreshold: 1, strategy: .roundRobin)
            let probe = PeachProxyHealthProbe { endpoint in
                if endpoint.port == 18081 { return (false, 0.5) }
                return (true, 0.1)
            }
            let results = await probe.probeAll(pool: probePool)
            expect(results.count == 2, "健康探测返回全部代理结果")
            let now = ProcessInfo.processInfo.systemUptime
            let snap = probePool.snapshot(now: now)
            expect(snap.first(where: { $0.endpoint == ep0 })?.consecutiveFailures == 1, "不健康探测计入连续失败")
            expect(snap.first(where: { $0.endpoint == ep0 })?.isCoolingDown == true, "失败阈值触发冷却")
            expect((snap.first(where: { $0.endpoint == ep1 })?.averageLatency ?? 0) > 0, "健康探测记录延迟")
            expect(probePool.next(forDomain: nil, now: now) == ep1, "冷却代理被跳过")

            probePool.reset(now: 90)
            probePool.recordSuccess(ep1, latency: 2.0, now: 100)
            probePool.recordSuccess(ep1, latency: 4.0, now: 101)
            let avg = probePool.snapshot(now: 101).first(where: { $0.endpoint == ep1 })?.averageLatency ?? 0
            expect(approx(avg, 2.6, 0.01), "平均延迟 EWMA 生效 (0.7/0.3)", "\(avg)")

            let dir = makeTempDirectory("proxy-load")
            let jsonURL = dir.appendingPathComponent("proxies.json")
            try? Data("{\"proxies\":[\"http://127.0.0.1:19001\",\"http://127.0.0.1:19002\"]}".utf8).write(to: jsonURL)
            let loaded = PeachProxyPool.load(fileURL: jsonURL, environment: [:], strategy: .stickyByDomain(ttl: 30))
            expect(loaded != nil && loaded?.count == 2 && loaded?.rotationStrategy == .stickyByDomain(ttl: 30), "load 支持策略配置与 JSON")
        }

        // 2. robots.txt 动态 UA + Crawl-delay 槽位门
        section("2. robots.txt 动态 UA 分组 / 最长匹配 / Crawl-delay 槽位门")
        do {
            let text = """
            # sample
            User-agent: *
            Disallow: /private/
            Crawl-delay: 2

            User-agent: MomScraper
            Disallow: /mom-only
            Crawl-delay: 5

            User-agent: Googlebot
            Disallow: /
            """
            let policy = PeachRobotsTxt.parse(text)
            expect(policy.sections.count == 3, "保留原始 UA 分组", "\(policy.sections.count)")
            expect(policy.allows(urlString: "https://x.test/public") == true, "默认 * 允许")
            expect(policy.allows(urlString: "https://x.test/private/a") == false, "默认 * 禁止")
            expect(policy.allows(urlString: "https://x.test/private/a", userAgent: "MomScraper/2.0") == true, "动态 UA 匹配 MomScraper 允许")
            expect(policy.allows(urlString: "https://x.test/mom-only/x", userAgent: "MomScraper/2.0") == false, "动态 UA 匹配 MomScraper 禁止")
            expect(policy.allows(urlString: "https://x.test/mom-only/x", userAgent: "OtherBot/1.0") == true, "未知 UA 回退 * 分组")
            expect(policy.allows(urlString: "https://x.test/public", userAgent: "Googlebot/2.1") == false, "Googlebot 分组全禁止")
            expect(approx(policy.effectiveCrawlDelay(), 2), "默认 crawl delay 2s")
            expect(approx(policy.effectiveCrawlDelay(userAgent: "MomScraper/2.0"), 5), "动态 UA crawl delay 5s")
            expect(approx(policy.effectiveCrawlDelay(userAgent: "Googlebot/2.1"), 0), "Googlebot 无延迟")

            let gate = PeachCrawlDelayGate()
            expect(approx(gate.reserve(host: "a.test", delay: 1.5, now: 100), 0), "槽位门首个预约零等待")
            expect(approx(gate.reserve(host: "a.test", delay: 1.5, now: 100), 1.5), "槽位门同域名第二次等待")
            expect(approx(gate.reserve(host: "a.test", delay: 1.5, now: 101.5), 1.5), "槽位门连续预约顺延槽位")
            expect(approx(gate.reserve(host: "b.test", delay: 1.5, now: 100), 0), "槽位门不同域名独立")
            gate.reset(host: "a.test")
            expect(approx(gate.reserve(host: "a.test", delay: 1.5, now: 100.1), 0), "槽位门 reset 后可立即预约")
        }

        // 3. 响应缓存磁盘持久化 / 回放 / 304 / 清理
        section("3. 响应缓存磁盘落盘 / 新实例恢复 / replayOnly / LRU 文件清理")
        do {
            let dir = makeTempDirectory("cache")
            let config = PeachResponseCacheConfiguration(maxEntries: 2, maxBodyBytes: 1024, maxTotalBytes: 4096, defaultTTL: 0, maxTTL: 3600, diskDirectory: dir)
            let cache = PeachHTTPResponseCache(configuration: config)
            let headers = ["Cache-Control": "max-age=60", "Content-Type": "text/plain", "ETag": "\"v1\""]
            cache.store(key: "k1", statusCode: 200, headers: headers, data: Data("hello".utf8), finalURL: URL(string: "https://x.test/1"), text: "hello", encoding: "utf-8")
            let hit = cache.lookup(key: "k1")
            if case .fresh(let entry) = hit {
                expect(entry.text == "hello" && entry.etag == "\"v1\"", "缓存写入并可命中")
            } else { expect(false, "缓存写入并可命中") }
            let filesAfterStore = (try? FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".peachcache") }.count) ?? 0
            expect(filesAfterStore == 1, "缓存落盘文件生成", "\(filesAfterStore)")

            let reloaded = PeachHTTPResponseCache(configuration: config)
            if case .fresh(let entry) = reloaded.lookup(key: "k1") {
                expect(entry.text == "hello", "新实例从磁盘恢复缓存")
            } else { expect(false, "新实例从磁盘恢复缓存") }

            let replayConfig = PeachResponseCacheConfiguration(maxEntries: 2, maxBodyBytes: 1024, maxTotalBytes: 4096, diskDirectory: dir, replayMode: .replayOnly)
            let replayCache = PeachHTTPResponseCache(configuration: replayConfig)
            if case .fresh(let entry) = replayCache.lookup(key: "k1", now: Date(timeIntervalSince1970: 9999999999)) {
                expect(entry.text == "hello", "replayOnly 忽略过期时间回放缓存")
            } else { expect(false, "replayOnly 忽略过期时间回放缓存") }

            do {
                let cache2 = PeachHTTPResponseCache(configuration: PeachResponseCacheConfiguration(maxEntries: 2, maxBodyBytes: 1024, maxTotalBytes: 4096, diskDirectory: dir))
                cache2.store(key: "k2", statusCode: 200, headers: ["Cache-Control": "max-age=60"], data: Data("two".utf8), finalURL: URL(string: "https://x.test/2"), text: "two", encoding: "utf-8")
                cache2.store(key: "k3", statusCode: 200, headers: ["Cache-Control": "max-age=60"], data: Data("three".utf8), finalURL: URL(string: "https://x.test/3"), text: "three", encoding: "utf-8")
                let remaining = (try? FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".peachcache") }.count) ?? 0
                expect(remaining <= 2, "LRU 淘汰同步删除磁盘文件", "\(remaining)")
                if case .miss = cache2.lookup(key: "k1") { expect(true, "LRU 淘汰最旧条目") } else { expect(false, "LRU 淘汰最旧条目") }
                let head = ["Cache-Control": "max-age=60", "ETag": "\"v1\""]
                let old = PeachCachedHTTPResponse(statusCode: 200, headers: head, data: Data("hello".utf8), finalURL: URL(string: "https://x.test/1"), text: "hello", encoding: "utf-8", storedAt: Date(timeIntervalSince1970: 10), expiresAt: Date(timeIntervalSince1970: 20), requiresRevalidation: false, etag: "\"v1\"", lastModified: nil)
                let refreshed = cache2.refreshAfter304(key: "k4", cached: old, mergedHeaders: ["Cache-Control": "max-age=120", "ETag": "\"v2\""], now: Date(timeIntervalSince1970: 100))
                expect(refreshed.etag == "\"v2\"", "304 头合并刷新 ETag")
                if case .fresh(let e) = cache2.lookup(key: "k4", now: Date(timeIntervalSince1970: 110)) { expect(e.etag == "\"v2\"", "304 刷新结果可命中") } else { expect(false, "304 刷新结果可命中") }
                cache2.clear()
                let afterClear = (try? FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".peachcache") }.count) ?? 0
                expect(afterClear == 0 && cache2.stats().entries == 0, "clear 清空内存与磁盘缓存")
            }
        }

        // 4. 自适应选择器自愈
        section("4. 自适应选择器指纹 / 重定位 / findSimilar / 指纹库持久化")
        do {
            let html1 = """
            <html><body><div class="grid">
              <article class="card featured" id="c1"><a class="title" href="/v/1">Alpha Video 第一部</a><span class="meta">2026</span></article>
              <article class="card" id="c2"><a class="title" href="/v/2">Beta Video 第二部</a><span class="meta">2025</span></article>
              <article class="card" id="c3"><a class="title" href="/v/3">Gamma Video 第三部</a><span class="meta">2024</span></article>
            </div></body></html>
            """
            let fp = try? PeachAdaptiveSelector.capture(in: html1, cssSelector: "article#c1 a.title", siteKey: "site.test")
            expect(fp != nil && fp?.tag == "a" && fp?.classes == ["title"] && fp?.text == "Alpha Video 第一部", "捕获元素指纹")
            expect(fp?.attributes["href"] == "/v/1" && fp?.parentTag == "article", "指纹包含属性与父节点")
            if let fp {
                let html2 = """
                <html><body><section class="list">
                  <div class="card-item"><a class="heading" href="/v/1">Alpha Video 第一部</a></div>
                  <div class="card-item"><a class="heading" href="/v/2">Beta Video 第二部</a></div>
                  <div class="card-item"><a class="heading" href="/v/3">Gamma Video 第三部</a></div>
                </section></body></html>
                """
                let relocated = try? PeachAdaptiveSelector.relocate(in: html2, fingerprint: fp, threshold: 0.5, baseURL: URL(string: "https://site.test/"))
                expect(relocated?.href == "https://site.test/v/1", "DOM 变更后基于文本/属性自愈重定位", "\(String(describing: relocated))")
                expect(relocated?.text == "Alpha Video 第一部", "重定位文本正确")
                let similar = (try? PeachAdaptiveSelector.findSimilar(in: html2, fingerprint: fp, threshold: 0.3, limit: 10, baseURL: URL(string: "https://site.test/"))) ?? []
                expect(similar.count >= 3, "findSimilar 找出同类兄弟元素", "\(similar.count)")
                expect(similar.first?.href == "https://site.test/v/1", "findSimilar 按相似度排序")
                expect((try? PeachAdaptiveSelector.relocate(in: "<html><body><p>Nothing here</p></body></html>", fingerprint: fp, threshold: 0.7)) == nil, "阈值为高时不误匹配")

                let storeURL = makeTempDirectory("adaptive").appendingPathComponent("fingerprints.json")
                let store = PeachAdaptiveSelectorStore(fileURL: storeURL)
                store.save(fp, forKey: "site.test:card")
                let reloaded = PeachAdaptiveSelectorStore(fileURL: storeURL)
                expect(reloaded.fingerprint(forKey: "site.test:card") == fp, "自适应指纹库磁盘持久化")
                expect(reloaded.count == 1, "指纹库计数正确")
                reloaded.remove(forKey: "site.test:card")
                expect(reloaded.count == 0, "指纹库删除正确")
            }
        }

        // 5. 浏览器隐身会话
        section("5. 浏览器隐身脚本 / 规则拦截 / 会话 Cookie / 网络记录 / 错误路径")
        do {
            let config = PeachBrowserStealthConfiguration(
                timeout: 3,
                extraBlockedDomains: ["ads.example.test", "doubleclick.net"],
                recordNetwork: true
            )
            let script = PeachStealthScriptBuilder.initScript(configuration: config)
            for marker in ["webdriver", "platform", "hardwareConcurrency", "deviceMemory", "plugins", "chrome", "permissions", "WebGLRenderingContext", "toDataURL", "__momNetwork", "fetch", "XMLHttpRequest"] {
                expect(script.contains(marker), "隐身脚本覆盖 \(marker)")
            }
            expect(script.contains("data-mom-stealth"), "隐身脚本设置 stealth 标记")
            let snapshot = PeachStealthScriptBuilder.snapshotScript()
            expect(snapshot.contains("document.documentElement.outerHTML") && snapshot.contains("__momNetwork"), "快照脚本包含 HTML 与网络记录")
            let domains = PeachStealthScriptBuilder.blockedDomains(configuration: config)
            expect(domains.contains("doubleclick.net") && domains.contains("ads.example.test"), "内置广告域名去重并追加自定义域名", "\(domains)")
            let rulesJSON = PeachStealthScriptBuilder.contentRuleListJSON(configuration: config)
            expect(rulesJSON != nil, "内容规则 JSON 生成")
            if let rulesJSON, let data = rulesJSON.data(using: .utf8), let parsed = try? JSONSerialization.jsonObject(with: data), let rules = parsed as? [[String: Any]] {
                expect(rules.count == domains.count, "规则数量与域名数量一致")
                if let lastRule = rules.last, let trigger = lastRule["trigger"] as? [String: Any], let filter = trigger["url-filter"] as? String {
                    expect(filter.contains("ads") && filter.contains("example") && filter.contains("\\."), "规则包含转义后的自定义域名", filter)
                } else { expect(false, "规则结构可读取") }
            } else { expect(false, "内容规则 JSON 可解析") }
            expect(PeachStealthScriptBuilder.cookieBootstrapScript(cookies: [PeachBrowserCookie(name: "sid", value: "a'b", domain: "x.test")]).contains("sid=a\\'b"), "Cookie 注入脚本转义")

            let cookieStore = PeachBrowserCookieStore()
            cookieStore.absorb([
                PeachBrowserCookie(name: "sid", value: "abc", domain: ".example.test", path: "/", secure: true),
                PeachBrowserCookie(name: "pref", value: "zh", domain: "example.test", path: "/app"),
                PeachBrowserCookie(name: "other", value: "no", domain: "other.test")
            ])
            expect(cookieStore.cookieHeader(for: URL(string: "https://sub.example.test/app/page")!) == "pref=zh; sid=abc", "Cookie 域/路径/安全匹配与排序")
            expect(cookieStore.cookieHeader(for: URL(string: "http://sub.example.test/app/page")!).contains("pref=zh") == true && !cookieStore.cookieHeader(for: URL(string: "http://sub.example.test/app/page")!).contains("sid=abc"), "Secure Cookie 不发送到 HTTP")
            expect(cookieStore.cookieHeader(for: URL(string: "https://other.test/")!) == "other=no", "Cookie 不跨域泄露")

            let first = PeachBrowserSessionResult(
                finalURL: "https://example.test/start",
                statusCode: 200,
                html: "<html><title>Start</title></html>",
                title: "Start",
                cookies: [PeachBrowserCookie(name: "sid", value: "abc", domain: "example.test", secure: true)],
                networkRecords: [PeachBrowserNetworkRecord(url: "https://example.test/api", method: "GET", status: 200, bytes: 12)],
                elapsedMs: 42,
                usedStealthScript: true,
                blockedRuleCount: 5
            )
            let second = PeachBrowserSessionResult(finalURL: "https://example.test/next", statusCode: 200, html: "<html><title>Next</title></html>", title: "Next")
            let mock = MockStealthEngine(outcomes: [.success(first), .success(second)])
            let session = PeachStealthBrowserSession(engine: mock, configuration: config)
            do {
                let r1 = try await session.fetch(urlString: "https://example.test/start")
                expect(r1.statusCode == 200 && r1.text.contains("Start") && r1.usedBrowserFallback, "隐身会话 fetch 转为 PeachHTTPResponse")
                let r2 = try await session.fetch(urlString: "https://example.test/next")
                expect(r2.finalURL?.absoluteString == "https://example.test/next", "第二次响应 finalURL 正确")
                let requests = mock.requests
                expect(requests.count == 2, "引擎收到两次请求")
                let cookieOnSecond = requests.last?.headers["Cookie"] ?? requests.last?.headers["cookie"] ?? ""
                expect(cookieOnSecond.contains("sid=abc"), "会话复用首次 Cookie 到后续请求", "\(requests.last?.headers ?? [:])")
                expect(session.cookieStore.all().count == 1 && session.requestCount == 2, "会话 Cookie 库与请求计数")
            } catch { expect(false, "隐身会话 fetch 异常", "\(error)") }

            let timeoutMock = MockStealthEngine(outcomes: [.failure(PeachBrowserError.timeout)])
            let timeoutSession = PeachStealthBrowserSession(engine: timeoutMock)
            do {
                _ = try await timeoutSession.fetch(urlString: "https://example.test/slow")
                expect(false, "超时应抛错")
            } catch let error as PeachBrowserError {
                expect(error == .timeout, "超时错误透传")
            } catch { expect(false, "超时错误类型", "\(error)") }
            timeoutSession.close()
            expect(timeoutSession.isClosed, "close 标记会话关闭")
            do {
                _ = try await timeoutSession.fetch(urlString: "https://example.test/closed")
                expect(false, "关闭后应拒绝 fetch")
            } catch let error as PeachBrowserError {
                expect(error == .cancelled, "关闭后 fetch 抛 cancelled")
            } catch { expect(false, "关闭后错误类型", "\(error)") }
        }

        // 6. TLS 指纹画像与 ClientHello 编码/解析
        section("6. TLS 指纹画像 / ClientHello 构造解析 / ALPN / 平台限制说明")
        do {
            let chrome = PeachTLSFingerprintBuilder.fingerprint(for: .chrome124)
            let safari = PeachTLSFingerprintBuilder.fingerprint(for: .safari17)
            let firefox = PeachTLSFingerprintBuilder.fingerprint(for: .firefox126)
            expect(chrome.cipherSuitesHex.first == "1301" && chrome.alpnProtocols == ["h2", "http/1.1"], "Chrome 画像首套件与 ALPN")
            expect(chrome.ja3LikeString != safari.ja3LikeString && safari.ja3LikeString != firefox.ja3LikeString, "三套指纹画像互不相同")
            expect(PeachTLSFingerprintBuilder.allFingerprints().count == 3, "allFingerprints 返回三套")
            expect(!chrome.headerOrder.isEmpty && chrome.headerOrder.first == "Host", "请求头顺序画像")
            expect(!PeachTLSFingerprintBuilder.platformLimitation.isEmpty && chrome.appleTransportDescription().contains("ALPN=h2,http/1.1"), "平台限制与系统栈描述")

            for profile in PeachTLSProfile.allCases {
                let fp = PeachTLSFingerprintBuilder.fingerprint(for: profile)
                let record = PeachTLSFingerprintBuilder.clientHelloRecord(profile: profile, serverName: "example.test")
                expect(record.count > 100, "\(profile.rawValue) ClientHello 长度合理")
                let parsed = PeachTLSFingerprintBuilder.parseClientHello(record)
                expect(parsed != nil, "\(profile.rawValue) ClientHello 可解析")
                if let parsed {
                    expect(parsed.legacyVersion == 0x0303, "\(profile.rawValue) legacy version TLS 1.2")
                    expect(parsed.serverName == "example.test", "\(profile.rawValue) SNI 编码正确")
                    expect(parsed.cipherSuites.first == 0x1301, "\(profile.rawValue) 首个 cipher suite 1301")
                    expect(parsed.alpn == ["h2", "http/1.1"], "\(profile.rawValue) ALPN 编码正确")
                    expect(parsed.supportedVersions == [0x0304, 0x0303], "\(profile.rawValue) supported_versions TLS1.3/1.2")
                    expect(parsed.extensionTypes.count == fp.extensionNames.count, "\(profile.rawValue) 扩展数量与画像一致", "\(parsed.extensionTypes.count) vs \(fp.extensionNames.count)")
                    expect(parsed.extensionTypes.first == 0x0000, "\(profile.rawValue) 首扩展为 SNI")
                }
            }
        }

        // 7. Frontier / checkpoint / 文件锁多实例
        section("7. Frontier 持久化队列 / 重试退避 / 过期租约回收 / checkpoint / 多实例竞争")
        do {
            let dir = makeTempDirectory("frontier")
            let frontier = try PeachCrawlFrontier(directoryURL: dir, ownerID: "owner-a", leaseDuration: 1)
            let item1 = try frontier.enqueue(url: "https://x.test/low", priority: 1, maxRetries: 1, availableAt: 0)
            let item2 = try frontier.enqueue(url: "https://x.test/high", priority: 5, maxRetries: 2, availableAt: 0)
            let dup = try frontier.enqueue(url: "https://x.test/high", availableAt: 0)
            expect(item1 != nil && item2 != nil && dup == nil, "入队与去重")
            let first = try frontier.dequeue(now: 100)
            expect(first?.url == "https://x.test/high" && first?.state == .inFlight, "按优先级出队并标记 inFlight")
            let nacked = try frontier.nack(id: first!.id, error: "boom", retryAfter: 5, now: 101)
            expect(nacked?.state == .pending && nacked?.retries == 1 && approx(nacked?.availableAt ?? 0, 106), "nack 重试退避")
            let early = try frontier.dequeue(now: 105)
            expect(early?.url == "https://x.test/low", "未到期重试不提前出队")
            let expired = try frontier.dequeue(now: 107)
            expect(expired?.url == "https://x.test/high" && expired?.retries == 1, "退避到期后重新出队")
            // 模拟其他实例持有租约且过期：frontier2 可回收
            let frontierB = try PeachCrawlFrontier(directoryURL: dir, ownerID: "owner-b", leaseDuration: 1)
            let reclaimed = try frontierB.reclaimExpiredLeases(now: 200)
            expect(reclaimed >= 1, "回收过期 inFlight 租约", "\(reclaimed)")
            let nextByB = try frontierB.dequeue(now: 201)
            expect(nextByB != nil && nextByB?.leaseOwner == "owner-b", "新实例接管过期任务")
            if let nextByB { _ = try frontierB.ack(id: nextByB.id, statusCode: 200) }
            let ck = try frontierB.checkpoint()
            expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("frontier-checkpoint.json").path), "checkpoint 文件写入")
            expect(ck.stats.total == 2 && ck.stats.done >= 1, "checkpoint 统计正确", "\(ck.stats)")

            // 多线程多实例竞争
            let multiDir = makeTempDirectory("frontier-multi")
            let setup = try PeachCrawlFrontier(directoryURL: multiDir)
            for index in 0..<24 {
                _ = try setup.enqueue(url: "https://multi.test/item/\(index)", maxRetries: 0)
            }
            let collector = CounterBox()
            let group = DispatchGroup()
            for worker in 0..<4 {
                DispatchQueue.global(qos: .userInitiated).async {
                    let local = try! PeachCrawlFrontier(directoryURL: multiDir, ownerID: "w\(worker)", leaseDuration: 30)
                    while let item = try! local.dequeue() {
                        _ = try? local.ack(id: item.id, statusCode: 200)
                        collector.append(item.url)
                    }
                    group.leave()
                }
                group.enter()
            }
            group.wait()
            let claimed = collector.requests()
            expect(claimed.count == 24 && Set(claimed).count == 24, "4 实例并发出队无重复无遗漏", "count=\(claimed.count) unique=\(Set(claimed).count)")
            let multiStats = try setup.stats()
            expect(multiStats.done == 24 && multiStats.pending == 0 && multiStats.failed == 0, "多实例全部 ack 完成")
        }

        // 8. Spider 引擎并发 / 深度 / 去重 / 域名过滤
        section("8. Spider 并发调度 / 深度限制 / 去重 / 域名过滤 / 流式事件")
        do {
            let fetcher = MockSpiderFetcher { request, _ in
                try await Task.sleep(nanoseconds: 20_000_000)
                switch request.urlString {
                case "https://site.test/":
                    return makeResponse(request, html: "<title>Home</title><a href=\"/p1\">1</a><a href=\"/p2\">2</a><a href=\"/p1#frag\">dup</a><a href=\"https://other.test/x\">ext</a>")
                case "https://site.test/p1":
                    return makeResponse(request, html: "<title>P1</title><a href=\"/p3\">deep</a>")
                case "https://site.test/p2":
                    return makeResponse(request, html: "<title>P2</title><a href=\"/p1\">dup</a>")
                default:
                    return makeResponse(request, html: "<title>Other</title>")
                }
            }
            let config = PeachSpiderConfiguration(concurrency: 4, maxDepth: 1, maxPages: 20, maxRetries: 0, allowedDomains: ["site.test"])
            let definition = PeachSpiderDefinition(name: "concurrency-test", startURLs: ["https://site.test/"], configuration: config, parse: linkParser())
            let engine = try PeachSpiderEngine(definition: definition, fetcher: fetcher)
            let stream = await engine.events()
            let eventTask = Task { () -> [String] in
                var kinds: [String] = []
                for await event in stream {
                    switch event {
                    case .started: kinds.append("started")
                    case .fetched: kinds.append("fetched")
                    case .item: kinds.append("item")
                    case .linkQueued: kinds.append("link")
                    case .retry: kinds.append("retry")
                    case .blocked: kinds.append("blocked")
                    case .failed: kinds.append("failed")
                    case .skipped: kinds.append("skipped")
                    case .finished: kinds.append("finished")
                    }
                }
                return kinds
            }
            let stats = await engine.run()
            let events = await eventTask.value
            expect(stats.completed == 3 && stats.failed == 0, "首页 + 2 子页完成", "\(stats.completed) failed=\(stats.failed)")
            expect(stats.extractedItems == 3, "解析提取 3 条 item")
            expect(stats.skipped >= 4, "重复/外域/超深度被跳过", "\(stats.skipped)")
            expect(fetcher.urls.count == 3 && Set(fetcher.urls).count == 3, "无重复请求", "\(fetcher.urls)")
            expect(!fetcher.urls.contains("https://other.test/x") && !fetcher.urls.contains("https://site.test/p3"), "域名过滤与深度限制生效")
            expect(fetcher.peakActive >= 2 && fetcher.peakActive <= 4, "并发工作池 2~4 并发", "\(fetcher.peakActive)")
            expect(events.contains("started") && events.contains("fetched") && events.contains("item") && events.contains("skipped") && events.last == "finished", "AsyncStream 事件流完整")
            let items = await engine.extractedItems()
            expect(items.map(\.title).contains("Home") && items.map(\.title).contains("P1"), "item 内容正确")
        }

        // 9. Spider 重试 / 失败上限 / 隐身回退
        section("9. Spider 自动重试 / 失败计数 / 403+CF 隐身回退")
        do {
            let attempts = CounterBox()
            let fetcher = MockSpiderFetcher { request, _ in
                switch request.urlString {
                case "https://retry.test/":
                    return makeResponse(request, html: "<title>Root</title><a href=\"/flaky\">f</a><a href=\"/bad\">b</a>")
                case "https://retry.test/flaky":
                    let count = attempts.increment("flaky")
                    if count == 1 { throw PeachError.message("temporary network error") }
                    return makeResponse(request, html: "<title>Flaky OK</title>")
                default:
                    _ = attempts.increment("bad")
                    throw PeachError.message("always fail")
                }
            }
            let config = PeachSpiderConfiguration(concurrency: 2, maxDepth: 1, maxRetries: 1, allowedDomains: ["retry.test"])
            let engine = try PeachSpiderEngine(definition: PeachSpiderDefinition(name: "retry", startURLs: ["https://retry.test/"], configuration: config, parse: linkParser()), fetcher: fetcher)
            let stats = await engine.run()
            expect(stats.completed == 2 && stats.failed == 1, "重试后成功与耗尽失败统计", "completed=\(stats.completed) failed=\(stats.failed)")
            expect(stats.retries == 2, "两次重试被记录", "\(stats.retries)")
            expect(attempts.count("flaky") == 2, "flaky 命中两次", "\(attempts.count("flaky"))")

            let cfFetcher = MockSpiderFetcher { request, stealth in
                if stealth { return makeResponse(request, html: "<title>Passed</title>") }
                return makeResponse(request, status: 403, html: "<html><body>Just a moment...</body></html>")
            }
            let cfConfig = PeachSpiderConfiguration(concurrency: 1, maxDepth: 0, maxRetries: 0, stealthFallback: true)
            let cfEngine = try PeachSpiderEngine(definition: PeachSpiderDefinition(name: "cf", startURLs: ["https://cf.test/"], configuration: cfConfig, parse: linkParser()), fetcher: cfFetcher)
            let cfStats = await cfEngine.run()
            expect(cfStats.blocked >= 1 && cfStats.stealthRequests == 1 && cfStats.completed == 1 && cfStats.failed == 0, "CF 403 自动切换隐身会话恢复", "\(cfStats)")
            expect(cfFetcher.stealthCount == 1, "mock 记录到隐身请求")

            let noFallbackFetcher = MockSpiderFetcher { request, _ in makeResponse(request, status: 403, html: "Attention Required!") }
            let noFallbackConfig = PeachSpiderConfiguration(concurrency: 1, maxDepth: 0, maxRetries: 0, stealthFallback: false)
            let noFallbackEngine = try PeachSpiderEngine(definition: PeachSpiderDefinition(name: "cf2", startURLs: ["https://cf.test/"], configuration: noFallbackConfig), fetcher: noFallbackFetcher)
            let noFallbackStats = await noFallbackEngine.run()
            expect(noFallbackStats.failed == 1 && noFallbackStats.blocked == 1 && noFallbackStats.stealthRequests == 0, "关闭 stealthFallback 时 blocked 直接失败")
        }

        // 10. Spider 断点续爬 / pause-resume / 导出
        section("10. Spider 持久化 Frontier 断点续爬 / pause-resume / checkpoint / 导出")
        do {
            let crawlDir = makeTempDirectory("spider-crawl")
            let gate = CounterBox()
            let slowFetcher = MockSpiderFetcher { request, _ in
                switch request.urlString {
                case "https://resume.test/start":
                    return makeResponse(request, html: "<title>Start</title><a href=\"/a\">a</a><a href=\"/b\">b</a><a href=\"/c\">c</a>")
                case "https://resume.test/a":
                    try await Task.sleep(nanoseconds: 250_000_000)
                    return makeResponse(request, html: "<title>A Done</title>")
                case "https://resume.test/b":
                    _ = gate.increment("b")
                    try await Task.sleep(nanoseconds: 250_000_000)
                    return makeResponse(request, html: "<title>B Done</title>")
                default:
                    return makeResponse(request, html: "<title>Done</title>")
                }
            }
            let config = PeachSpiderConfiguration(concurrency: 1, maxDepth: 3, maxRetries: 0, allowedDomains: ["resume.test"], leaseDuration: 30)
            let def = PeachSpiderDefinition(name: "resume", startURLs: ["https://resume.test/start"], configuration: config, parse: linkParser())
            let engine1 = try PeachSpiderEngine(definition: def, fetcher: slowFetcher, crawlDirectory: crawlDir)
            let crawlTask = Task { await engine1.run() }
            try? await Task.sleep(nanoseconds: 80_000_000)
            await engine1.pause()
            let pausedStats = await crawlTask.value
            expect(pausedStats.frontierPending >= 1, "暂停后待抓任务留在 Frontier", "pending=\(pausedStats.frontierPending)")
            let frontierAfterPause = try PeachCrawlFrontier(directoryURL: crawlDir)
            let pausedCP = try frontierAfterPause.checkpoint()
            expect(pausedCP.stats.pending >= 1 && pausedCP.stats.done >= 1, "pause 后 checkpoint 可恢复", "\(pausedCP.stats)")

            let fastFetcher = MockSpiderFetcher { request, _ in
                switch request.urlString {
                case "https://resume.test/start": return makeResponse(request, html: "<title>Start</title><a href=\"/a\">a</a><a href=\"/b\">b</a><a href=\"/c\">c</a>")
                case "https://resume.test/a": return makeResponse(request, html: "<title>A Done</title>")
                case "https://resume.test/b": return makeResponse(request, html: "<title>B Done</title>")
                default: return makeResponse(request, html: "<title>C Done</title>")
                }
            }
            let engine2 = try PeachSpiderEngine(definition: def, fetcher: fastFetcher, crawlDirectory: crawlDir)
            await engine2.resume()
            let resumedStats = await engine2.run()
            expect(resumedStats.frontierPending == 0 && resumedStats.frontierFailed == 0, "恢复后续跑完成全部任务", "\(resumedStats)")
            let finalCP = try await engine2.checkpoint()
            expect(finalCP.frontier?.stats.done == 4, "checkpoint 统计 4 条完成", "\(String(describing: finalCP.frontier?.stats))")

            // 导出四种格式
            let items = [
                PeachSpiderExtractedItem(url: "https://resume.test/a", title: "A, \"quoted\"", fields: ["code": "A&B<1>"]),
                PeachSpiderExtractedItem(url: "https://resume.test/b", title: "B", fields: ["code": "B", "extra": "yes"])
            ]
            let exportDir = makeTempDirectory("export")
            let jsonURL = try PeachSpiderExporter.export(items: items, format: .json, name: "resume", directory: exportDir)
            let jsonlURL = try PeachSpiderExporter.export(items: items, format: .jsonl, name: "resume", directory: exportDir)
            let csvURL = try PeachSpiderExporter.export(items: items, format: .csv, name: "resume", directory: exportDir)
            let xmlURL = try PeachSpiderExporter.export(items: items, format: .xml, name: "resume", directory: exportDir)
            expect(FileManager.default.fileExists(atPath: jsonURL.path) && jsonURL.lastPathComponent == "resume.json", "JSON 导出文件")
            let decoded = (try? JSONDecoder().decode([PeachSpiderExtractedItem].self, from: Data(contentsOf: jsonURL))) ?? []
            expect(decoded == items, "JSON 导出往返一致")
            let jsonlText = (try? String(contentsOf: jsonlURL, encoding: .utf8)) ?? ""
            expect(jsonlText.split(separator: "\n").count == 2, "JSONL 每行一条")
            let csvText = (try? String(contentsOf: csvURL, encoding: .utf8)) ?? ""
            expect(csvText.contains("\"A, \"\"quoted\"\"\"") && csvText.contains("url,title,code,extra"), "CSV 转义与列并集")
            let xmlText = (try? String(contentsOf: xmlURL, encoding: .utf8)) ?? ""
            expect(xmlText.contains("<url>https://resume.test/a</url>") && xmlText.contains("A&amp;B&lt;1&gt;") && xmlText.contains("<items>"), "XML 转义导出")
        }

        // 11. Spider 模板与解析器（Crawl / Sitemap / RSS / Atom / CSV / robots sitemap）
        section("11. Spider 模板：CrawlSpider / Sitemap / RSS / Atom / CSV Feed / robots Sitemap")
        do {
            let crawlDef = PeachSpiderTemplates.crawlSpider(
                name: "crawl-template",
                startURLs: ["https://tpl.test/list"],
                configuration: PeachSpiderConfiguration(concurrency: 1, maxDepth: 1, allowedDomains: ["tpl.test"]),
                allowPatterns: ["/item/"],
                allowDomains: ["tpl.test"],
                itemSelector: "div.item",
                titleSelector: "h2",
                fieldSelectors: ["code": "span.code"],
                maxLinks: 10
            )
            let crawlFetcher = MockSpiderFetcher { request, _ in
                switch request.urlString {
                case "https://tpl.test/list":
                    return makeResponse(request, html: "<html><head><title>List</title></head><body><div class='item'><h2>First</h2><span class='code'>C1</span><a href='/item/1'>go</a></div><div class='item'><h2>Second</h2><span class='code'>C2</span><a href='/item/2'>go</a></div><a href='/other/9'>other</a></body></html>")
                case "https://tpl.test/item/1":
                    return makeResponse(request, html: "<html><head><title>Item1</title></head><body><div class='item'><h2>Detail One</h2><span class='code'>D1</span></div></body></html>")
                default:
                    return makeResponse(request, html: "<html><head><title>Item2</title></head><body></body></html>")
                }
            }
            let crawlEngine = try PeachSpiderEngine(definition: crawlDef, fetcher: crawlFetcher)
            let crawlStats = await crawlEngine.run()
            let crawlItems = await crawlEngine.extractedItems()
            expect(crawlStats.completed == 3, "CrawlSpider 跟链抓取 3 页", "\(crawlStats.completed) urls=\(crawlFetcher.urls)")
            expect(crawlItems.contains(where: { $0.title == "First" && $0.fields["code"] == "C1" }), "CrawlSpider itemSelector/title/field 解析")
            expect(!crawlFetcher.urls.contains("https://tpl.test/other/9"), "CrawlSpider allowPatterns 过滤无关链接")

            let sitemapXML = """
            <?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"><url><loc>https://s.test/a</loc></url><url><loc>https://s.test/b</loc></url></urlset>
            """
            let smParsed = try? PeachSitemapParser.parse(xml: sitemapXML, baseURL: nil)
            expect(smParsed?.isIndex == false && smParsed?.urls == ["https://s.test/a", "https://s.test/b"], "Sitemap urlset 解析")
            let sitemapIndexXML = "<sitemapindex><sitemap><loc>https://s.test/sitemap-1.xml</loc></sitemap><sitemap><loc>https://s.test/sitemap-2.xml</loc></sitemap></sitemapindex>"
            let smIndex = try? PeachSitemapParser.parse(xml: sitemapIndexXML, baseURL: nil)
            expect(smIndex?.isIndex == true && smIndex?.urls.count == 2, "Sitemap index 解析")
            expect(PeachSitemapParser.discoverFromRobots("User-agent: *\nDisallow:\nSitemap: https://s.test/sitemap.xml\n", baseURL: URL(string: "https://s.test")) == ["https://s.test/sitemap.xml"], "robots Sitemap 发现")

            let sitemapFetcher = MockSpiderFetcher { request, _ in
                if request.urlString.hasSuffix("sitemap.xml") {
                    return makeResponse(request, xml: sitemapXML)
                }
                return makeResponse(request, html: "<title>Page</title>")
            }
            let sitemapDef = PeachSpiderTemplates.sitemapSpider(name: "sitemap", sitemapURLs: ["https://s.test/sitemap.xml"], configuration: PeachSpiderConfiguration(concurrency: 1, maxRetries: 0))
            let sitemapEngine = try PeachSpiderEngine(definition: sitemapDef, fetcher: sitemapFetcher)
            let smStats = await sitemapEngine.run()
            let smItems = await sitemapEngine.extractedItems()
            expect(smStats.completed == 1 && smItems.count == 2 && smItems.first?.fields["source"] == "sitemap", "SitemapSpider 提取条目")

            let rss = """
            <rss><channel><title>Feed</title><item><title>RSS One</title><link>https://f.test/1</link><description><![CDATA[Hello & welcome]]></description><pubDate>Mon, 01 Jan 2026</pubDate><guid>guid-1</guid></item></channel></rss>
            """
            let atom = """
            <feed xmlns="http://www.w3.org/2005/Atom"><entry><title>Atom One</title><link href="https://f.test/atom1"/><summary>Summary</summary><updated>2026-01-02</updated></entry></feed>
            """
            let rssItems = (try? PeachFeedParser.parse(xml: rss, baseURL: nil)) ?? []
            expect(rssItems.count == 1 && rssItems[0].title == "RSS One" && rssItems[0].url == "https://f.test/1" && rssItems[0].fields["guid"] == "guid-1", "RSS Feed 解析")
            let atomItems = (try? PeachFeedParser.parse(xml: atom, baseURL: nil)) ?? []
            expect(atomItems.count == 1 && atomItems[0].url == "https://f.test/atom1" && atomItems[0].title == "Atom One", "Atom Feed 解析")

            let csvFeed = "url,title,code\nhttps://c.test/1,\"CSV, One\",X1\nhttps://c.test/2,CSV Two,X2\n"
            let csvItems = PeachCSVFeedParser.parse(text: csvFeed, baseURL: nil)
            expect(csvItems.count == 2 && csvItems[0].title == "CSV, One" && csvItems[0].fields["code"] == "X1", "CSV Feed 解析引号转义")
            let feedFetcher = MockSpiderFetcher { request, _ in
                if request.urlString.contains("rss") { return makeResponse(request, xml: rss) }
                return makeResponse(request, text: csvFeed)
            }
            let feedDef = PeachSpiderTemplates.feedSpider(name: "rss", feedURLs: ["https://f.test/rss"], configuration: PeachSpiderConfiguration(concurrency: 1, maxRetries: 0))
            let feedEngine = try PeachSpiderEngine(definition: feedDef, fetcher: feedFetcher)
            _ = await feedEngine.run()
            let feedItems = await feedEngine.extractedItems()
            expect(feedItems.count == 1 && feedItems[0].fields["published"] == "Mon, 01 Jan 2026", "FeedSpider 模板解析")

            let csvDef = PeachSpiderTemplates.csvFeedSpider(name: "csv", feedURLs: ["https://c.test/feed.csv"], configuration: PeachSpiderConfiguration(concurrency: 1, maxRetries: 0))
            let csvEngine = try PeachSpiderEngine(definition: csvDef, fetcher: feedFetcher)
            _ = await csvEngine.run()
            let csvEngineItems = await csvEngine.extractedItems()
            expect(csvEngineItems.count == 2 && csvEngineItems[1].url == "https://c.test/2", "CSVFeedSpider 模板解析")
        }

        // 12. 结果
        print("")
        print("crawl_sim: checks=\(totalChecks) failures=\(failures.count)")
        if failures.isEmpty {
            print("RESULT: PASS（抓取层剩余能力全部代码级实测通过）")
            exit(0)
        } else {
            print("RESULT: FAIL")
            for item in failures { print("  - \(item)") }
            exit(1)
        }
    }
}