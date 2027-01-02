import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct RealCrawlProbeMain {
    static func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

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
            if !condition {
                failures += 1
                print("  [FAIL] \(name)\(detail.isEmpty ? "" : " ← \(detail)")")
            } else {
                print("  [PASS] \(name)\(detail.isEmpty ? "" : " (\(detail))")")
            }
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
        if proxyPool == nil {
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
        print("== MOM 真站完整解析验证：Seesaa / JavArchive（PeachHTTPClient + PeachLinkExtractor + AdaptiveSelector，proxy=\(proxy)）==")

        // MARK: Seesaa 搜索 -> 生产规则链接提取 -> 详情抓取 -> 番号与表格解析
        do {
            let code = "SSIS-001"
            let searchURL = "https://seesaawiki.jp/w/sougouwiki/search?keywords=\(code)"
            let started = ProcessInfo.processInfo.systemUptime
            let search = try await client.fetch(urlString: searchURL, timeout: 25, allowBrowserFallback: false)
            let searchMs = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            print("  seesaa search: status=\(search.statusCode) bytes=\(search.data.count) chars=\(search.text.count) encoding=\(search.encoding) \(searchMs)ms")
            expect(search.statusCode == 200 && search.text.count > 500, "Seesaa 搜索页 HTTP 200 且正文非空", "status=\(search.statusCode) chars=\(search.text.count)")

            let seesaaConfig = PeachLinkExtractorConfiguration(allowPatterns: ["/d/|%2[fF]"], allowDomains: ["seesaawiki.jp"], maxLinks: 3)
            let links = PeachLinkExtractor.extract(from: search.text, baseURL: search.finalURL ?? URL(string: searchURL), configuration: seesaaConfig)
            print("  seesaa links: count=\(links.count) \(links.prefix(3).joined(separator: " | "))")
            expect(!links.isEmpty && links.count <= 3, "Seesaa LinkExtractor 提取 1~3 个详情链接", "\(links.count)")
            expect(links.allSatisfy { $0.contains("seesaawiki.jp") && ($0.contains("/d/") || $0.lowercased().contains("%2f")) }, "Seesaa 链接全部符合生产 allowPatterns/allowDomains")

            if let fp = try? PeachAdaptiveSelector.capture(in: search.text, cssSelector: "a[href*=\"/d/\"]", siteKey: "seesaawiki.jp", baseURL: search.finalURL ?? URL(string: searchURL)) {
                let relocated = try? PeachAdaptiveSelector.relocate(in: search.text, fingerprint: fp, threshold: 0.7, baseURL: search.finalURL ?? URL(string: searchURL))
                expect(fp.tag == "a" && !fp.text.isEmpty, "Seesaa 真站 DOM 捕获自适应指纹", "tag=\(fp.tag) text=\(String(fp.text.prefix(30)))")
                expect(relocated != nil && (relocated?.href?.contains("/d/") ?? false), "Seesaa 真站 DOM 指纹可重定位", "score=\(String(format: "%.2f", relocated?.score ?? 0))")
            } else {
                expect(false, "Seesaa 真站 DOM 捕获自适应指纹", "未找到 a[href*=\"/d/\"]")
            }

            var exactPageFound = false
            var fetchedDetails = 0
            var parsedTitle = ""
            var parsedCellsFound = false
            for link in links {
                do {
                    let detail = try await client.fetch(urlString: link, timeout: 25, allowBrowserFallback: false)
                    fetchedDetails += 1
                    let upper = detail.text.uppercased()
                    let exact = upper.contains(code.uppercased())
                    print("  seesaa detail: status=\(detail.statusCode) bytes=\(detail.data.count) exact=\(exact) encoding=\(detail.encoding) url=\(link)")
                    if detail.statusCode == 200 && detail.text.count > 500 {
                        if exact { exactPageFound = true }
                        let rows = regexGroups("<tr[^>]*>([\\s\\S]{0,8192}?)</tr>", in: detail.text)
                        var parsedCells: [String]?
                        for rowGroup in rows {
                            guard rowGroup.count > 1 else { continue }
                            let rowText = stripTags(rowGroup[1])
                            guard rowText.uppercased().contains(code.uppercased()) else { continue }
                            let cells = regexGroups("<t[dh][^>]*>([\\s\\S]{0,4096}?)</t[dh]>", in: rowGroup[1])
                            if cells.count >= 5 {
                                let cleaned = cells.map { stripTags($0.first ?? "") }
                                if let codeIndex = cleaned.firstIndex(where: { $0.uppercased().contains(code.uppercased()) }) {
                                    let title = cleaned.dropFirst(codeIndex + 1).first(where: { !$0.isEmpty }) ?? ""
                                    let date = cleaned.first(where: { $0.range(of: "^[0-9]{4}/[0-9]{2}/[0-9]{2}$", options: .regularExpression) != nil }) ?? ""
                                    parsedCells = [cleaned[codeIndex], title, date]
                                    break
                                }
                            }
                        }
                        if let cells = parsedCells, cells.count >= 3 {
                            parsedTitle = cells[1]
                            print("  seesaa parsed: code=\(cells[0]) title=\(parsedTitle.prefix(80)) date=\(cells[2])")
                            parsedCellsFound = true
                            expect(!cells[1].isEmpty && !cells[2].isEmpty, "Seesaa 详情页命中番号并解析表格标题日期", "rows=\(rows.count)")
                            break
                        }
                    }
                } catch {
                    print("  seesaa detail fetch error url=\(link) error=\(error.localizedDescription)")
                }
            }
            expect(fetchedDetails >= 1, "Seesaa 至少抓取 1 个详情页", "\(fetchedDetails)")
            expect(exactPageFound && parsedCellsFound, "Seesaa 详情页精确命中 \(code) 且解析出表格")
            if let snapshot = proxyPool?.snapshot().first {
                print("  seesaa pool: uses=\(snapshot.uses) successes=\(snapshot.successes) failures=\(snapshot.failures)")
            }
        } catch {
            expect(false, "Seesaa 真站解析异常", error.localizedDescription)
        }

        // MARK: JavArchive 搜索 -> 生产规则链接提取 -> 边界番号过滤 -> 详情抓取 -> 标题/封面解析
        do {
            let digits = "5020151"
            let searchURL = "https://javarchive.com/search?q=FC2-PPV-\(digits)"
            let started = ProcessInfo.processInfo.systemUptime
            let search = try await client.fetch(urlString: searchURL, timeout: 25, allowBrowserFallback: false)
            let searchMs = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            print("  javarchive search: status=\(search.statusCode) bytes=\(search.data.count) chars=\(search.text.count) encoding=\(search.encoding) \(searchMs)ms")
            expect(search.statusCode == 200 && search.text.count > 500, "JavArchive 搜索页 HTTP 200 且正文非空", "status=\(search.statusCode) chars=\(search.text.count)")

            let javConfig = PeachLinkExtractorConfiguration(
                allowPatterns: ["^https://javarchive\\.com/[0-9]+-[^/?#]+\\.html(?:\\?.*)?$"],
                allowDomains: ["javarchive.com"],
                maxLinks: 64
            )
            let allLinks = PeachLinkExtractor.extract(from: search.text, baseURL: search.finalURL ?? URL(string: searchURL), configuration: javConfig)
            let boundary = "(?<!\\d)\(digits)(?!\\d)"
            let filtered = allLinks.filter { candidate in
                let decoded = candidate.removingPercentEncoding ?? candidate
                return (try? NSRegularExpression(pattern: boundary))?.firstMatch(in: decoded, range: NSRange(location: 0, length: (decoded as NSString).length)) != nil
            }
            let chosen = Array(filtered.prefix(4))
            print("  javarchive links: extracted=\(allLinks.count) filtered=\(filtered.count) chosen=\(chosen)")
            expect(allLinks.count >= 1, "JavArchive LinkExtractor 真站提取链接", "\(allLinks.count)")
            expect(allLinks.allSatisfy { $0.hasPrefix("https://javarchive.com/") && $0.hasSuffix(".html") }, "JavArchive 链接全部符合生产 allowPatterns")
            expect(!chosen.isEmpty, "JavArchive 边界番号过滤命中 \(digits)", "filtered=\(filtered.count)")

            if let fp = try? PeachAdaptiveSelector.capture(in: search.text, cssSelector: "a[href*=\"\(digits)\"]", siteKey: "javarchive.com", baseURL: search.finalURL ?? URL(string: searchURL)) {
                let relocated = try? PeachAdaptiveSelector.relocate(in: search.text, fingerprint: fp, threshold: 0.7, baseURL: search.finalURL ?? URL(string: searchURL))
                expect(fp.tag == "a" && relocated != nil, "JavArchive 真站 DOM 指纹捕获与重定位", "tag=\(fp.tag) score=\(String(format: "%.2f", relocated?.score ?? 0))")
            } else {
                expect(false, "JavArchive 真站 DOM 指纹捕获与重定位", "未找到 a[href*=\"\(digits)\"]")
            }

            if let first = chosen.first {
                let detail = try await client.fetch(urlString: first, timeout: 25, allowBrowserFallback: false)
                print("  javarchive detail: status=\(detail.statusCode) bytes=\(detail.data.count) url=\(first)")
                expect(detail.statusCode == 200 && detail.text.count > 500, "JavArchive 详情页 HTTP 200 且正文非空")
                let headings = regexGroups("<h1[^>]*>([\\s\\S]*?)</h1>", in: detail.text)
                let heading = stripTags(headings.first?.dropFirst().first ?? "")
                let boundaryHit = (try? NSRegularExpression(pattern: boundary))?.firstMatch(in: heading, range: NSRange(location: 0, length: (heading as NSString).length)) != nil
                print("  javarchive parsed: heading=\(heading.prefix(80))")
                expect(!heading.isEmpty && boundaryHit, "JavArchive 详情页 H1 命中边界番号")
                let coverPatterns = [
                    "<div[^>]*class=\"[^\"]*fisrst_sc[^\"]*\"[^>]*>[\\s\\S]*?<img[^>]*src=\"([^\"]+)\"",
                    "<img[^>]*itemprop=\"image\"[^>]*src=\"([^\"]+)\"",
                    "<img[^>]*src=\"([^\"]+)\"[^>]*itemprop=\"image\"",
                ]
                var covers: [String] = []
                for pattern in coverPatterns {
                    for group in regexGroups(pattern, in: detail.text) where group.count > 1 {
                        let value = group[1]
                        if !value.isEmpty && !covers.contains(value) { covers.append(value) }
                    }
                }
                expect(!covers.isEmpty, "JavArchive 详情页解析封面图", "\(covers.count) covers")
                if let cover = covers.first { print("  javarchive cover: \(cover.prefix(120))") }
            } else {
                expect(false, "JavArchive 详情页抓取", "无过滤命中链接")
            }
            if let snapshot = proxyPool?.snapshot().first {
                print("  javarchive pool: uses=\(snapshot.uses) successes=\(snapshot.successes) failures=\(snapshot.failures)")
            }
        } catch {
            expect(false, "JavArchive 真站解析异常", error.localizedDescription)
        }

        print("real_crawl_probe: checks=\(checks) failures=\(failures)")
        exit(failures == 0 ? 0 : 1)
    }
}