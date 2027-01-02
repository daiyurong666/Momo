import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

struct BenchRow: Codable {
    let code: String
    let slug: String
    let title: String
    let detailURL: String
    let hlsURL: String
    let kind: String
    let searchMs: Int
    let detailMs: Int
    let masterMs: Int
    let variantMs: Int
    let firstSegmentMs: Int
    let startupMs: Int
    let prewarmMs: Int
    let firstSegmentBytes: Int
    let instantPlay: Bool
    let ok: Bool
    let error: String
}

struct BenchReport: Codable {
    let generatedAt: String
    let origin: String
    let listURL: String
    let seed: UInt64
    let candidateCount: Int
    let sampledCodes: [String]
    let requestedCount: Int
    let resolvedCount: Int
    let playableCount: Int
    let instantPlayCount: Int
    let instantPlayThresholdMs: Int
    let rows: [BenchRow]
    let failure: String?
}

private struct HelperResponse: Decodable {
    let ok: Bool
    let status: Int
    let ms: Int
    let body_b64: String
    let node: String?
    let error: String?
}

private struct HelperRequest: Encodable {
    let url: String
    let headers: [String: String]
    let timeout: Double
}

private let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
private let instantThresholdMs = 1000

private func stamp() -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: Date())
}

private func fetchViaHelper(
    session: URLSession,
    helperURL: URL,
    url: URL,
    headers: [String: String],
    timeout: TimeInterval
) async throws -> (data: Data, http: HTTPURLResponse, ms: Int) {
    var request = URLRequest(url: helperURL)
    request.httpMethod = "POST"
    request.timeoutInterval = max(40, timeout + 25)
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(HelperRequest(
        url: url.absoluteString,
        headers: headers,
        timeout: timeout
    ))
    let started = Date()
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
        throw NSError(domain: "JableBench", code: 1, userInfo: [NSLocalizedDescriptionKey: "本机抓取助手无响应"])
    }
    let helper = try JSONDecoder().decode(HelperResponse.self, from: data)
    let elapsed = Int(Date().timeIntervalSince(started) * 1000)
    guard helper.ok else {
        throw NSError(domain: "JableBench", code: helper.status == 0 ? 599 : helper.status, userInfo: [
            NSLocalizedDescriptionKey: helper.error?.isEmpty == false ? helper.error! : "抓取助手请求失败"
        ])
    }
    guard let body = Data(base64Encoded: helper.body_b64),
          let target = HTTPURLResponse(url: url, statusCode: helper.status, httpVersion: "HTTP/1.1", headerFields: nil) else {
        throw NSError(domain: "JableBench", code: 1, userInfo: [NSLocalizedDescriptionKey: "抓取助手响应解码失败"])
    }
    return (body, target, helper.ms > 0 ? helper.ms : elapsed)
}

private func fetchData(
    session: URLSession,
    helperURL: URL?,
    url: URL,
    headers: [String: String],
    timeout: TimeInterval = 20
) async throws -> (data: Data, http: HTTPURLResponse, ms: Int) {
    if let helperURL {
        return try await fetchViaHelper(session: session, helperURL: helperURL, url: url, headers: headers, timeout: timeout)
    }
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.timeoutInterval = timeout
    request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
    request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
    for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
    let started = Date()
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else {
        throw NSError(domain: "JableBench", code: 1, userInfo: [NSLocalizedDescriptionKey: "非 HTTP 响应"])
    }
    let elapsed = max(1, Int(Date().timeIntervalSince(started) * 1000))
    return (data, http, elapsed)
}

private func fetchText(session: URLSession, helperURL: URL?, url: URL, headers: [String: String], timeout: TimeInterval = 20) async throws -> (text: String, ms: Int, status: Int, bytes: Int) {
    let result = try await fetchData(session: session, helperURL: helperURL, url: url, headers: headers, timeout: timeout)
    let body = String(data: result.data, encoding: .utf8) ?? ""
    guard (200...299).contains(result.http.statusCode) else {
        let preview = body.replacingOccurrences(of: "\n", with: " ").prefix(160)
        throw NSError(domain: "JableBench", code: result.http.statusCode, userInfo: [
            NSLocalizedDescriptionKey: "HTTP \(result.http.statusCode) \(preview)"
        ])
    }
    return (body, result.ms, result.http.statusCode, result.data.count)
}

private func playlistURLs(in text: String, base: URL) -> [URL] {
    var result: [URL] = []
    for rawLine in text.components(separatedBy: .newlines) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty || line.hasPrefix("#") { continue }
        if let url = URL(string: line, relativeTo: base)?.absoluteURL {
            result.append(url)
        }
    }
    return result
}

private func isMasterPlaylist(_ text: String) -> Bool {
    text.contains("#EXT-X-STREAM-INF") && !text.contains("#EXTINF")
}

private func runBench(count: Int, seed: UInt64, listURL: URL, outPath: String?, requestTimeout: TimeInterval, maxConsecutiveFailures: Int, helperURL: URL?) async -> Int32 {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = max(45, requestTimeout + 25)
    configuration.timeoutIntervalForResource = max(240, requestTimeout * 12)
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpMaximumConnectionsPerHost = 6
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }

    var reportRows: [BenchRow] = []
    var sampledCodes: [String] = []
    var candidates: [JavJableVideoCard] = []
    var failureText: String?

    do {
        let list = try await fetchText(
            session: session,
            helperURL: helperURL,
            url: listURL,
            headers: ["Referer": "\(JavJableParser.origin)/", "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"],
            timeout: requestTimeout
        )
        candidates = JavJableParser.parseVideoCards(list.text)
        var seen = Set<String>()
        let coded = candidates.filter { card in
            !card.code.isEmpty && seen.insert(card.code.uppercased()).inserted
        }
        guard coded.count >= count else {
            throw NSError(domain: "JableBench", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Jable 列表仅解析到 \(coded.count) 个番号，不足 \(count) 个（HTML 长度 \(list.text.count)）"
            ])
        }
        var rng = SeededRNG(seed: seed)
        let picked = Array(coded.shuffled(using: &rng).prefix(count))
        sampledCodes = picked.map(\.code)
        FileHandle.standardError.write(Data("[jable_bench] transport=\(helperURL == nil ? "direct" : "helper") candidates=\(coded.count) sampled=\(sampledCodes.count) seed=\(seed)\n".utf8))

        var consecutiveFailures = 0
        for (index, card) in picked.enumerated() {
            let code = card.code.uppercased()
            var row = BenchRow(
                code: code, slug: card.slug, title: card.title,
                detailURL: "", hlsURL: "", kind: "",
                searchMs: 0, detailMs: 0, masterMs: 0, variantMs: 0, firstSegmentMs: 0,
                startupMs: 0, prewarmMs: 0, firstSegmentBytes: 0, instantPlay: false, ok: false, error: ""
            )
            do {
                guard let searchURL = JavJableParser.searchURL(for: code) else {
                    throw NSError(domain: "JableBench", code: 3, userInfo: [NSLocalizedDescriptionKey: "searchURL 生成失败"])
                }
                let search = try await fetchText(session: session, helperURL: helperURL, url: searchURL, headers: [
                    "Referer": "\(JavJableParser.origin)/",
                    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                ], timeout: requestTimeout)
                guard let hit = JavJableParser.matchSearchResult(search.text, code: code) else {
                    throw NSError(domain: "JableBench", code: 4, userInfo: [NSLocalizedDescriptionKey: "搜索页未匹配番号（cards=\(JavJableParser.parseVideoCards(search.text).count)）"])
                }
                let detail = try await fetchText(session: session, helperURL: helperURL, url: hit.detailURL, headers: [
                    "Referer": "\(JavJableParser.origin)/",
                    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                ], timeout: requestTimeout)
                guard let hlsString = JavJableParser.extractHLSURL(from: detail.text),
                      let hlsURL = URL(string: hlsString) else {
                    throw NSError(domain: "JableBench", code: 5, userInfo: [NSLocalizedDescriptionKey: "详情页未提取到 HLS/MP4（HTML 长度 \(detail.text.count)）"])
                }
                let mediaHeaders = [
                    "Referer": hit.detailURL.absoluteString,
                    "Origin": JavJableParser.origin,
                    "Accept": "*/*",
                ]
                let master = try await fetchText(session: session, helperURL: helperURL, url: hlsURL, headers: mediaHeaders, timeout: requestTimeout)
                let lower = hlsString.lowercased()
                let kind = lower.contains(".mp4") ? "mp4" : "m3u8"
                var variantMs = 0
                var firstSegmentMs = 0
                var firstSegmentBytes = 0
                var startupMs = master.ms
                var prewarmMs = master.ms

                if kind == "m3u8" {
                    if isMasterPlaylist(master.text) {
                        let variants = Array(playlistURLs(in: master.text, base: hlsURL).prefix(2))
                        guard !variants.isEmpty else {
                            throw NSError(domain: "JableBench", code: 6, userInfo: [NSLocalizedDescriptionKey: "主播放列表没有 variant"])
                        }
                        for (variantIndex, variant) in variants.enumerated() {
                            let variantResult = try await fetchText(session: session, helperURL: helperURL, url: variant, headers: mediaHeaders, timeout: requestTimeout)
                            variantMs += variantResult.ms
                            prewarmMs += variantResult.ms
                            let segments = Array(playlistURLs(in: variantResult.text, base: variant).prefix(3))
                            for (segIndex, segment) in segments.enumerated() {
                                let seg = try await fetchData(session: session, helperURL: helperURL, url: segment, headers: mediaHeaders, timeout: max(requestTimeout, 25))
                                guard (200...299).contains(seg.http.statusCode), !seg.data.isEmpty else {
                                    throw NSError(domain: "JableBench", code: 7, userInfo: [
                                        NSLocalizedDescriptionKey: "分片 HTTP \(seg.http.statusCode) bytes=\(seg.data.count)"
                                    ])
                                }
                                prewarmMs += seg.ms
                                if firstSegmentBytes == 0 && variantIndex == 0 && segIndex == 0 {
                                    firstSegmentMs = seg.ms
                                    firstSegmentBytes = seg.data.count
                                    startupMs = master.ms + variantResult.ms + seg.ms
                                }
                            }
                        }
                    } else {
                        let segments = Array(playlistURLs(in: master.text, base: hlsURL).prefix(3))
                        guard !segments.isEmpty else {
                            throw NSError(domain: "JableBench", code: 6, userInfo: [NSLocalizedDescriptionKey: "媒体播放列表没有分片"])
                        }
                        for (segIndex, segment) in segments.enumerated() {
                            let seg = try await fetchData(session: session, helperURL: helperURL, url: segment, headers: mediaHeaders, timeout: max(requestTimeout, 25))
                            guard (200...299).contains(seg.http.statusCode), !seg.data.isEmpty else {
                                throw NSError(domain: "JableBench", code: 7, userInfo: [
                                    NSLocalizedDescriptionKey: "分片 HTTP \(seg.http.statusCode) bytes=\(seg.data.count)"
                                ])
                            }
                            prewarmMs += seg.ms
                            if firstSegmentBytes == 0 && segIndex == 0 {
                                firstSegmentMs = seg.ms
                                firstSegmentBytes = seg.data.count
                                startupMs = master.ms + seg.ms
                            }
                        }
                    }
                } else {
                    firstSegmentMs = master.ms
                    firstSegmentBytes = master.bytes
                    startupMs = master.ms
                    prewarmMs = master.ms
                }

                let instant = firstSegmentBytes > 0 && startupMs <= instantThresholdMs
                row = BenchRow(
                    code: code, slug: hit.slug, title: hit.title,
                    detailURL: hit.detailURL.absoluteString, hlsURL: hlsString, kind: kind,
                    searchMs: search.ms, detailMs: detail.ms, masterMs: master.ms,
                    variantMs: variantMs, firstSegmentMs: firstSegmentMs,
                    startupMs: startupMs, prewarmMs: prewarmMs, firstSegmentBytes: firstSegmentBytes,
                    instantPlay: instant, ok: true, error: ""
                )
            } catch {
                let current = row
                row = BenchRow(
                    code: current.code, slug: current.slug, title: current.title,
                    detailURL: current.detailURL, hlsURL: current.hlsURL, kind: current.kind,
                    searchMs: current.searchMs, detailMs: current.detailMs, masterMs: current.masterMs,
                    variantMs: current.variantMs, firstSegmentMs: current.firstSegmentMs,
                    startupMs: current.startupMs, prewarmMs: current.prewarmMs, firstSegmentBytes: current.firstSegmentBytes,
                    instantPlay: false, ok: false, error: error.localizedDescription
                )
            }
            reportRows.append(row)
            if row.ok { consecutiveFailures = 0 } else { consecutiveFailures += 1 }
            let status = row.ok ? (row.instantPlay ? "INSTANT" : "SLOW") : "FAIL"
            FileHandle.standardError.write(Data("[jable_bench] \(index + 1)/\(picked.count) \(row.code) \(status) startup=\(row.startupMs)ms prewarm=\(row.prewarmMs)ms firstSeg=\(row.firstSegmentMs)ms bytes=\(row.firstSegmentBytes) err=\(row.error)\n".utf8))
            if maxConsecutiveFailures > 0, consecutiveFailures >= maxConsecutiveFailures, index + 1 < picked.count {
                let abortText = "aborted after \(consecutiveFailures) consecutive failures"
                failureText = abortText
                FileHandle.standardError.write(Data("[jable_bench] ABORT \(abortText)\n".utf8))
                break
            }
            if let outPath {
                let partial = BenchReport(
                    generatedAt: stamp(), origin: JavJableParser.origin, listURL: listURL.absoluteString,
                    seed: seed, candidateCount: candidates.count, sampledCodes: sampledCodes,
                    requestedCount: count, resolvedCount: reportRows.filter(\.ok).count,
                    playableCount: reportRows.filter { $0.firstSegmentBytes > 0 }.count,
                    instantPlayCount: reportRows.filter(\.instantPlay).count,
                    instantPlayThresholdMs: instantThresholdMs, rows: reportRows, failure: failureText
                )
                let partialEncoder = JSONEncoder()
                partialEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let partialData = try? partialEncoder.encode(partial) {
                    try? partialData.write(to: URL(fileURLWithPath: outPath), options: .atomic)
                }
            }
        }
    } catch {
        failureText = error.localizedDescription
        FileHandle.standardError.write(Data("[jable_bench] FATAL \(error.localizedDescription)\n".utf8))
    }

    let report = BenchReport(
        generatedAt: stamp(),
        origin: JavJableParser.origin,
        listURL: listURL.absoluteString,
        seed: seed,
        candidateCount: candidates.count,
        sampledCodes: sampledCodes,
        requestedCount: count,
        resolvedCount: reportRows.filter(\.ok).count,
        playableCount: reportRows.filter { $0.firstSegmentBytes > 0 }.count,
        instantPlayCount: reportRows.filter(\.instantPlay).count,
        instantPlayThresholdMs: instantThresholdMs,
        rows: reportRows,
        failure: failureText
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
        if let outPath {
            try? data.write(to: URL(fileURLWithPath: outPath), options: .atomic)
        }
        print(text)
    }
    if failureText != nil { return 2 }
    let instant = report.rows.filter(\.instantPlay).count
    return instant == count ? 0 : 1
}

@main
struct JableBenchMain {
    static func main() async {
        var count = 20
        var seed: UInt64 = UInt64(Date().timeIntervalSince1970) % 100_000_000 + 1
        var listURL = URL(string: "https://jable.tv/latest-updates/")!
        var outPath: String?
        var requestTimeout: TimeInterval = 20
        var maxConsecutiveFailures = 0
        var helperURL: URL?
        let args = CommandLine.arguments
        var index = 1
        while index < args.count {
            switch args[index] {
            case "--count":
                if index + 1 < args.count, let value = Int(args[index + 1]) { count = value; index += 1 }
            case "--seed":
                if index + 1 < args.count, let value = UInt64(args[index + 1]) { seed = value; index += 1 }
            case "--list-url":
                if index + 1 < args.count, let value = URL(string: args[index + 1]) { listURL = value; index += 1 }
            case "--out":
                if index + 1 < args.count { outPath = args[index + 1]; index += 1 }
            case "--request-timeout":
                if index + 1 < args.count, let value = Double(args[index + 1]), value > 0 { requestTimeout = value; index += 1 }
            case "--max-fail":
                if index + 1 < args.count, let value = Int(args[index + 1]), value >= 0 { maxConsecutiveFailures = value; index += 1 }
            case "--fetch-helper":
                if index + 1 < args.count, let value = URL(string: args[index + 1]) { helperURL = value; index += 1 }
            default:
                break
            }
            index += 1
        }
        let code = await runBench(count: count, seed: seed, listURL: listURL, outPath: outPath, requestTimeout: requestTimeout, maxConsecutiveFailures: maxConsecutiveFailures, helperURL: helperURL)
        exit(code)
    }
}
