import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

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

func section(_ title: String) {
    print("── \(title) ──")
}

func approx(_ a: Double, _ b: Double, _ eps: Double = 0.0001) -> Bool {
    abs(a - b) <= eps
}

func makeSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockURLProtocol.self]
    config.httpShouldSetCookies = false
    config.httpCookieStorage = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config)
}

func makeClient(
    configuration: PeachHTTPClient.Configuration = PeachHTTPClient.Configuration(),
    throttle: PeachDomainThrottle? = nil,
    jar: PeachHTTPCookieJar = PeachHTTPCookieJar(),
    proxyPool: PeachProxyPool? = nil,
    proxySessionFactory: PeachHTTPClient.ProxySessionFactory? = nil
) -> PeachHTTPClient {
    let session = makeSession()
    let resolvedThrottle = throttle ?? PeachDomainThrottle(configuration: .init(
        startDelay: 0,
        maxDelay: 2,
        targetConcurrency: 1,
        blockBackoffFactor: 2,
        minimumBlockBackoff: 0.01,
        maxRetryAfter: 2
    ))
    return PeachHTTPClient(
        session: session,
        jar: jar,
        throttle: resolvedThrottle,
        configuration: configuration,
        proxyPool: proxyPool,
        proxySessionFactory: proxySessionFactory
    )
}

func statusCode(of error: Error) -> Int? {
    (error as? PeachError)?.statusCode
}

@main
struct FetchSimMain {
    static func main() async {
        print("== MOM 抓取层升级 Linux 代码级实测（真实项目源码 PeachFetchControl.swift + PeachHTTPClient.swift） ==")

        // MARK: 1. 字符集解码与头部工具

        section("1. 字符集解码 / 响应头工具 / HTML 识别")
        var bomData = Data([0xEF, 0xBB, 0xBF])
        bomData.append(Data("中文".utf8))
        let bom = PeachHTTPTextDecoder.decode(data: bomData, contentType: "text/html; charset=iso-8859-1")
        expect(bom.text == "中文" && bom.encoding == "utf-8", "UTF-8 BOM 优先于 error charset", "text=\(bom.text) enc=\(bom.encoding)")

        let sjisHTML = "<html><head><meta charset=\"shift_jis\"></head><body>テスト日本語</body></html>"
        let sjisData = sjisHTML.data(using: .shiftJIS) ?? Data()
        let sjisDecoded = PeachHTTPTextDecoder.decode(data: sjisData, contentType: nil)
        expect(sjisDecoded.text.contains("テスト日本語") && sjisDecoded.encoding == "shift_jis" && sjisDecoded.declaredEncoding == "shift_jis", "meta charset=shift_jis 自动识别", "text=\(sjisDecoded.text) enc=\(sjisDecoded.encoding) decl=\(sjisDecoded.declaredEncoding ?? "nil")")

        let gbEncoding = String.Encoding(rawValue: 0x80000632)
        let gbData = "测试abc".data(using: gbEncoding) ?? Data()
        let gbDecoded = PeachHTTPTextDecoder.decode(data: gbData, contentType: "text/html; Charset=\"GBK\"")
        expect(gbDecoded.text == "测试abc" && gbDecoded.encoding == "gb18030", "Content-Type charset=GBK → GB18030", "text=\(gbDecoded.text) enc=\(gbDecoded.encoding)")

        var utf16Data = Data([0xFF, 0xFE])
        utf16Data.append("标题".data(using: .utf16LittleEndian) ?? Data())
        let utf16Decoded = PeachHTTPTextDecoder.decode(data: utf16Data)
        expect(utf16Decoded.text == "标题" && utf16Decoded.encoding == "utf-16le", "UTF-16LE BOM 解码", "text=\(utf16Decoded.text) enc=\(utf16Decoded.encoding)")

        let invalidUTF8 = PeachHTTPTextDecoder.decode(data: Data([0x80, 0x81, 0x82]))
        expect(!invalidUTF8.text.isEmpty, "非法 UTF-8 有回退且不崩溃", "enc=\(invalidUTF8.encoding)")
        expect(PeachHTTPTextDecoder.looksLikeHTML(data: Data("<!DOCTYPE html><html>".utf8)), "HTML 前缀识别")
        expect(!PeachHTTPTextDecoder.looksLikeHTML(data: Data([0x00, 0x01, 0x02, 0xFF])), "二进制不误判 HTML")
        expect(PeachHTTPTextDecoder.charset(fromContentType: "text/html; charset = 'UTF-8'") == "utf-8", "charset 解析带引号空格")
        var mutableHeaders = ["content-type": "text/plain"]
        PeachHTTPHeaders.setting("Content-Type", value: "text/html", in: &mutableHeaders)
        expect(mutableHeaders.count == 1 && mutableHeaders["Content-Type"] == "text/html", "响应头大小写不敏感覆盖", "\(mutableHeaders)")

        // MARK: 2. Retry-After

        section("2. Retry-After 解析")
        expect(PeachRetryAfter.parse(headers: ["retry-after": "3"]) == 3, "秒数 Retry-After")
        expect(PeachRetryAfter.parse(headers: ["Retry-After": " 0.25 "]) == 0.25, "小数 Retry-After")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let httpDate = formatter.string(from: Date().addingTimeInterval(6))
        let parsedDate = PeachRetryAfter.parse(headers: ["Retry-After": httpDate])
        expect(parsedDate != nil && parsedDate! > 2 && parsedDate! < 9, "HTTP-date Retry-After", "\(httpDate) → \(String(describing: parsedDate))")
        let pastDate = formatter.string(from: Date().addingTimeInterval(-30))
        expect(PeachRetryAfter.parse(headers: ["Retry-After": pastDate]) == 0, "过期 HTTP-date 归零")
        expect(PeachRetryAfter.parse(headers: ["Retry-After": "not-a-date"]) == nil, "非法 Retry-After 返回 nil")

        // MARK: 3. HTTP 分类

        section("3. HTTP 结果分类")
        let okDecision = PeachHTTPClassifier.classify(status: 200, headers: [:], bodyLooksLikeChallenge: false)
        expect(okDecision.kind == .success && !okDecision.retryable, "200 → success")
        let rateDecision = PeachHTTPClassifier.classify(status: 429, headers: ["Retry-After": "2"], bodyLooksLikeChallenge: false)
        expect(rateDecision.kind == .rateLimited && rateDecision.retryable && rateDecision.retryAfter == 2, "429 → rateLimited / retryable / retryAfter=2")
        let serverDecision = PeachHTTPClassifier.classify(status: 503, headers: [:], bodyLooksLikeChallenge: false)
        expect(serverDecision.kind == .serverError && serverDecision.retryable, "503 → serverError / retryable")
        let timeoutDecision = PeachHTTPClassifier.classify(status: 408, headers: [:], bodyLooksLikeChallenge: false)
        expect(timeoutDecision.kind == .serverError && timeoutDecision.retryable, "408 → retryable")
        let authDecision = PeachHTTPClassifier.classify(status: 403, headers: [:], bodyLooksLikeChallenge: false)
        expect(authDecision.kind == .authExpired && !authDecision.retryable, "403 无挑战 → authExpired")
        let wafDecision = PeachHTTPClassifier.classify(status: 403, headers: [:], bodyLooksLikeChallenge: false, bodyLooksLikeWAF: true)
        expect(wafDecision.kind == .blocked && !wafDecision.retryable, "403 + WAF → blocked")
        let challengeDecision = PeachHTTPClassifier.classify(status: 200, headers: [:], bodyLooksLikeChallenge: true)
        expect(challengeDecision.kind == .challenge && challengeDecision.browserFallback && !challengeDecision.retryable, "200 + 挑战页 → challenge")
        let challenge403 = PeachHTTPClassifier.classify(status: 403, headers: [:], bodyLooksLikeChallenge: true)
        expect(challenge403.kind == .challenge && challenge403.browserFallback, "403 + 挑战页 → challenge")
        let notFoundDecision = PeachHTTPClassifier.classify(status: 404, headers: [:], bodyLooksLikeChallenge: false)
        expect(notFoundDecision.kind == .clientError && !notFoundDecision.retryable, "404 → clientError 不重试")

        // MARK: 4. 每域名自适应限速

        section("4. PeachDomainThrottle 公式 / 预约槽位 / 异步等待 / 并发安全")
        let formulaConfig = PeachDomainThrottle.Configuration(
            startDelay: 1,
            maxDelay: 10,
            targetConcurrency: 1,
            blockBackoffFactor: 2,
            minimumBlockBackoff: 0.5,
            maxRetryAfter: 20
        )
        let d1 = PeachDomainThrottle.nextDelay(current: 1, latency: 0.2, kind: .success, retryAfter: nil, configuration: formulaConfig)
        expect(approx(d1, 0.6), "成功: max((current+latency/target)/2, target)=0.6", "got \(d1)")
        let d2 = PeachDomainThrottle.nextDelay(current: 0.6, latency: 0, kind: .success, retryAfter: nil, configuration: formulaConfig)
        expect(approx(d2, 0.3), "成功后延迟衰减 0.6→0.3", "got \(d2)")
        let d3 = PeachDomainThrottle.nextDelay(current: 0.3, latency: 0, kind: .rateLimited, retryAfter: 5, configuration: formulaConfig)
        expect(approx(d3, 5), "429 Retry-After=5 覆盖延迟", "got \(d3)")
        let d4 = PeachDomainThrottle.nextDelay(current: 5, latency: 0, kind: .serverError, retryAfter: nil, configuration: formulaConfig)
        expect(approx(d4, 10), "连续失败翻倍 5→10 且不回落", "got \(d4)")
        let d5 = PeachDomainThrottle.nextDelay(current: 10, latency: 0, kind: .success, retryAfter: nil, configuration: formulaConfig)
        expect(approx(d5, 5), "上限后成功衰减 10→5", "got \(d5)")
        let d6 = PeachDomainThrottle.nextDelay(current: 0.5, latency: 0, kind: .rateLimited, retryAfter: 999, configuration: formulaConfig)
        expect(approx(d6, 10), "Retry-After 超过上限被钳制到 maxDelay=10", "got \(d6)")
        let capConfig = PeachDomainThrottle.Configuration(startDelay: 0, maxDelay: 10, targetConcurrency: 4, blockBackoffFactor: 2, minimumBlockBackoff: 0.5, maxRetryAfter: 20)
        let d7 = PeachDomainThrottle.nextDelay(current: 0, latency: 0.01, kind: .success, retryAfter: nil, configuration: capConfig)
        expect(approx(d7, 0.0025), "targetConcurrency=4 时 targetDelay=latency/4", "got \(d7)")

        let throttle = PeachDomainThrottle(configuration: formulaConfig)
        _ = throttle.record(host: "A.test", latency: 0, kind: .rateLimited, retryAfter: 0.5, now: 100)
        let snapA = throttle.snapshot(for: "a.test.")
        expect(approx(snapA.delay, 1.0) && approx(snapA.nextAllowedAt, 100.5), "受限域名延迟不回落且写入 nextAllowedAt", "\(snapA)")
        expect(approx(throttle.delay(for: "b.test"), 1.0), "不同 host 限速状态隔离（默认 startDelay=1）")
        _ = throttle.record(host: "c.test", latency: 0.2, kind: .success, now: 200)
        expect(approx(throttle.delay(for: "c.test"), 0.6), "新 host 从 startDelay 平滑衰减到 0.6", "\(throttle.delay(for: "c.test"))")
        throttle.reset(host: "a.test")
        expect(approx(throttle.delay(for: "a.test"), 1.0), "reset(host:) 恢复默认")
        throttle.resetAll()

        let slotConfig = PeachDomainThrottle.Configuration(startDelay: 0, maxDelay: 10, targetConcurrency: 1, blockBackoffFactor: 2, minimumBlockBackoff: 0.5, maxRetryAfter: 20)
        let slotThrottle = PeachDomainThrottle(configuration: slotConfig)
        _ = slotThrottle.record(host: "slot.test", latency: 0, kind: .rateLimited, retryAfter: 0.5, now: 100)
        let snapSlot = slotThrottle.snapshot(for: "slot.test")
        expect(approx(snapSlot.delay, 0.5) && approx(snapSlot.nextAllowedAt, 100.5), "record 写入域名状态与 nextAllowedAt", "\(snapSlot)")
        expect(approx(slotThrottle.reserveSlot(host: "slot.test", now: 100), 0.5), "reserveSlot 返回等待 0.5s")
        expect(approx(slotThrottle.reserveSlot(host: "slot.test", now: 100), 1.0), "连续预约槽位按 delay 顺延到 1.0s")
        expect(approx(slotThrottle.reserveSlot(host: "slot.test", now: 100.9), 0.6), "时钟推进后剩余等待 0.6s")

        let sleepThrottle = PeachDomainThrottle(configuration: .init(startDelay: 0, maxDelay: 2, targetConcurrency: 1, blockBackoffFactor: 2, minimumBlockBackoff: 0.02, maxRetryAfter: 2))
        _ = sleepThrottle.record(host: "sleep.test", latency: 0, kind: .rateLimited, retryAfter: 0.05, now: ProcessInfo.processInfo.systemUptime)
        let sleepStart = ProcessInfo.processInfo.systemUptime
        try? await sleepThrottle.waitForSlot(host: "sleep.test")
        let sleepElapsed = ProcessInfo.processInfo.systemUptime - sleepStart
        expect(sleepElapsed >= 0.04 && sleepElapsed < 0.5, "waitForSlot 异步等待约 0.05s", String(format: "%.3fs", sleepElapsed))

        let stressThrottle = PeachDomainThrottle(configuration: formulaConfig)
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for index in 0..<100 {
                        let host = "h\((index + worker) % 3).test"
                        let kind: PeachHTTPOutcomeKind = (index % 17 == 0) ? .rateLimited : .success
                        _ = stressThrottle.record(host: host, latency: 0.01 * Double(index % 5), kind: kind, retryAfter: kind == .rateLimited ? 0.01 : nil)
                    }
                }
            }
        }
        expect(stressThrottle.snapshot(for: "h0.test").delay.isFinite && stressThrottle.snapshot(for: "h1.test").delay.isFinite && stressThrottle.snapshot(for: "h2.test").delay.isFinite, "8 线程 × 100 次并发 record 无崩溃/延迟有限")

        // MARK: 5. Cookie Jar

        section("5. PeachHTTPCookieJar 完整属性 / 旧格式迁移 / 过期 / 容量")
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mom-cookie-sim-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let legacyURL = tempDir.appendingPathComponent("legacy.json")
        let legacyJSON = "{\"www.javbus.com\":{\"age\":\"verified\",\"existmag\":\"all\"}}"
        try? legacyJSON.data(using: .utf8)?.write(to: legacyURL)
        let jar = PeachHTTPCookieJar()
        jar.load(from: legacyURL)
        let legacyHeader = jar.cookieHeader(for: "www.javbus.com")
        expect(legacyHeader.contains("age=verified") && legacyHeader.contains("existmag=all"), "旧 http-cookies.json 字典格式迁移", legacyHeader)
        expect(jar.cookieHeader(for: "sub.www.javbus.com").isEmpty, "旧 host-only Cookie 不下发给子域名")
        jar.set(host: "www.javbus.com", name: "age", value: "new")
        expect(jar.cookieHeader(for: "www.javbus.com").contains("age=new"), "set(host:name:value) 覆盖同名")

        let attrJar = PeachHTTPCookieJar()
        attrJar.set(PeachStoredCookie(name: "root", value: "1", domain: ".example.com", path: "/", secure: false, hostOnly: false))
        attrJar.set(PeachStoredCookie(name: "app", value: "2", domain: "example.com", path: "/app", secure: false, hostOnly: false))
        attrJar.set(PeachStoredCookie(name: "sec", value: "3", domain: "example.com", path: "/", secure: true, hostOnly: false))
        attrJar.set(PeachStoredCookie(name: "old", value: "4", domain: "example.com", path: "/", expiresAt: Date().addingTimeInterval(-10), hostOnly: false))
        let subHeader = attrJar.cookieHeader(for: URL(string: "https://sub.example.com/app/page")!)
        expect(subHeader.contains("root=1") && subHeader.contains("app=2") && subHeader.contains("sec=3") && !subHeader.contains("old=4"), "domain/path/secure/expired 过滤（子域名 /app）", subHeader)
        let apexHeader = attrJar.cookieHeader(for: URL(string: "https://example.com/")!)
        expect(apexHeader.contains("root=1") && apexHeader.contains("sec=3") && !apexHeader.contains("app=2"), "路径 /app Cookie 不下发到 /", apexHeader)
        let httpHeader = attrJar.cookieHeader(for: URL(string: "http://example.com/app/x")!)
        expect(httpHeader.contains("root=1") && httpHeader.contains("app=2") && !httpHeader.contains("sec=3"), "Secure Cookie 不下发到 http", httpHeader)
        expect(!attrJar.cookieHeader(for: URL(string: "https://example.com/apple")!).contains("app=2"), "路径前缀 /app 不匹配 /apple")
        expect(attrJar.allCookies().allSatisfy { $0.name != "old" }, "过期 Cookie 自动清理")

        let parsedDeletion = PeachSetCookieParser.parse(headers: ["Set-Cookie": "sid=; Path=/; Max-Age=0; HttpOnly"], requestURL: URL(string: "https://example.test/x")!)
        expect(parsedDeletion.count == 1 && parsedDeletion[0].isDeletion && parsedDeletion[0].httpOnly, "Set-Cookie Max-Age=0 解析为删除")
        let parsedDomain = PeachSetCookieParser.parse(headers: ["set-cookie": "pref=1; Domain=.example.com; Path=/; Secure; Max-Age=3600, theme=dark; Path=/app"], requestURL: URL(string: "https://sub.example.com/a")!)
        expect(parsedDomain.count == 2 && parsedDomain[0].domain == "example.com" && !parsedDomain[0].hostOnly && parsedDomain[0].secure && parsedDomain[1].path == "/app" && parsedDomain[1].hostOnly, "Set-Cookie 多值与 Domain/Path/Secure 属性解析", "\(parsedDomain)")
        let parsedBadDomain = PeachSetCookieParser.parse(headers: ["Set-Cookie": "evil=1; Domain=other.com; Path=/"], requestURL: URL(string: "https://example.com/")!)
        expect(parsedBadDomain.isEmpty, "拒绝与请求 host 不匹配的 Domain Cookie")

        let saveURL = tempDir.appendingPathComponent("cookies.json")
        attrJar.save(to: saveURL)
        let reloaded = PeachHTTPCookieJar()
        reloaded.load(from: saveURL)
        expect(reloaded.allCookies().count == 3 && reloaded.cookieHeader(for: URL(string: "https://sub.example.com/app/page")!).contains("root=1"), "完整 Cookie 属性保存/重载")

        let capJar = PeachHTTPCookieJar(maxCookies: 3)
        for index in 1...5 {
            capJar.set(host: "cap.test", name: "n\(index)", value: "\(index)")
        }
        let capNames = Set(capJar.allCookies().map(\.name))
        expect(capJar.allCookies().count == 3 && capNames == Set(["n3", "n4", "n5"]), "容量上限 300/测试 3 淘汰最旧", "\(capNames)")
        let upsertJar = PeachHTTPCookieJar()
        upsertJar.set(host: "u.test", name: "a", value: "1")
        upsertJar.set(host: "u.test", name: "a", value: "2")
        expect(upsertJar.allCookies().count == 1 && upsertJar.cookieHeader(for: "u.test") == "a=2", "同名 Cookie upsert 不重复")

        // MARK: 6. PeachHTTPClient 集成实测

        section("6. PeachHTTPClient 集成（Mock URLProtocol 驱动真实源码）")

        // 6.1 200 + Cookie + Origin 语义
        MockTransport.shared.reset { _, index in
            if index == 0 {
                return MockReply(
                    status: 200,
                    headers: [
                        "Content-Type": "text/html; charset=utf-8",
                        "Set-Cookie": "sid=abc; Path=/; Max-Age=3600; HttpOnly; Secure",
                    ],
                    body: Data("<html>你好</html>".utf8)
                )
            }
            return MockReply(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("<html>ok</html>".utf8))
        }
        let client = makeClient()
        do {
            let first = try await client.fetch(urlString: "https://example.test/page")
            expect(first.statusCode == 200 && first.text == "<html>你好</html>" && first.encoding == "utf-8" && first.retryCount == 0 && !first.usedBrowserFallback, "200 UTF-8 响应字段与元数据")
            let firstReq = MockTransport.shared.recorded[0]
            expect(firstReq.value(forHTTPHeaderField: "Origin") == nil, "GET 不再伪造 Origin 头")
            expect(client.cookieHeader(host: "example.test").contains("sid=abc"), "Set-Cookie 被 Cookie Jar 吸收", client.cookieHeader(host: "example.test"))
            _ = try await client.fetch(urlString: "https://example.test/app/page")
            let recorded = MockTransport.shared.recorded
            expect(recorded.count == 2 && recorded[1].value(forHTTPHeaderField: "Cookie")?.contains("sid=abc") == true, "后续请求自动携带 Cookie")

            MockTransport.shared.reset { _, _ in
                MockReply(status: 200, headers: ["Content-Type": "text/html", "Set-Cookie": "sid=; Max-Age=0; Path=/"], body: Data("<html>bye</html>".utf8))
            }
            _ = try await client.fetch(urlString: "https://example.test/logout")
            expect(!client.cookieHeader(host: "example.test").contains("sid=abc"), "Set-Cookie Max-Age=0 删除 Cookie", client.cookieHeader(host: "example.test"))
        } catch {
            expect(false, "6.1 请求异常", error.localizedDescription)
        }

        MockTransport.shared.reset { _, _ in
            MockReply(status: 200, headers: ["Content-Type": "application/json"], body: Data("{\"ok\":true}".utf8))
        }
        do {
            let postResponse = try await client.fetch(urlString: "https://example.test/api", method: "POST", body: Data("{}".utf8))
            let postRequest = MockTransport.shared.recorded[0]
            expect(postRequest.httpMethod == "POST" && postRequest.value(forHTTPHeaderField: "Origin") == "https://example.test/", "非 GET 请求保留 Origin")
            expect(postResponse.text == "{\"ok\":true}", "POST JSON 文本")
        } catch {
            expect(false, "6.1 POST 异常", error.localizedDescription)
        }

        // 6.2 503 + Retry-After 重试成功
        let retryThrottle = PeachDomainThrottle(configuration: .init(startDelay: 0, maxDelay: 2, targetConcurrency: 1, blockBackoffFactor: 2, minimumBlockBackoff: 0.01, maxRetryAfter: 2))
        let retryClient = makeClient(configuration: .init(maxAttempts: 3, maxResponseBytes: 1024 * 1024), throttle: retryThrottle)
        MockTransport.shared.reset { _, index in
            if index == 0 {
                return MockReply(status: 503, headers: ["Retry-After": "0.08", "Content-Type": "text/html"], body: Data("busy".utf8))
            }
            return MockReply(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("<html>ok</html>".utf8))
        }
        do {
            let start = ProcessInfo.processInfo.systemUptime
            let response = try await retryClient.fetch(urlString: "https://retry.test/page")
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            expect(response.statusCode == 200 && response.retryCount == 1 && response.text == "<html>ok</html>", "503 后重试成功 retryCount=1", "\(response.statusCode)/\(response.retryCount)")
            expect(MockTransport.shared.callCount == 2 && elapsed >= 0.07, "遵守 Retry-After 0.08s 后再重试", String(format: "calls=%d elapsed=%.3fs", MockTransport.shared.callCount, elapsed))
            let delayAfter = retryThrottle.delay(for: "retry.test")
            expect(delayAfter > 0 && delayAfter <= 0.08, "重试完成后自适应延迟开始衰减", "delay=\(delayAfter)")
        } catch {
            expect(false, "6.2 请求异常", error.localizedDescription)
        }

        // 6.3 429 用尽三次尝试
        let limitedThrottle = PeachDomainThrottle(configuration: .init(startDelay: 0, maxDelay: 2, targetConcurrency: 1, blockBackoffFactor: 2, minimumBlockBackoff: 0.01, maxRetryAfter: 2))
        let limitedClient = makeClient(configuration: .init(maxAttempts: 3, maxResponseBytes: 1024 * 1024), throttle: limitedThrottle)
        MockTransport.shared.reset { _, _ in
            MockReply(status: 429, headers: ["Retry-After": "0.02", "Content-Type": "text/html"], body: Data("limited".utf8))
        }
        do {
            _ = try await limitedClient.fetch(urlString: "https://limited.test/page")
            expect(false, "429 应抛错")
        } catch {
            expect(statusCode(of: error) == 429, "429 最终抛 PeachError.network(429)", error.localizedDescription)
        }
        expect(MockTransport.shared.callCount == 3, "429 总共尝试 3 次（初次 + 2 重试）", "\(MockTransport.shared.callCount)")

        // 6.4 网络错误重试
        let netThrottle = PeachDomainThrottle(configuration: .init(startDelay: 0, maxDelay: 2, targetConcurrency: 1, blockBackoffFactor: 2, minimumBlockBackoff: 0.01, maxRetryAfter: 2))
        let netClient = makeClient(configuration: .init(maxAttempts: 3, maxResponseBytes: 1024 * 1024), throttle: netThrottle)
        MockTransport.shared.reset { _, index in
            if index == 0 { return MockReply(error: URLError(.timedOut)) }
            return MockReply(status: 200, headers: ["Content-Type": "text/html"], body: Data("net-ok".utf8))
        }
        do {
            let netResponse = try await netClient.fetch(urlString: "https://net.test/page")
            expect(netResponse.text == "net-ok" && netResponse.retryCount == 1 && MockTransport.shared.callCount == 2, "网络超时后自动重试成功", "retry=\(netResponse.retryCount) calls=\(MockTransport.shared.callCount)")
        } catch {
            expect(false, "6.4 网络重试异常", error.localizedDescription)
        }

        // 6.5 POST 不重试
        let postNoRetry = makeClient(configuration: .init(maxAttempts: 3, maxResponseBytes: 1024 * 1024))
        MockTransport.shared.reset { _, _ in MockReply(status: 503, headers: ["Content-Type": "text/html"], body: Data("busy".utf8)) }
        do {
            _ = try await postNoRetry.fetch(urlString: "https://post.test/api", method: "POST", body: Data("{}".utf8))
            expect(false, "POST 503 应抛错")
        } catch {
            expect(statusCode(of: error) == 503 && MockTransport.shared.callCount == 1, "POST 保持单次请求不自动重试", "calls=\(MockTransport.shared.callCount)")
        }

        // 6.6 挑战页回退 / 不回退
        MOMCloudflareBypass.shared.setHandler { url, _ in
            MOMBrowserDocument(html: "<html>gate ok</html>", finalURL: url, statusCode: 200)
        }
        MockTransport.shared.reset { _, _ in
            MockReply(status: 403, headers: ["Content-Type": "text/html"], body: Data("Just a moment... checking your browser".utf8))
        }
        let gateClient = makeClient()
        do {
            let gateResponse = try await gateClient.fetch(urlString: "https://gate.test/page", allowBrowserFallback: true)
            expect(gateResponse.usedBrowserFallback && gateResponse.text == "<html>gate ok</html>" && gateResponse.statusCode == 200, "403 挑战页回退 MOMGate 浏览器通道")
            expect(MOMCloudflareBypass.shared.callCount == 1 && MockTransport.shared.callCount == 1, "挑战页只回退一次不重试直连", "gate=\(MOMCloudflareBypass.shared.callCount) direct=\(MockTransport.shared.callCount)")
        } catch {
            expect(false, "6.6 挑战回退异常", error.localizedDescription)
        }

        MOMCloudflareBypass.shared.setHandler { url, _ in
            MOMBrowserDocument(html: "<html>should-not-use</html>", finalURL: url, statusCode: 200)
        }
        MockTransport.shared.reset { _, _ in
            MockReply(status: 403, headers: ["Content-Type": "text/html"], body: Data("Just a moment... checking your browser".utf8))
        }
        do {
            _ = try await gateClient.fetch(urlString: "https://gate.test/page", allowBrowserFallback: false)
            expect(false, "allowBrowserFallback=false + 403 应抛错")
        } catch {
            expect(statusCode(of: error) == 403 && MOMCloudflareBypass.shared.callCount == 0, "关闭回退时 403 挑战不调用浏览器通道", "gate=\(MOMCloudflareBypass.shared.callCount)")
        }

        MockTransport.shared.reset { _, _ in
            MockReply(status: 200, headers: ["Content-Type": "text/html"], body: Data("Just a moment... checking your browser".utf8))
        }
        do {
            let challenge200 = try await gateClient.fetch(urlString: "https://gate.test/page", allowBrowserFallback: false)
            expect(challenge200.statusCode == 200 && challenge200.text.contains("Just a moment") && !challenge200.usedBrowserFallback, "200 挑战页在关闭回退时原样返回交由上层识别")
        } catch {
            expect(false, "6.6 200 挑战页异常", error.localizedDescription)
        }

        // 6.7 响应体上限
        let smallClient = makeClient(configuration: .init(maxAttempts: 3, maxResponseBytes: 64))
        MockTransport.shared.reset { _, _ in
            MockReply(status: 200, headers: ["Content-Type": "text/html"], body: Data(repeating: 0x41, count: 200))
        }
        do {
            _ = try await smallClient.fetch(urlString: "https://big.test/page")
            expect(false, "超大响应体应抛 413")
        } catch {
            expect(statusCode(of: error) == 413 && MockTransport.shared.callCount == 1, "响应体超过 maxResponseBytes 直接拒绝不重试", "status=\(String(describing: statusCode(of: error))) calls=\(MockTransport.shared.callCount)")
        }
        MockTransport.shared.reset { _, _ in
            MockReply(status: 200, headers: ["Content-Type": "text/html", "Content-Length": "9999"], body: Data("short".utf8))
        }
        do {
            _ = try await smallClient.fetch(urlString: "https://big.test/declared")
            expect(false, "Content-Length 超限应抛 413")
        } catch {
            expect(statusCode(of: error) == 413, "Content-Length 提前判定超限")
        }

        // 6.8 Shift-JIS 响应转换（保证旧 decodeHTML 仍走 UTF-8）
        let sjisClient = makeClient()
        let sjisPage = "<html><head><meta charset=\"shift_jis\"></head><body>テスト日本語</body></html>"
        let sjisPageData = sjisPage.data(using: .shiftJIS) ?? Data()
        MockTransport.shared.reset { _, _ in
            MockReply(status: 200, headers: ["Content-Type": "text/html; charset=shift_jis"], body: sjisPageData)
        }
        do {
            let sjisResponse = try await sjisClient.fetch(urlString: "https://sjis.test/page")
            expect(sjisResponse.text.contains("テスト日本語") && sjisResponse.encoding == "shift_jis", "客户端响应 text 正确解码 Shift-JIS", "enc=\(sjisResponse.encoding)")
            let transcoded = String(data: sjisResponse.data, encoding: .utf8) ?? ""
            expect(transcoded.contains("テスト日本語"), "非 UTF-8 HTML data 转码为 UTF-8 兼容旧 decodeHTML")
            expect(sjisResponse.headers["Content-Type"]?.lowercased().contains("utf-8") == true, "转码后 Content-Type 更新为 utf-8", sjisResponse.headers["Content-Type"] ?? "nil")
        } catch {
            expect(false, "6.8 Shift-JIS 异常", error.localizedDescription)
        }

        // 6.9 等待限速可取消
        let cancelThrottle = PeachDomainThrottle(configuration: .init(startDelay: 0, maxDelay: 2, targetConcurrency: 1, blockBackoffFactor: 2, minimumBlockBackoff: 0.5, maxRetryAfter: 2))
        _ = cancelThrottle.record(host: "cancel.test", latency: 0, kind: .rateLimited, retryAfter: 0.5, now: ProcessInfo.processInfo.systemUptime)
        MockTransport.shared.reset { _, _ in MockReply(status: 200, body: Data("never".utf8)) }
        let cancelClient = makeClient(throttle: cancelThrottle)
        let cancelTask = Task { () -> Error? in
            do {
                _ = try await cancelClient.fetch(urlString: "https://cancel.test/page")
                return nil
            } catch {
                return error
            }
        }
        try? await Task.sleep(nanoseconds: 60_000_000)
        cancelTask.cancel()
        let cancelError = await cancelTask.value
        let isCancelledError = (cancelError as? PeachError)?.isCancellation == true
        expect(isCancelledError && MockTransport.shared.callCount == 0, "限速等待期间取消 → PeachError.cancelled 且不发请求", "err=\(String(describing: cancelError)) calls=\(MockTransport.shared.callCount)")

        // 6.10 fetchText / fetchJSON 回归
        MockTransport.shared.reset { request, _ in
            if request.url?.path.hasSuffix("data.json") == true {
                return MockReply(status: 200, headers: ["Content-Type": "application/json"], body: Data("{\"ok\":true}".utf8))
            }
            return MockReply(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("hello".utf8))
        }
        do {
            let helperClient = makeClient()
            let text = try await helperClient.fetchText(urlString: "https://json.test/a")
            let object = try await helperClient.fetchJSON(urlString: "https://json.test/data.json")
            let ok = (object as? [String: Any])?["ok"] as? Bool
            expect(text == "hello" && ok == true, "fetchText / fetchJSON 兼容")
        } catch {
            expect(false, "6.10 异常", error.localizedDescription)
        }

        // 6.11 并发 100 请求
        MockTransport.shared.reset { _, _ in
            MockReply(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("ok".utf8))
        }
        let stressConfig = PeachDomainThrottle.Configuration(startDelay: 0, maxDelay: 1, targetConcurrency: 4, blockBackoffFactor: 2, minimumBlockBackoff: 0.01, maxRetryAfter: 1)
        let stressClient = makeClient(throttle: PeachDomainThrottle(configuration: stressConfig))
        var okCount = 0
        await withTaskGroup(of: Bool.self) { group in
            for index in 0..<100 {
                group.addTask {
                    do {
                        let response = try await stressClient.fetch(urlString: "https://h\(index % 10).test/p\(index)")
                        return response.statusCode == 200 && response.text == "ok"
                    } catch {
                        return false
                    }
                }
            }
            for await passed in group {
                if passed { okCount += 1 }
            }
        }
        expect(okCount == 100 && MockTransport.shared.callCount == 100, "100 个并发请求全部成功", "ok=\(okCount) calls=\(MockTransport.shared.callCount)")

        // MARK: 7. 代理池与轮换/冷却

        section("7. 代理池解析 / 轮询 / 失败冷却 / 客户端集成")
        let parsedPlain = PeachProxyEndpoint(urlString: "127.0.0.1:17890")
        expect(parsedPlain?.scheme == "http" && parsedPlain?.host == "127.0.0.1" && parsedPlain?.port == 17890, "无 scheme 代理地址默认 http", "\(String(describing: parsedPlain))")
        let parsedAuth = PeachProxyEndpoint(urlString: "socks5h://user:p%40ss@proxy.example:1080")
        expect(parsedAuth?.scheme == "socks5" && parsedAuth?.host == "proxy.example" && parsedAuth?.port == 1080, "socks5h 代理解析", "\(String(describing: parsedAuth?.displayName))")
        expect(parsedAuth?.username == "user" && parsedAuth?.password == "p@ss", "代理用户名密码 URL 解码", "user=\(parsedAuth?.username ?? "nil")")
        expect(parsedAuth?.displayName.contains("p@ss") == false && parsedAuth?.displayName.contains("user") == false, "代理展示名隐藏账号密码", parsedAuth?.displayName ?? "nil")
        expect(PeachProxyEndpoint(urlString: "ftp://proxy.example:21") == nil, "不支持的代理协议拒绝")
        expect(PeachProxyEndpoint(urlString: "http://:8080") == nil, "缺少 host 的代理拒绝")
        expect(PeachProxyEndpoint(urlString: "") == nil, "空代理地址拒绝")
        let dictHTTP = parsedPlain?.proxyDictionary ?? [:]
        expect(dictHTTP[AnyHashable("HTTPEnable")] as? Int == 1 && dictHTTP[AnyHashable("HTTPProxy")] as? String == "127.0.0.1" && dictHTTP[AnyHashable("HTTPSPort")] as? Int == 17890, "HTTP 代理字典同时开启 HTTP/HTTPS", "\(dictHTTP)")
        let dictSOCKS = parsedAuth?.proxyDictionary ?? [:]
        expect(dictSOCKS[AnyHashable("SOCKSEnable")] as? Int == 1 && dictSOCKS[AnyHashable("SOCKSProxy")] as? String == "proxy.example", "SOCKS5 代理字典", "\(dictSOCKS)")
        expect(PeachProxyErrorDetector.isProxyFailure(message: "net::ERR_PROXY_CONNECTION_FAILED"), "代理错误识别：ERR_PROXY")
        expect(PeachProxyErrorDetector.isProxyFailure(message: "Tunnel connection failed: 502 Bad Gateway"), "代理错误识别：tunnel")
        expect(!PeachProxyErrorDetector.isProxyFailure(message: "HTTP 404 Not Found"), "普通 HTTP 状态不误判为代理错误")

        let proxyA = PeachProxyEndpoint(urlString: "http://proxy-a.test:8080")!
        let proxyB = PeachProxyEndpoint(urlString: "http://proxy-b.test:8080")!
        let proxyC = PeachProxyEndpoint(urlString: "socks5://proxy-c.test:1080")!
        let pool = PeachProxyPool(endpoints: [proxyA, proxyB, proxyC], failureCooldown: 10, failureThreshold: 2, cooldownCap: 20)
        expect(pool.count == 3 && pool.next(now: 100) == proxyA, "代理池第 1 次按序选 A")
        expect(pool.next(now: 100) == proxyB && pool.next(now: 100) == proxyC && pool.next(now: 100) == proxyA, "代理池循环轮询 A→B→C→A")
        expect(pool.recordFailure(proxyA, now: 100) == 0, "单次失败未达阈值不冷却")
        let cooldownA = pool.recordFailure(proxyA, now: 100)
        expect(approx(cooldownA, 10), "连续失败达阈值冷却 10s", "got \(cooldownA)")
        expect(pool.next(now: 100) == proxyB, "冷却中的 A 被跳过，选择 B")
        expect(pool.recordFailure(proxyA, now: 100) == 20, "连续第 3 次失败退避翻倍到 20s", "\(pool.snapshot(now: 100).first?.cooldownUntil ?? 0)")
        pool.recordSuccess(proxyA, now: 105)
        let proxySnapA = pool.snapshot(now: 105).first { $0.endpoint == proxyA }
        expect(proxySnapA?.isCoolingDown == false && proxySnapA?.consecutiveFailures == 0 && proxySnapA?.successes == 1, "成功重置冷却与连续失败计数", "\(String(describing: proxySnapA))")

        let allDown = PeachProxyPool(endpoints: [proxyA, proxyB], failureCooldown: 10, failureThreshold: 1, cooldownCap: 20)
        _ = allDown.next(now: 200); _ = allDown.recordFailure(proxyA, now: 200)
        _ = allDown.next(now: 200); _ = allDown.recordFailure(proxyB, now: 200)
        expect(allDown.next(now: 200) != nil, "全部代理冷却时 fail-open 仍返回可用候选")
        expect(allDown.snapshot(now: 200).allSatisfy(\.isCoolingDown), "全部代理已进入冷却状态")

        let envPool = PeachProxyPool.load(fileURL: nil, environment: ["MOM_HTTP_PROXIES": "http://env-a.test:8080, socks5://env-b.test:1080"])
        expect(envPool?.count == 2, "环境变量 MOM_HTTP_PROXIES 载入代理池", "count=\(String(describing: envPool?.count))")
        let tmpProxyFile = PeachPaths.root.appendingPathComponent("http-proxies-test.json")
        try? Data("[\"http://file-a.test:8080\"]".utf8).write(to: tmpProxyFile)
        let filePool = PeachProxyPool.load(fileURL: tmpProxyFile, environment: [:])
        expect(filePool?.count == 1 && filePool?.endpoints.first?.host == "file-a.test", "JSON 文件载入代理池")

        let poolA = PeachProxyEndpoint(urlString: "http://pool-a.test:8080")!
        let poolB = PeachProxyEndpoint(urlString: "http://pool-b.test:8080")!
        let clientPool = PeachProxyPool(endpoints: [poolA, poolB], failureCooldown: 5, failureThreshold: 1, cooldownCap: 10)
        MockTransport.shared.reset { _, index in
            if index == 0 { return MockReply(error: URLError(.timedOut)) }
            return MockReply(status: 200, headers: ["Content-Type": "text/html"], body: Data("proxy-ok".utf8))
        }
        let proxyClient = makeClient(
            configuration: .init(maxAttempts: 2, maxResponseBytes: 1_000_000),
            proxyPool: clientPool,
            proxySessionFactory: { _ in makeSession() }
        )
        do {
            let response = try await proxyClient.fetch(urlString: "https://proxy.test/page")
            let snaps = proxyClient.proxyPoolSnapshot()
            let first = snaps.first { $0.endpoint == poolA }
            let second = snaps.first { $0.endpoint == poolB }
            expect(response.text == "proxy-ok" && response.retryCount == 1, "客户端代理池：首个代理网络失败后自动切下一个代理成功", "retry=\(response.retryCount) text=\(response.text)")
            expect(first?.uses == 1 && first?.failures == 1 && first?.isCoolingDown == true, "失败代理记录失败并冷却", "\(String(describing: first))")
            expect(second?.uses == 1 && second?.successes == 1, "备用代理成功计数", "\(String(describing: second))")
            MockTransport.shared.reset { _, _ in MockReply(status: 200, headers: ["Content-Type": "text/html"], body: Data("proxy-ok-2".utf8)) }
            let third = try await proxyClient.fetch(urlString: "https://proxy.test/page2")
            let snaps2 = proxyClient.proxyPoolSnapshot()
            expect(third.text == "proxy-ok-2" && snaps2.first { $0.endpoint == poolB }?.uses == 2, "下一请求继续跳过冷却代理，复用健康代理", "\(String(describing: snaps2))")
        } catch {
            expect(false, "7 代理池客户端异常", error.localizedDescription)
        }
        proxyClient.configureProxies(urlStrings: ["http://127.0.0.1:17890"])
        expect(proxyClient.proxyPoolSnapshot().count == 1, "运行时 configureProxies 更新代理池")
        proxyClient.configureProxies(urlStrings: [])
        expect(proxyClient.proxyPoolSnapshot().isEmpty, "空列表清空代理池回到直连")

        // MARK: 8. robots.txt

        section("8. robots.txt 解析 / 最长匹配 / Crawl-delay / 客户端接入")
        let robotsSample = """
        User-agent: *
        Disallow: /private
        Allow: /private/public
        Disallow: /search?q=
        Disallow: /*.pdf$
        Crawl-delay: 0.2
        """
        let parsedRobots = PeachRobotsTxt.parse(robotsSample)
        expect(!parsedRobots.allows(urlString: "https://robots.test/private/page"), "robots 前缀 Disallow 生效")
        expect(parsedRobots.allows(urlString: "https://robots.test/private/public/page"), "更长 Allow 覆盖短 Disallow")
        expect(!parsedRobots.allows(urlString: "https://robots.test/search?q=abc"), "带查询串规则匹配")
        expect(!parsedRobots.allows(urlString: "https://robots.test/file.pdf"), "通配 + $ 结尾规则匹配")
        expect(parsedRobots.allows(urlString: "https://robots.test/file.pdf?x=1"), "$ 规则不会匹配带查询的地址")
        expect(parsedRobots.allows(urlString: "https://robots.test/index.html"), "未命中规则默认允许")
        expect(approx(parsedRobots.effectiveCrawlDelay(), 0.2), "Crawl-delay 解析 0.2s")
        let tieRobots = PeachRobotsTxt.parse("User-agent: *\nDisallow: /a\nAllow: /a\n")
        expect(tieRobots.allows(urlString: "https://tie.test/a"), "等长 Allow/Disallow 冲突时 Allow 优先")
        let bomRateRobots = PeachRobotsTxt.parse("\u{FEFF}User-agent: * # comment\nRequest-rate: 2/10\nDisallow:\n")
        expect(bomRateRobots.allows(urlString: "https://rate.test/anything"), "BOM/注释/空 Disallow 处理正常")
        expect(approx(bomRateRobots.effectiveCrawlDelay(), 5), "Request-rate 2/10 换算 5s 间隔")
        let specificRobots = PeachRobotsTxt.parse("User-agent: *\nDisallow: /all\n\nUser-agent: Peach\nAllow: /\n")
        expect(specificRobots.allows(urlString: "https://specific.test/all"), "特定 UA 分组优先于通配分组")

        let robotsConfig = PeachHTTPClient.Configuration(
            maxAttempts: 1,
            maxResponseBytes: 1_000_000,
            respectRobotsTxt: true,
            robotsCacheTTL: 60,
            robotsFailureCacheTTL: 60,
            responseCacheEnabled: false
        )
        let robotsClient = makeClient(configuration: robotsConfig)
        func resetRobotsMock(robotsStatus: Int = 200, robotsBody: String = robotsSample) {
            MockTransport.shared.reset { request, _ in
                if request.url?.path == "/robots.txt" {
                    return MockReply(status: robotsStatus, headers: ["Content-Type": "text/plain"], body: Data(robotsBody.utf8))
                }
                return MockReply(status: 200, headers: ["Content-Type": "text/html"], body: Data("page-ok".utf8))
            }
        }
        resetRobotsMock()
        do {
            _ = try await robotsClient.fetch(urlString: "https://robots.test/private/page")
            expect(false, "robots Disallow 应抛 403")
        } catch {
            let recorded = MockTransport.shared.recorded
            expect(statusCode(of: error) == 403 && error.localizedDescription.contains("robots.txt"), "robots 禁止路径抛 network(403) 且带 robots 说明", error.localizedDescription)
            expect(recorded.count == 1 && recorded.first?.url?.path == "/robots.txt", "被禁止路径只拉取 robots.txt，不发出目标页面请求", "\(recorded.map { $0.url?.absoluteString ?? "" })")
        }
        let robotsAllowClient = makeClient(configuration: robotsConfig)
        resetRobotsMock()
        do {
            let started = ProcessInfo.processInfo.systemUptime
            let firstPage = try await robotsAllowClient.fetch(urlString: "https://robots.test/private/public/a")
            let secondPage = try await robotsAllowClient.fetch(urlString: "https://robots.test/private/public/b")
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let recorded = MockTransport.shared.recorded
            let robotCalls = recorded.filter { $0.url?.path == "/robots.txt" }.count
            expect(firstPage.text == "page-ok" && secondPage.text == "page-ok", "robots Allow 路径正常抓取")
            expect(robotCalls == 1 && recorded.count == 3, "同一 host 的 robots.txt 命中缓存只请求一次", "robotCalls=\(robotCalls) total=\(recorded.count)")
            expect(elapsed >= 0.045, "robots Crawl-delay 0.05s 对同一 host 请求生效", String(format: "elapsed=%.3fs", elapsed))
        } catch {
            expect(false, "8 robots 允许路径异常", error.localizedDescription)
        }
        resetRobotsMock(robotsStatus: 404)
        do {
            let ok = try await robotsClient.fetch(urlString: "https://robots404.test/page")
            expect(ok.text == "page-ok", "robots.txt 404（4xx）按允许全部处理")
        } catch {
            expect(false, "8 robots 404 异常", error.localizedDescription)
        }
        resetRobotsMock(robotsStatus: 503)
        do {
            _ = try await robotsClient.fetch(urlString: "https://robots503.test/page")
            expect(false, "robots.txt 5xx 应全禁止")
        } catch {
            let recorded = MockTransport.shared.recorded
            expect(statusCode(of: error) == 403 && recorded.count == 1, "robots.txt 5xx 保守全禁止且不发目标请求", "calls=\(recorded.count)")
        }
        MockTransport.shared.reset { request, _ in
            if request.url?.path == "/robots.txt" { return MockReply(error: URLError(.timedOut)) }
            return MockReply(status: 200, body: Data("never".utf8))
        }
        do {
            _ = try await robotsClient.fetch(urlString: "https://robotsnet.test/page")
            expect(false, "robots.txt 网络失败应全禁止")
        } catch {
            expect(statusCode(of: error) == 403 && MockTransport.shared.callCount == 1, "robots.txt 网络失败保守全禁止", "calls=\(MockTransport.shared.callCount)")
        }
        robotsClient.setRespectRobotsTxt(false)
        resetRobotsMock(robotsStatus: 503)
        do {
            let off = try await robotsClient.fetch(urlString: "https://robotsoff.test/private/page")
            expect(off.text == "page-ok" && robotsClient.isRespectingRobotsTxt() == false, "运行时关闭 robots 遵守后恢复直接抓取")
            expect(MockTransport.shared.recorded.allSatisfy { $0.url?.path != "/robots.txt" }, "关闭 robots 后不再请求 robots.txt")
        } catch {
            expect(false, "8 robots 开关异常", error.localizedDescription)
        }

        // MARK: 9. HTTP 响应缓存

        section("9. 响应缓存：Cache-Control / ETag 304 / LRU / 隔离")
        let cacheStart = Date(timeIntervalSince1970: 1_000)
        let unitCache = PeachHTTPResponseCache(configuration: .init(maxEntries: 2, maxBodyBytes: 100, maxTotalBytes: 1000, defaultTTL: 0, maxTTL: 3600))
        unitCache.store(key: "a", statusCode: 200, headers: ["Cache-Control": "max-age=60"], data: Data("aaa".utf8), finalURL: URL(string: "https://cache.test/a"), text: "aaa", encoding: "utf-8", now: cacheStart)
        unitCache.store(key: "b", statusCode: 200, headers: ["Cache-Control": "max-age=60"], data: Data("bbb".utf8), finalURL: URL(string: "https://cache.test/b"), text: "bbb", encoding: "utf-8", now: cacheStart)
        if case .fresh(let entry) = unitCache.lookup(key: "a", now: cacheStart.addingTimeInterval(30)) {
            expect(entry.text == "aaa", "max-age=60 在 30s 时命中新鲜缓存")
        } else { expect(false, "max-age 新鲜缓存应命中") }
        if case .stale(_) = unitCache.lookup(key: "a", now: cacheStart.addingTimeInterval(61)) {
            expect(true, "过期缓存返回 stale 供重验证")
        } else { expect(false, "过期缓存应返回 stale") }
        unitCache.store(key: "c", statusCode: 200, headers: ["Cache-Control": "max-age=60"], data: Data("ccc".utf8), finalURL: nil, text: "ccc", encoding: "utf-8", now: cacheStart)
        if case .miss = unitCache.lookup(key: "b", now: cacheStart) {
            expect(true, "LRU 超 maxEntries 淘汰最久未使用条目")
        } else { expect(false, "LRU 应淘汰 b") }
        let skipCache = PeachHTTPResponseCache(configuration: .init(maxEntries: 8, maxBodyBytes: 8, maxTotalBytes: 100, defaultTTL: 0, maxTTL: 60))
        skipCache.store(key: "ns", statusCode: 200, headers: ["Cache-Control": "no-store, max-age=60"], data: Data("1".utf8), finalURL: nil, text: "1", encoding: "utf-8")
        skipCache.store(key: "pv", statusCode: 200, headers: ["Cache-Control": "private, max-age=60"], data: Data("1".utf8), finalURL: nil, text: "1", encoding: "utf-8")
        skipCache.store(key: "sc", statusCode: 200, headers: ["Cache-Control": "max-age=60", "Set-Cookie": "sid=1"], data: Data("1".utf8), finalURL: nil, text: "1", encoding: "utf-8")
        skipCache.store(key: "vary", statusCode: 200, headers: ["Cache-Control": "max-age=60", "Vary": "*"], data: Data("1".utf8), finalURL: nil, text: "1", encoding: "utf-8")
        skipCache.store(key: "big", statusCode: 200, headers: ["Cache-Control": "max-age=60"], data: Data("123456789".utf8), finalURL: nil, text: "123456789", encoding: "utf-8")
        skipCache.store(key: "partial", statusCode: 206, headers: ["Cache-Control": "max-age=60"], data: Data("1".utf8), finalURL: nil, text: "1", encoding: "utf-8")
        skipCache.store(key: "etagOnly", statusCode: 200, headers: ["ETag": "W/\"1\""], data: Data("1".utf8), finalURL: nil, text: "1", encoding: "utf-8")
        expect(skipCache.stats().entries == 1, "no-store/private/Set-Cookie/Vary */超限/206 均不缓存，仅 ETag 可重验证条目入库", "\(skipCache.stats())")
        if case .stale(let e) = skipCache.lookup(key: "etagOnly") { expect(e.hasValidator, "无 max-age 但有 ETag 的条目为 stale + validator") }
        let merged = PeachHTTPResponseCache.merge304Headers(cachedHeaders: ["Content-Length": "10", "ETag": "\"v1\"", "Content-Type": "text/html"], responseHeaders: ["Content-Length": "0", "Cache-Control": "max-age=30"])
        expect(merged["Content-Length"] == "10" && merged["Cache-Control"] == "max-age=30" && merged["ETag"] == "\"v1\"", "304 合并头保留原 Content-Length 并更新缓存指令", "\(merged)")

        let clientCacheConfig = PeachHTTPClient.Configuration(
            maxAttempts: 1,
            maxResponseBytes: 1_000_000,
            responseCacheEnabled: true,
            responseCacheConfiguration: .init(maxEntries: 8, maxBodyBytes: 1024, maxTotalBytes: 4096, defaultTTL: 0, maxTTL: 60)
        )
        MockTransport.shared.reset { _, index in
            MockReply(status: 200, headers: ["Content-Type": "text/html; charset=utf-8", "Cache-Control": "max-age=60"], body: Data("cached-\(index)".utf8))
        }
        let cacheClient = makeClient(configuration: clientCacheConfig)
        do {
            let first = try await cacheClient.fetch(urlString: "https://cache.test/page")
            let second = try await cacheClient.fetch(urlString: "https://cache.test/page")
            expect(first.cacheStatus == .miss && first.text == "cached-0" && MockTransport.shared.callCount == 1, "首次 GET 未命中并写入缓存", "status=\(first.cacheStatus) calls=\(MockTransport.shared.callCount)")
            expect(second.cacheStatus == .hit && second.text == "cached-0" && second.fromCache && MockTransport.shared.callCount == 1, "第二次 GET 直接命中缓存不发网络", "status=\(second.cacheStatus) calls=\(MockTransport.shared.callCount)")
            let forced = try await cacheClient.fetch(urlString: "https://cache.test/page", cacheMode: .reloadIgnoringCache)
            expect(forced.cacheStatus == .miss && MockTransport.shared.callCount == 2 && forced.text == "cached-1", "reloadIgnoringCache 强制重新请求并刷新缓存", "status=\(forced.cacheStatus) calls=\(MockTransport.shared.callCount)")
            let hitAgain = try await cacheClient.fetch(urlString: "https://cache.test/page")
            expect(hitAgain.cacheStatus == .hit && hitAgain.text == "cached-1" && MockTransport.shared.callCount == 2, "强制刷新后的新响应可再次命中")
        } catch {
            expect(false, "9 缓存基础流程异常", error.localizedDescription)
        }

        MockTransport.shared.reset { _, index in
            if index == 0 {
                return MockReply(status: 200, headers: ["Content-Type": "text/html", "Cache-Control": "no-cache", "ETag": "\"v1\""], body: Data("etag-body".utf8))
            }
            return MockReply(status: 304, headers: ["ETag": "\"v1\"", "Cache-Control": "max-age=60"], body: Data())
        }
        let etagClient = makeClient(configuration: clientCacheConfig)
        do {
            let first = try await etagClient.fetch(urlString: "https://etag.test/page")
            let second = try await etagClient.fetch(urlString: "https://etag.test/page")
            let conditional = MockTransport.shared.recorded.last?.value(forHTTPHeaderField: "If-None-Match")
            expect(first.cacheStatus == .miss && second.cacheStatus == .revalidated && second.statusCode == 200 && second.text == "etag-body", "ETag 缓存过期后 304 重验证返回缓存正文", "first=\(first.cacheStatus) second=\(second.cacheStatus) status=\(second.statusCode)")
            expect(conditional == "\"v1\"" && MockTransport.shared.callCount == 2, "重验证请求携带 If-None-Match: \"v1\"", "conditional=\(conditional ?? "nil") calls=\(MockTransport.shared.callCount)")
            let third = try await etagClient.fetch(urlString: "https://etag.test/page")
            expect(third.cacheStatus == .hit && third.text == "etag-body" && MockTransport.shared.callCount == 2, "304 返回的新 max-age=60 使后续请求直接命中缓存")
            let stats = etagClient.responseCacheStats()
            expect(stats.revalidated == 1 && stats.hits == 1 && stats.stores == 1, "缓存统计记录 revalidated/hit/stores", "\(stats)")
        } catch {
            expect(false, "9 ETag 304 异常", error.localizedDescription)
        }

        MockTransport.shared.reset { _, _ in
            MockReply(status: 200, headers: ["Content-Type": "text/html", "Cache-Control": "max-age=60", "Set-Cookie": "sid=abc; Path=/"], body: Data("cookie-page".utf8))
        }
        let cookieCacheClient = makeClient(configuration: clientCacheConfig)
        do {
            _ = try await cookieCacheClient.fetch(urlString: "https://setcookie.test/page")
            _ = try await cookieCacheClient.fetch(urlString: "https://setcookie.test/page")
            expect(MockTransport.shared.callCount == 2 && cookieCacheClient.responseCacheStats().entries == 0, "带 Set-Cookie 响应不缓存且写 Cookie 后不再走缓存", "calls=\(MockTransport.shared.callCount) stats=\(cookieCacheClient.responseCacheStats())")
        } catch {
            expect(false, "9 Set-Cookie 异常", error.localizedDescription)
        }

        MockTransport.shared.reset { _, _ in
            MockReply(status: 200, headers: ["Content-Type": "text/html", "Cache-Control": "max-age=60"], body: Data("auth-page".utf8))
        }
        let authCacheClient = makeClient(configuration: clientCacheConfig)
        do {
            _ = try await authCacheClient.fetch(urlString: "https://authcache.test/page", headers: ["Authorization": "Bearer token"])
            _ = try await authCacheClient.fetch(urlString: "https://authcache.test/page", headers: ["Authorization": "Bearer token"])
            expect(MockTransport.shared.callCount == 2 && authCacheClient.responseCacheStats().entries == 0, "携带 Authorization 的请求不走缓存", "calls=\(MockTransport.shared.callCount)")
        } catch {
            expect(false, "9 Authorization 异常", error.localizedDescription)
        }

        MockTransport.shared.reset { _, _ in
            MockReply(status: 200, headers: ["Content-Type": "text/html", "Cache-Control": "max-age=60"], body: Data("post-page".utf8))
        }
        let postCacheClient = makeClient(configuration: clientCacheConfig)
        do {
            _ = try await postCacheClient.fetch(urlString: "https://postcache.test/api", method: "POST", body: Data("{}".utf8))
            _ = try await postCacheClient.fetch(urlString: "https://postcache.test/api", method: "POST", body: Data("{}".utf8))
            expect(MockTransport.shared.callCount == 2 && postCacheClient.responseCacheStats().entries == 0, "POST 响应不进入 HTTP 缓存", "calls=\(MockTransport.shared.callCount)")
        } catch {
            expect(false, "9 POST 异常", error.localizedDescription)
        }

        MockTransport.shared.reset { _, _ in
            MockReply(status: 200, headers: ["Content-Type": "text/html", "Cache-Control": "no-store, max-age=60"], body: Data("nostore".utf8))
        }
        let noStoreClient = makeClient(configuration: clientCacheConfig)
        do {
            _ = try await noStoreClient.fetch(urlString: "https://nostore.test/page")
            _ = try await noStoreClient.fetch(urlString: "https://nostore.test/page")
            expect(MockTransport.shared.callCount == 2 && noStoreClient.responseCacheStats().entries == 0, "Cache-Control: no-store 禁止缓存", "calls=\(MockTransport.shared.callCount)")
        } catch {
            expect(false, "9 no-store 异常", error.localizedDescription)
        }

        MockTransport.shared.reset { request, _ in
            let accept = request.value(forHTTPHeaderField: "Accept") ?? ""
            if accept.contains("json") {
                return MockReply(status: 200, headers: ["Content-Type": "application/json", "Cache-Control": "max-age=60"], body: Data("{\"ok\":true}".utf8))
            }
            return MockReply(status: 200, headers: ["Content-Type": "text/html", "Cache-Control": "max-age=60"], body: Data("<html>html</html>".utf8))
        }
        let varyAcceptClient = makeClient(configuration: clientCacheConfig)
        do {
            let json1 = try await varyAcceptClient.fetch(urlString: "https://accept.test/resource", headers: ["Accept": "application/json"])
            let json2 = try await varyAcceptClient.fetch(urlString: "https://accept.test/resource", headers: ["Accept": "application/json"])
            let html = try await varyAcceptClient.fetch(urlString: "https://accept.test/resource", headers: ["Accept": "text/html"])
            expect(json1.cacheStatus == .miss && json2.cacheStatus == .hit && html.cacheStatus == .miss, "缓存键按 Accept 隔离 JSON/HTML 表示", "calls=\(MockTransport.shared.callCount)")
            expect(MockTransport.shared.callCount == 2 && json2.text == "{\"ok\":true}" && html.text == "<html>html</html>", "不同 Accept 返回各自缓存正文")
        } catch {
            expect(false, "9 Accept 隔离异常", error.localizedDescription)
        }

        let cacheDisabledConfig = PeachHTTPClient.Configuration(maxAttempts: 1, maxResponseBytes: 1_000_000, responseCacheEnabled: false)
        MockTransport.shared.reset { _, _ in
            MockReply(status: 200, headers: ["Content-Type": "text/html", "Cache-Control": "max-age=60"], body: Data("disabled".utf8))
        }
        let cacheDisabledClient = makeClient(configuration: cacheDisabledConfig)
        do {
            _ = try await cacheDisabledClient.fetch(urlString: "https://disabled.test/page")
            _ = try await cacheDisabledClient.fetch(urlString: "https://disabled.test/page")
            expect(MockTransport.shared.callCount == 2 && cacheDisabledClient.responseCacheStats().entries == 0, "responseCacheEnabled=false 完全旁路缓存", "calls=\(MockTransport.shared.callCount)")
        } catch {
            expect(false, "9 缓存关闭异常", error.localizedDescription)
        }

        // MARK: 10. 浏览器请求头画像

        section("10. 浏览器请求头画像 / 显式覆盖 / 关闭开关")
        let desktopHeaders = PeachBrowserProfile.desktop.headers(method: "GET")
        expect(desktopHeaders["User-Agent"] == PeachHTTPClient.desktopUA && desktopHeaders["Sec-Fetch-Dest"] == "document" && desktopHeaders["Sec-Fetch-Mode"] == "navigate", "GET 导航请求默认浏览器头完整")
        expect(desktopHeaders["sec-ch-ua"]?.contains("Chrome") == true && desktopHeaders["sec-ch-ua-mobile"] == "?0" && desktopHeaders["Sec-Fetch-User"] == "?1", "桌面 Chrome Client Hints 与 Sec-Fetch-User 设置")
        let apiHeaders = PeachBrowserProfile.desktop.headers(method: "GET", explicitHeaders: ["Accept": "application/json"])
        expect(apiHeaders["Sec-Fetch-Dest"] == "empty" && apiHeaders["Sec-Fetch-Mode"] == "cors" && apiHeaders["Sec-Fetch-User"] == nil, "JSON API 请求切换 empty/cors 且不带 Sec-Fetch-User")

        MockTransport.shared.reset { _, _ in MockReply(status: 200, headers: ["Content-Type": "application/json"], body: Data("{}".utf8)) }
        let profileClient = makeClient(configuration: .init(maxAttempts: 1, maxResponseBytes: 1_000_000, responseCacheEnabled: false))
        do {
            _ = try await profileClient.fetch(urlString: "https://headers.test/api", method: "POST", headers: ["Accept": "application/json", "User-Agent": "CustomUA/1.0"], body: Data("{}".utf8))
            let request = MockTransport.shared.recorded.last
            expect(request?.value(forHTTPHeaderField: "User-Agent") == "CustomUA/1.0" && request?.value(forHTTPHeaderField: "Accept") == "application/json", "调用方显式请求头覆盖浏览器画像默认值")
            expect(request?.value(forHTTPHeaderField: "Sec-Fetch-Dest") == "empty" && request?.value(forHTTPHeaderField: "Sec-Fetch-Mode") == "cors" && request?.value(forHTTPHeaderField: "Origin") == "https://headers.test/", "非 GET 请求画像与 Origin 兼容")
            expect(request?.value(forHTTPHeaderField: "sec-ch-ua-platform") == "\"macOS\"", "Client Hint 平台头随请求发出")
        } catch {
            expect(false, "10 请求头画像异常", error.localizedDescription)
        }
        MockTransport.shared.reset { _, _ in MockReply(status: 200, headers: ["Content-Type": "text/html"], body: Data("legacy".utf8)) }
        let legacyHeaderClient = makeClient(configuration: .init(maxAttempts: 1, maxResponseBytes: 1_000_000, responseCacheEnabled: false, headerProfileEnabled: false))
        do {
            _ = try await legacyHeaderClient.fetch(urlString: "https://legacyheaders.test/page")
            let request = MockTransport.shared.recorded.last
            expect(request?.value(forHTTPHeaderField: "User-Agent") == PeachHTTPClient.desktopUA && request?.value(forHTTPHeaderField: "Sec-Fetch-Mode") == nil && request?.value(forHTTPHeaderField: "sec-ch-ua") == nil, "headerProfileEnabled=false 仅保留旧版基础头")
        } catch {
            expect(false, "10 旧版请求头回归异常", error.localizedDescription)
        }

        // MARK: 11. LinkExtractor

        section("11. LinkExtractor：URL 归一化 / 过滤 / 去重 / 站点接入规则")
        let linkBase = URL(string: "https://javarchive.com/search?q=1")!
        let linkHTML = """
        <a href="/123-abc.html?b=2&amp;a=1#frag">one</a>
        <A HREF='/123-abc.html?a=1&amp;b=2'>dupe</A>
        <a href="//cdn.example.com/path/a/../b.html">proto</a>
        <a href="https://Example.com:443/x?z=1&a=2">upper</a>
        <a href="/d/%2fpage">encoded</a>
        <a href="/image.JPG">image</a>
        <a href="mailto:a@b.com">mail</a>
        <a href="javascript:alert(1)">js</a>
        <a href="http://[bad">bad</a>
        """
        let extracted = PeachLinkExtractor.extract(from: linkHTML, baseURL: linkBase)
        expect(extracted.contains("https://javarchive.com/123-abc.html?a=1&b=2"), "相对链接解析 + &amp; 解码 + query 排序 + 去 fragment", "\(extracted)")
        expect(extracted.filter { $0.contains("123-abc.html") }.count == 1, "不同写法同一 URL 去重")
        expect(extracted.contains("https://cdn.example.com/path/b.html"), "协议相对链接解析 + .. 路径归一化")
        expect(extracted.contains("https://example.com/x?a=2&z=1"), "host 小写 + 默认端口 443 去除 + query 排序")
        expect(extracted.contains("https://javarchive.com/d/%2fpage"), "percentEncodedPath 保留 %2f 不二次编码")
        expect(!extracted.contains(where: { $0.lowercased().hasSuffix(".jpg") }), "默认拒绝图片扩展名")
        expect(!extracted.contains(where: { $0.contains("mailto:") || $0.contains("javascript:") || $0.contains("[bad") }), "拒绝非 http(s) 与非法 URL")
        expect(PeachLinkExtractor.extract(from: linkHTML, baseURL: linkBase, configuration: .init(maxLinks: 2)).count == 2, "maxLinks 限制返回数量")
        let fragmentKept = PeachLinkExtractor.extract(from: "<a href=\"/p?b=2&a=1#keep\">x</a>", baseURL: linkBase, configuration: .init(keepFragment: true))
        expect(fragmentKept == ["https://javarchive.com/p?a=1&b=2#keep"], "keepFragment=true 保留 fragment", "\(fragmentKept)")
        let domainFiltered = PeachLinkExtractor.extract(from: linkHTML, baseURL: linkBase, configuration: .init(allowDomains: ["javarchive.com"], denyExtensions: []))
        expect(domainFiltered.allSatisfy { $0.contains("javarchive.com") } && domainFiltered.count >= 2, "allowDomains 仅保留主域与子域", "\(domainFiltered)")
        let denyWins = PeachLinkExtractor.extract(from: linkHTML, baseURL: linkBase, configuration: .init(allowPatterns: ["123-abc"], denyPatterns: ["dupe"], denyExtensions: []))
        expect(denyWins == ["https://javarchive.com/123-abc.html?a=1&b=2"], "allowPatterns + denyPatterns / deny 优先", "\(denyWins)")
        let imgConfig = PeachLinkExtractorConfiguration(tags: ["img"], attributes: ["src"], denyExtensions: [])
        let images = PeachLinkExtractor.extract(from: "<img src='/a.jpg'><img data-src='/b.jpg'>", baseURL: linkBase, configuration: imgConfig)
        expect(images == ["https://javarchive.com/a.jpg"], "自定义 tags/attributes 提取", "\(images)")
        expect(!PeachLinkExtractor.matches(urlString: "https://example.com/file.pdf"), "matches 默认拒绝下载/图片扩展名")
        expect(PeachLinkExtractor.matches(urlString: "https://example.com/file.pdf", configuration: .init(denyExtensions: [])), "denyExtensions 为空时允许任意扩展名")

        let seesaaBase = URL(string: "https://seesaawiki.jp/w/sougouwiki/search?keywords=ABC-123")!
        let seesaaHTML = """
        <a href="/w/sougouwiki/d/ABC-123.html">detail1</a>
        <a href="https://seesaawiki.jp/w/sougouwiki/d/ABC-123.html">dup</a>
        <a href="/w/sougouwiki/d/%2fXYZ-999.html">encoded-detail</a>
        <a href="https://evil.example/w/sougouwiki/d/ABC-123.html">evil</a>
        """
        let seesaaConfig = PeachLinkExtractorConfiguration(allowPatterns: ["/d/|%2[fF]"], allowDomains: ["seesaawiki.jp"], maxLinks: 3)
        let seesaaLinks = PeachLinkExtractor.extract(from: seesaaHTML, baseURL: seesaaBase, configuration: seesaaConfig)
        expect(seesaaLinks.count == 2 && seesaaLinks[0] == "https://seesaawiki.jp/w/sougouwiki/d/ABC-123.html", "Seesaa 链接发现：相对路径解析 + 同域去重", "\(seesaaLinks)")
        expect(seesaaLinks.contains("https://seesaawiki.jp/w/sougouwiki/d/%2fXYZ-999.html"), "Seesaa 链接发现保留 %2f 编码路径", "\(seesaaLinks)")

        let javArchiveBase = URL(string: "https://javarchive.com/search?q=FC2-PPV-123456")!
        let javArchiveHTML = """
        <a href="/123456-foo.html?b=2&amp;a=1">hit</a>
        <a href="https://javarchive.com/999999-bar.html">other</a>
        <a href="https://evil.example/123456-foo.html">evil</a>
        <a href="/search?q=123456">search</a>
        """
        let javArchiveConfig = PeachLinkExtractorConfiguration(
            allowPatterns: ["^https://javarchive\\.com/[0-9]+-[^/?#]+\\.html(?:\\?.*)?$"],
            allowDomains: ["javarchive.com"],
            maxLinks: 64
        )
        let javArchiveLinks = PeachLinkExtractor.extract(from: javArchiveHTML, baseURL: javArchiveBase, configuration: javArchiveConfig)
        expect(javArchiveLinks == ["https://javarchive.com/123456-foo.html?a=1&b=2", "https://javarchive.com/999999-bar.html"], "JavArchive 链接发现：域名 + 路径规则 + canonical 排序过滤", "\(javArchiveLinks)")
        expect(javArchiveLinks.filter { ($0.removingPercentEncoding ?? $0).contains("123456") }.count == 1, "JavArchive 边界番号匹配唯一命中")

        // MARK: 12. 结果

        print("")
        print("fetch_sim: checks=\(totalChecks) failures=\(failures.count) logs=\(FetchSimLog.shared.total)")
        if failures.isEmpty {
            print("RESULT: PASS（抓取层九项升级全部通过）")
            exit(0)
        } else {
            print("RESULT: FAIL")
            for item in failures { print("  - \(item)") }
            exit(1)
        }
    }
}