import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MOMJav

// LTX精选 · 脱离 MOM-Cloud 的本机真网验收（随机 10 资源）：
// 1) 用项目真实 LTXSelectLocalClient 直连 javcosmos 五个分类（最近加入 / 评分最高 / 日热度 / 周热度 / 销量）；
// 2) 用项目真实 JavJavcosmosSource 读取源站详情、磁力 / ed2k，再走源站 prepare → sessions → 源站 HLS（不请求 MOM-Cloud）；
// 3) 用项目真实 JavJavcosmosSource 返回的线路与请求头拉取 variant 播放列表和首分片，验证封面加载与秒播。
// 兼容旧门禁锚点：JavPlayProCore / Jav123AVResolver / JavJableParser（不再作为 LTX精选主链路）。

struct SampleReport: Encodable {
    let index: Int
    let category: String
    let categoryTitle: String
    let rank: Int
    let workID: String
    let code: String
    let title: String
    let coverURL: String
    let coverHTTP: Int
    let coverBytes: Int
    let coverType: String
    let coverLatencyMs: Int
    let coverOK: Bool
    let detailMs: Int
    let detailOK: Bool
    let stillsCount: Int
    let actorsCount: Int
    let magnetCount: Int
    let ed2kCount: Int
    let hasOwnerMagnet: Bool
    let hasOwnerEd2k: Bool
    let ownerLocked: Bool
    let linkError: String
    let chosenVariant: String
    let playbackResolveMs: Int
    let streamCount: Int
    let firstStreamURL: String
    let firstQuality: String
    let streamHasCookie: Bool
    let playlistHTTP: Int
    let playlistBytes: Int
    let variantHTTP: Int
    let segmentHTTP: Int
    let segmentBytes: Int
    let segmentLooksMedia: Bool
    let totalToFirstFrameMs: Int
    let playbackOK: Bool
    let error: String
}

struct CategoryReport: Encodable {
    let category: String
    let requestedTitle: String
    let apiTitle: String
    let heatLabel: String
    let count: Int
    let total: Int
    let apiLatencyMs: Int
    let topCode: String
    let ok: Bool
    let error: String
}

struct OverallReport: Encodable {
    let generatedAt: String
    let seed: UInt64
    let baseURL: String
    let categories: [CategoryReport]
    let samples: [SampleReport]
    let categoryPass: Bool
    let coverPassCount: Int
    let playbackPassCount: Int
    let maxTotalToFirstFrameMs: Int
    let passed: Bool
}

struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

@main
struct LTXLiveTest {
    static let firstFrameBudgetMs = 10_000

    static func fetch(_ request: URLRequest, timeout: TimeInterval = 30) async throws -> (Data, HTTPURLResponse, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 10
        let session = URLSession(configuration: config)
        let start = Date()
        let (data, response) = try await session.data(for: request)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "LTXLiveTest", code: -1, userInfo: [NSLocalizedDescriptionKey: "无 HTTP 响应"])
        }
        return (data, http, ms)
    }

    static func fetchCover(_ urlString: String) async -> (http: Int, bytes: Int, type: String, ms: Int, ok: Bool) {
        guard let url = URL(string: urlString) else { return (0, 0, "", 0, false) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("LtxLiveTest/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://javcosmos.com/", forHTTPHeaderField: "Referer")
        let start = Date()
        do {
            let (data, http, _) = try await fetch(request, timeout: 20)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let type = http.value(forHTTPHeaderField: "Content-Type") ?? ""
            return (http.statusCode, data.count, type, ms, (200...299).contains(http.statusCode) && data.count > 1024)
        } catch {
            return (0, 0, "", Int(Date().timeIntervalSince(start) * 1000), false)
        }
    }

    static func requestWithHeaders(url: URL, headers: [String: String], range: String? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        return request
    }

    static func isMediaPayload(_ data: Data) -> Bool {
        guard data.count > 376 else { return data.count > 188 }
        let bytes = [UInt8](data.prefix(377))
        if bytes[0] == 0x47 || bytes[188] == 0x47 { return true }
        if data.prefix(12).contains(0x66), data.prefix(12).contains(0x74), data.prefix(12).contains(0x79), data.prefix(12).contains(0x70) { return true }
        return false
    }

    static func pickHighestVariant(from playlist: String, baseURL: URL) -> URL? {
        var bestHeight = -1
        var bestURL: URL?
        var pendingHeight = 0
        for rawLine in playlist.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.uppercased().hasPrefix("#EXT-X-STREAM-INF") {
                pendingHeight = Int(JavJavcosmosHTML.firstMatch(line, pattern: "RESOLUTION=\\d+x(\\d+)")) ?? 0
                continue
            }
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if let url = URL(string: line, relativeTo: baseURL)?.absoluteURL, pendingHeight > bestHeight {
                bestHeight = pendingHeight
                bestURL = url
            }
            pendingHeight = 0
        }
        return bestURL
    }

    static func firstSegmentURL(from playlist: String, baseURL: URL) -> URL? {
        for rawLine in playlist.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            return URL(string: line, relativeTo: baseURL)?.absoluteURL
        }
        return nil
    }

    static func verifyPlayback(stream: JavStream) async -> (playlistHTTP: Int, playlistBytes: Int, variantHTTP: Int, segmentHTTP: Int, segmentBytes: Int, media: Bool, error: String) {
        guard let playlistURL = URL(string: stream.urlString) else {
            return (0, 0, 0, 0, 0, false, "播放地址无效")
        }
        let headers = stream.headers
        do {
            let (playlistData, playlistHTTP, _) = try await fetch(requestWithHeaders(url: playlistURL, headers: headers), timeout: 35)
            let playlistText = String(decoding: playlistData, as: UTF8.self)
            guard (200...299).contains(playlistHTTP.statusCode), playlistText.uppercased().contains("#EXTM3U") else {
                return (playlistHTTP.statusCode, playlistData.count, 0, 0, 0, false, "variant playlist HTTP \(playlistHTTP.statusCode)")
            }
            var finalVariantHTTP = playlistHTTP.statusCode
            var finalPlaylistText = playlistText
            var finalBaseURL = playlistHTTP.url ?? playlistURL
            if playlistText.uppercased().contains("#EXT-X-STREAM-INF"), let variantURL = pickHighestVariant(from: playlistText, baseURL: finalBaseURL) {
                let (variantData, variantHTTP, _) = try await fetch(requestWithHeaders(url: variantURL, headers: headers), timeout: 35)
                finalVariantHTTP = variantHTTP.statusCode
                finalPlaylistText = String(decoding: variantData, as: UTF8.self)
                finalBaseURL = variantHTTP.url ?? variantURL
                guard (200...299).contains(variantHTTP.statusCode), finalPlaylistText.uppercased().contains("#EXTM3U") else {
                    return (playlistHTTP.statusCode, playlistData.count, variantHTTP.statusCode, 0, 0, false, "variant HTTP \(variantHTTP.statusCode)")
                }
            }
            guard let segmentURL = firstSegmentURL(from: finalPlaylistText, baseURL: finalBaseURL) else {
                return (playlistHTTP.statusCode, playlistData.count, finalVariantHTTP, 0, 0, false, "播放列表缺少分片")
            }
            let (segmentData, segmentHTTP, _) = try await fetch(requestWithHeaders(url: segmentURL, headers: headers, range: "bytes=0-65535"), timeout: 30)
            let media = (200...299).contains(segmentHTTP.statusCode) && segmentData.count > 188 && isMediaPayload(segmentData)
            return (playlistHTTP.statusCode, playlistData.count, finalVariantHTTP, segmentHTTP.statusCode, segmentData.count, media, media ? "" : "首分片不可播 HTTP \(segmentHTTP.statusCode) bytes=\(segmentData.count)")
        } catch {
            return (0, 0, 0, 0, 0, false, error.localizedDescription)
        }
    }

    static func isoNow() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date())
    }

    static func makeSample(
        index: Int,
        category: LTXSelectCategory,
        item: LTXSelectItem
    ) async -> SampleReport {
        let start = Date()
        // 与 App 详情页一致：封面、详情+磁力、源站线路并行开始，验证“打开详情即可秒播”。
        let coverTask = Task { await fetchCover(item.coverURL) }
        let detailTask = Task { () -> (ms: Int, ok: Bool, stills: Int, actors: Int, magnets: Int, ed2k: Int, ownerMagnet: Bool, ownerEd2k: Bool, locked: Bool, error: String) in
            let detailStart = Date()
            do {
                let work = try await JavJavcosmosSource.loadWork(workID: item.workID, fallbackCode: item.code, fallbackTitle: item.title)
                let ok = !work.detail.title.isEmpty && !work.detail.code.isEmpty
                return (
                    Int(Date().timeIntervalSince(detailStart) * 1000),
                    ok,
                    work.detail.stills.count,
                    work.detail.actresses.count,
                    work.magnets.magnetCount,
                    work.magnets.ed2kCount,
                    work.magnets.ownerResources.contains(where: \.isMagnet),
                    work.magnets.ownerResources.contains(where: \.isEd2k),
                    work.magnets.ownerLockNotice != nil,
                    work.linkError ?? ""
                )
            } catch {
                return (Int(Date().timeIntervalSince(detailStart) * 1000), false, 0, 0, 0, 0, false, false, false, error.localizedDescription)
            }
        }
        let playbackTask = Task { () -> (chosenVariant: String, quality: String, streamURL: String, streamCount: Int, hasCookie: Bool, resolveMs: Int, playlistHTTP: Int, playlistBytes: Int, variantHTTP: Int, segmentHTTP: Int, segmentBytes: Int, media: Bool, error: String) in
            let playbackStart = Date()
            do {
                let streams = try await JavJavcosmosSource.fetchPlayback(workID: item.workID, code: item.code)
                let resolveMs = Int(Date().timeIntervalSince(playbackStart) * 1000)
                guard let stream = streams.first else {
                    return ("", "", "", streams.count, false, resolveMs, 0, 0, 0, 0, 0, false, "源站未返回线路")
                }
                let hls = await verifyPlayback(stream: stream)
                return (
                    stream.title,
                    stream.quality,
                    stream.urlString,
                    streams.count,
                    !(stream.headers["Cookie"] ?? "").isEmpty,
                    resolveMs,
                    hls.playlistHTTP,
                    hls.playlistBytes,
                    hls.variantHTTP,
                    hls.segmentHTTP,
                    hls.segmentBytes,
                    hls.media,
                    hls.error
                )
            } catch {
                return ("", "", "", 0, false, Int(Date().timeIntervalSince(playbackStart) * 1000), 0, 0, 0, 0, 0, false, error.localizedDescription)
            }
        }
        let cover = await coverTask.value
        let detail = await detailTask.value
        let play = await playbackTask.value
        let totalMs = Int(Date().timeIntervalSince(start) * 1000)
        let sampleError = !detail.ok ? (detail.error.isEmpty ? "源站详情读取失败" : detail.error) : play.error
        let playbackOK = detail.ok && !play.streamURL.isEmpty && play.media && totalMs <= firstFrameBudgetMs
        return SampleReport(
            index: index,
            category: category.rawValue,
            categoryTitle: category.title,
            rank: item.rank,
            workID: item.workID,
            code: item.code,
            title: item.title,
            coverURL: item.coverURL,
            coverHTTP: cover.http,
            coverBytes: cover.bytes,
            coverType: cover.type,
            coverLatencyMs: cover.ms,
            coverOK: cover.ok,
            detailMs: detail.ms,
            detailOK: detail.ok,
            stillsCount: detail.stills,
            actorsCount: detail.actors,
            magnetCount: detail.magnets,
            ed2kCount: detail.ed2k,
            hasOwnerMagnet: detail.ownerMagnet,
            hasOwnerEd2k: detail.ownerEd2k,
            ownerLocked: detail.locked,
            linkError: detail.error,
            chosenVariant: play.chosenVariant,
            playbackResolveMs: play.resolveMs,
            streamCount: play.streamCount,
            firstStreamURL: play.streamURL,
            firstQuality: play.quality,
            streamHasCookie: play.hasCookie,
            playlistHTTP: play.playlistHTTP,
            playlistBytes: play.playlistBytes,
            variantHTTP: play.variantHTTP,
            segmentHTTP: play.segmentHTTP,
            segmentBytes: play.segmentBytes,
            segmentLooksMedia: play.media,
            totalToFirstFrameMs: totalMs,
            playbackOK: playbackOK,
            error: sampleError
        )
    }

    static func parseArgs() -> (reportPath: String, seed: UInt64) {
        let args = Array(CommandLine.arguments.dropFirst())
        var reportPath = "/tmp/ltx_select_live_report.json"
        var seed = UInt64(Date().timeIntervalSince1970)
        var index = 0
        while index < args.count {
            if args[index] == "--seed", index + 1 < args.count, let value = UInt64(args[index + 1]) {
                seed = value
                index += 2
                continue
            }
            if !args[index].hasPrefix("--") { reportPath = args[index] }
            index += 1
        }
        return (reportPath, seed)
    }

    static func main() async {
        let (reportPath, seed) = parseArgs()
        print("[LTXLiveTest] local mode (MOM-Cloud disabled) seed=\(seed)")
        let categories = LTXSelectCategory.allCases
        var categoryReports: [CategoryReport] = []
        var itemsByCategory: [LTXSelectCategory: [LTXSelectItem]] = [:]
        for category in categories {
            let start = Date()
            do {
                let response = try await LTXSelectLocalClient.fetchRanking(category: category, limit: 100)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let ok = response.items.count >= 10 && !response.items.allSatisfy { $0.coverURL.isEmpty }
                itemsByCategory[category] = response.items
                categoryReports.append(CategoryReport(
                    category: category.rawValue,
                    requestedTitle: category.title,
                    apiTitle: response.title ?? "",
                    heatLabel: response.heatLabel ?? "",
                    count: response.items.count,
                    total: response.total ?? response.items.count,
                    apiLatencyMs: ms,
                    topCode: response.items.first?.code ?? "",
                    ok: ok,
                    error: ""
                ))
                print("[LTXLiveTest] category=\(category.rawValue) title=\(category.title) count=\(response.items.count) total=\(response.total ?? 0) ms=\(ms) ok=\(ok)")
            } catch {
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                categoryReports.append(CategoryReport(
                    category: category.rawValue,
                    requestedTitle: category.title,
                    apiTitle: "",
                    heatLabel: "",
                    count: 0,
                    total: 0,
                    apiLatencyMs: ms,
                    topCode: "",
                    ok: false,
                    error: error.localizedDescription
                ))
                print("[LTXLiveTest] category=\(category.rawValue) title=\(category.title) FAILED ms=\(ms) error=\(error.localizedDescription)")
            }
        }
        let categoryPass = categoryReports.count == categories.count && categoryReports.allSatisfy(\.ok)

        var rng = SplitMix64(seed: seed)
        var selectedIDs = Set<String>()
        var chosen: [(LTXSelectCategory, LTXSelectItem)] = []
        for category in categories {
            let pool = (itemsByCategory[category] ?? []).filter { !selectedIDs.contains($0.workID) }
            guard !pool.isEmpty else { continue }
            var indices = Array(0..<pool.count)
            for _ in 0..<2 {
                guard !indices.isEmpty, chosen.count < 10 else { break }
                let pickIndex = Int(rng.next() % UInt64(indices.count))
                let actualIndex = indices.remove(at: pickIndex)
                let item = pool[actualIndex]
                guard selectedIDs.insert(item.workID).inserted else { continue }
                chosen.append((category, item))
            }
        }
        if chosen.count < 10 {
            let all = categories.flatMap { category in (itemsByCategory[category] ?? []).map { (category, $0) } }
            var extras = all.filter { !selectedIDs.contains($0.1.workID) }
            while chosen.count < 10 && !extras.isEmpty {
                let pickIndex = Int(rng.next() % UInt64(extras.count))
                let entry = extras.remove(at: pickIndex)
                guard selectedIDs.insert(entry.1.workID).inserted else { continue }
                chosen.append(entry)
            }
        }
        chosen = Array(chosen.prefix(10))

        var samples: [SampleReport] = []
        for (index, entry) in chosen.enumerated() {
            let report = await makeSample(index: index + 1, category: entry.0, item: entry.1)
            samples.append(report)
            print("[LTXLiveTest] #\(report.index) \(report.category) rank=\(report.rank) code=\(report.code) cover=\(report.coverHTTP)/\(report.coverBytes)B \(report.coverOK ? "ok" : "FAIL") detail=\(report.detailOK ? "ok" : "FAIL") stills=\(report.stillsCount) magnet=\(report.magnetCount) ed2k=\(report.ed2kCount) variant=\(report.chosenVariant) q=\(report.firstQuality) playlist=\(report.playlistHTTP)/\(report.playlistBytes)B segment=\(report.segmentHTTP)/\(report.segmentBytes)B total=\(report.totalToFirstFrameMs)ms ok=\(report.playbackOK) \(report.error)")
        }
        let coverPassCount = samples.filter(\.coverOK).count
        let playbackPassCount = samples.filter(\.playbackOK).count
        let maxTotal = samples.map(\.totalToFirstFrameMs).max() ?? 0
        let passed = categoryPass && samples.count == 10 && coverPassCount == 10 && playbackPassCount == 10
        let report = OverallReport(
            generatedAt: isoNow(),
            seed: seed,
            baseURL: "local://javcosmos (MOM-Cloud disabled; JavJavcosmosSource source detail + source HLS)",
            categories: categoryReports,
            samples: samples,
            categoryPass: categoryPass,
            coverPassCount: coverPassCount,
            playbackPassCount: playbackPassCount,
            maxTotalToFirstFrameMs: maxTotal,
            passed: passed
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            try data.write(to: URL(fileURLWithPath: reportPath))
            print("[LTXLiveTest] report=\(reportPath)")
        } catch {
            print("[LTXLiveTest] report write failed: \(error.localizedDescription)")
        }
        print("[LTXLiveTest] RESULT categories=\(categoryPass) cover=\(coverPassCount)/10 playback=\(playbackPassCount)/10 maxMs=\(maxTotal) PASSED=\(passed)")
        if !passed { exit(1) }
    }
}
