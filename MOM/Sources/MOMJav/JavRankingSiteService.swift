import Foundation
import MOMCloud
import MOMDesign
import MOMGate

@MainActor
final class JavRankingSiteService {
    static let shared = JavRankingSiteService()

    private let base = "https://javranking.cc"
    private let cacheDirectory: URL = {
        MOMCacheNamespace.cacheDirectory("JavRankingSite")
    }()

    private struct TimedValue<Value> {
        let value: Value
        let date: Date
    }

    private struct JavRankingHomeSnapshot: Codable {
        let data: JavRankingHomeData
        let savedAt: Date
    }

    private func freshValue<Value>(_ entry: TimedValue<Value>?, maxAge: TimeInterval = 180) -> Value? {
        guard let entry, Date().timeIntervalSince(entry.date) < maxAge else { return nil }
        return entry.value
    }

    private var homeCache: TimedValue<JavRankingHomeData>?
    private var directoryCache: TimedValue<JavRankingDirectoryData>?
    private var curatedCache: TimedValue<[JavCuratedCard]>?
    private var collectionCache: [String: JavCollectionData] = [:]
    private var actorDetailCache: [String: JavActorDetailData] = [:]
    private var makerDetailCache: [String: JavMakerDetailData] = [:]
    private var actorRankingCache: [String: JavRankingActorData] = [:]
    private var makerRankingCache: [String: JavRankingMakerData] = [:]
    private var awardedCache: [String: JavMostAwardedVideosData] = [:]
    private var uhdData: JavUHDZoneData?

    /// 切换 MOM-Cloud 开关时调用，清空内存缓存，避免关闭/开启后仍展示另一种模式的数据。
    func resetCaches() {
        homeCache = nil
        directoryCache = nil
        curatedCache = nil
        collectionCache.removeAll()
        actorDetailCache.removeAll()
        makerDetailCache.removeAll()
        actorRankingCache.removeAll()
        makerRankingCache.removeAll()
        awardedCache.removeAll()
        uhdData = nil
    }

    // MARK: - 网络与磁盘缓存

    private func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL? {
        let normalized = path.hasPrefix("/") ? path : "/" + path
        var components = URLComponents(string: base + normalized)
        if !query.isEmpty { components?.queryItems = query }
        return components?.url
    }

    private func relativePath(_ path: String, query: [URLQueryItem]) -> String {
        let normalized = path.hasPrefix("/") ? path : "/" + path
        guard !query.isEmpty else { return normalized }
        var components = URLComponents()
        components.queryItems = query
        guard let encodedQuery = components.percentEncodedQuery, !encodedQuery.isEmpty else { return normalized }
        return normalized + "?" + encodedQuery
    }

    private func cacheKey(_ key: String) -> String {
        (MOMCloudConfig.isEnabled ? "cloud-" : "local-") + key
    }

    private func fetchJSON(path: String, query: [URLQueryItem] = [], timeout: TimeInterval = 40) async throws -> Data {
        if MOMCloudConfig.isEnabled {
            return try await JavCloudService.shared.relayData(
                cloudPath: relativePath(path, query: query),
                timeout: timeout
            )
        }
        guard let url = endpoint(path, query: query) else { throw JavError.invalidURL }
        return try await JavRankingGateFetcher.fetchJSONData(
            url: url,
            headers: [
                "Accept": "application/json, text/plain, */*",
                "Referer": base + "/zh-hans/",
                "Accept-Language": "zh-CN,zh;q=0.9",
            ],
            timeout: timeout
        )
    }

    private func fetchText(path: String, query: [URLQueryItem] = [], timeout: TimeInterval = 40) async throws -> String {
        guard let url = endpoint(path, query: query) else { throw JavError.invalidURL }
        if MOMCloudConfig.isEnabled {
            return try await JavCloudService.shared.relayText(url: url, timeout: timeout)
        }
        return try await JavRankingGateFetcher.fetchHTML(
            url: url,
            headers: [
                "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                "Referer": base + "/zh-hans/",
                "Accept-Language": "zh-CN,zh;q=0.9",
            ],
            timeout: timeout
        )
    }

    private func cacheURL(_ key: String) -> URL {
        cacheDirectory.appendingPathComponent(cacheKey(key))
    }

    private func readDiskCache(_ key: String, maxAge: TimeInterval) -> Data? {
        let url = cacheURL(key)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attributes[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) < maxAge,
              let data = try? Data(contentsOf: url) else { return nil }
        return data
    }

    private func writeDiskCache(_ key: String, data: Data) {
        try? data.write(to: cacheURL(key), options: .atomic)
    }

    private func looksLikeJSON(_ data: Data) -> Bool {
        if MOMCloudConfig.isEnabled { return JavRankingGateFetcher.looksLikeJSON(data) }
        return JavRankingGateFetcher.looksLikeJSON(data)
    }

    private func cachedRemoteData(_ key: String, path: String, query: [URLQueryItem] = [], maxAge: TimeInterval, timeout: TimeInterval = 40, forceRefresh: Bool) async throws -> Data {
        if !forceRefresh, let cached = readDiskCache(key, maxAge: maxAge), looksLikeJSON(cached) { return cached }
        do {
            let data = try await fetchJSON(path: path, query: query, timeout: timeout)
            guard looksLikeJSON(data) else { throw JavError.parse("接口返回了非 JSON 数据") }
            writeDiskCache(key, data: data)
            return data
        } catch {
            if let cached = readDiskCache(key, maxAge: maxAge * 4), looksLikeJSON(cached) { return cached }
            throw error
        }
    }

    // MARK: - 首页

    func loadHome(forceRefresh: Bool = false) async throws -> JavRankingHomeData {
        if !forceRefresh, let cached = freshValue(homeCache, maxAge: 300) { return cached }
        if !forceRefresh, let snapshot = readHomeSnapshot(), Date().timeIntervalSince(snapshot.savedAt) <= 24 * 60 * 60 {
            homeCache = TimedValue(value: snapshot.data, date: snapshot.savedAt)
            let age = Date().timeIntervalSince(snapshot.savedAt)
            MOMRuntimeLog.log("[Jav] JavRanking 首页命中磁盘缓存 age=\(Int(age))s sections=\(snapshot.data.sections.count)")
            if age > 300 {
                Task { [weak self] in
                    _ = try? await self?.refreshHomeFromNetwork()
                }
            }
            return snapshot.data
        }
        return try await refreshHomeFromNetwork()
    }

    private func readHomeSnapshot() -> JavRankingHomeSnapshot? {
        guard let data = readDiskCache("home-snapshot-v2.json", maxAge: 24 * 60 * 60),
              let snapshot = try? JSONDecoder().decode(JavRankingHomeSnapshot.self, from: data),
              !snapshot.data.sections.isEmpty || !snapshot.data.rankingLinks.isEmpty else { return nil }
        return snapshot
    }

    private func writeHomeSnapshot(_ data: JavRankingHomeData, savedAt: Date) {
        let snapshot = JavRankingHomeSnapshot(data: data, savedAt: savedAt)
        guard let encoded = try? JSONEncoder().encode(snapshot) else { return }
        writeDiskCache("home-snapshot-v2.json", data: encoded)
    }

    private func refreshHomeFromNetwork() async throws -> JavRankingHomeData {
        let html = try await fetchText(path: "/zh-hans/")
        var parsed = await Task.detached(priority: .userInitiated) {
            JavRankingParser.parseHomeData(html)
        }.value
        if parsed.sections.isEmpty && parsed.rankingLinks.isEmpty && parsed.actorPreviews.isEmpty {
            if MOMCloudConfig.isEnabled {
                throw JavError.parse("MOM-Cloud 返回的 JavRanking 首页未解析到栏目")
            }
            // 直连返回 200 但只拿到年龄门空壳时，主动静默过门后重取一次。
            let passed = await JavRankingGateFetcher.ensureSitePass()
            if passed {
                let retried = try await fetchText(path: "/zh-hans/")
                parsed = await Task.detached(priority: .userInitiated) {
                    JavRankingParser.parseHomeData(retried)
                }.value
            }
        }
        guard !parsed.sections.isEmpty || !parsed.rankingLinks.isEmpty else {
            throw JavError.parse(MOMCloudConfig.isEnabled ? "MOM-Cloud 返回的 JavRanking 首页未解析到栏目" : "首页未解析到栏目")
        }
        let loadedAt = Date()
        homeCache = TimedValue(value: parsed, date: loadedAt)
        writeHomeSnapshot(parsed, savedAt: loadedAt)
        return parsed
    }

    // MARK: - 榜单目录与合集

    func loadRankingsDirectory(forceRefresh: Bool = false) async throws -> JavRankingDirectoryData {
        if !forceRefresh, let cached = freshValue(directoryCache) { return cached }
        let html = try await fetchText(path: "/zh-hans/rankings/")
        let parsed = await Task.detached(priority: .userInitiated) {
            JavRankingParser.parseRankingsDirectory(html)
        }.value
        guard !parsed.sections.isEmpty else { throw JavError.parse("未解析到榜单分组") }
        directoryCache = TimedValue(value: parsed, date: Date())
        return parsed
    }

    func loadCuratedCards(forceRefresh: Bool = false) async throws -> [JavCuratedCard] {
        if !forceRefresh, let cached = freshValue(curatedCache) { return cached }
        let html = try await fetchText(path: "/zh-hans/curated/")
        let cards = await Task.detached(priority: .userInitiated) {
            JavRankingParser.parseCuratedCards(html)
        }.value
        guard !cards.isEmpty else { throw JavError.parse("未解析到精选专栏") }
        curatedCache = TimedValue(value: cards, date: Date())
        return cards
    }

    func loadCollection(slug: String, isCurated: Bool, forceRefresh: Bool = false) async throws -> JavCollectionData {
        let key = (isCurated ? "curated-" : "ranking-") + slug
        if !forceRefresh, let cached = collectionCache[key] { return cached }
        let path = isCurated ? "/zh-hans/curated/\(slug)/" : "/zh-hans/rankings/\(slug)/"
        let html = try await fetchText(path: path)
        let parsed = await Task.detached(priority: .userInitiated) {
            JavRankingParser.parseCollection(html, isCurated: isCurated)
        }.value
        guard !parsed.items.isEmpty else { throw JavError.parse("合集内未解析到作品") }
        collectionCache[key] = parsed
        return parsed
    }

    // MARK: - 神作榜 / 4K / 女优 / 片商

    func loadMostAwardedVideos(region: String, forceRefresh: Bool = false) async throws -> JavMostAwardedVideosData {
        if !forceRefresh, let cached = awardedCache[region] { return cached }
        let filename = region == "western" ? "most-awarded-videos-western-data.json" : "most-awarded-videos-data.json"
        let data = try await cachedRemoteData("awarded-videos-\(region)-v2.json", path: "/zh-hans/\(filename)", maxAge: 12 * 3600, timeout: 60, forceRefresh: forceRefresh)
        let parsed = try await Task.detached(priority: .userInitiated) {
            try JavRankingParser.parseMostAwardedVideos(data)
        }.value
        guard !parsed.videos.isEmpty else { throw JavError.parse("神作榜数据为空") }
        awardedCache[region] = parsed
        return parsed
    }

    func loadUHDZone(page: Int, forceRefresh: Bool = false) async throws -> JavUHDZonePage {
        let target = max(1, page)
        let model: JavUHDZoneData
        if !forceRefresh, let cached = uhdData {
            model = cached
        } else {
            let data = try await cachedRemoteData(
                "uhd-zone-data-v1.json",
                path: "/zh-hans/4k-data.json",
                maxAge: 12 * 3600,
                timeout: 90,
                forceRefresh: forceRefresh
            )
            let parsed = try await Task.detached(priority: .userInitiated) {
                try JavRankingParser.parseUHDZoneData(data)
            }.value
            guard !parsed.videos.isEmpty else { throw JavError.parse("4K 专区数据为空") }
            uhdData = parsed
            model = parsed
        }
        let result = JavRankingParser.paginateUHDZone(model, page: target)
        guard !result.videos.isEmpty || result.total > 0 else { throw JavError.parse("4K 专区页面为空") }
        return result
    }

    func loadActorRanking(region: String, forceRefresh: Bool = false) async throws -> JavRankingActorData {
        if !forceRefresh, let cached = actorRankingCache[region] { return cached }
        let filename = region == "western" ? "most-awarded-actors-western-data.json" : "most-awarded-actors-data.json"
        let data = try await cachedRemoteData("actors-\(region)-v2.json", path: "/zh-hans/\(filename)", maxAge: 12 * 3600, timeout: 60, forceRefresh: forceRefresh)
        let parsed = try await Task.detached(priority: .userInitiated) {
            try JavRankingParser.parseActorRanking(data)
        }.value
        guard !parsed.actors.isEmpty else { throw JavError.parse("女优榜数据为空") }
        actorRankingCache[region] = parsed
        return parsed
    }

    func loadActorDetail(slug: String, forceRefresh: Bool = false) async throws -> JavActorDetailData {
        if !forceRefresh, let cached = actorDetailCache[slug] { return cached }
        let html = try await fetchText(path: "/zh-hans/actors/\(slug)/", timeout: 45)
        let parsed: JavActorDetailData? = await Task.detached(priority: .userInitiated) {
            JavRankingParser.parseActorDetail(html, slug: slug)
        }.value
        guard let parsed else { throw JavError.parse("女优详情解析失败") }
        actorDetailCache[slug] = parsed
        return parsed
    }

    func loadMakerRanking(region: String, forceRefresh: Bool = false) async throws -> JavRankingMakerData {
        if !forceRefresh, let cached = makerRankingCache[region] { return cached }
        let filename = region == "western" ? "most-awarded-makers-western-data.json" : "most-awarded-makers-data.json"
        let data = try await cachedRemoteData("makers-\(region)-v2.json", path: "/zh-hans/\(filename)", maxAge: 12 * 3600, timeout: 60, forceRefresh: forceRefresh)
        let parsed = try await Task.detached(priority: .userInitiated) {
            try JavRankingParser.parseMakerRanking(data)
        }.value
        guard !parsed.makers.isEmpty else { throw JavError.parse("片商榜数据为空") }
        makerRankingCache[region] = parsed
        return parsed
    }

    func loadMakerDetail(slug: String, forceRefresh: Bool = false) async throws -> JavMakerDetailData {
        if !forceRefresh, let cached = makerDetailCache[slug] { return cached }
        let html = try await fetchText(path: "/zh-hans/makers/\(slug)/", timeout: 90)
        let parsed: JavMakerDetailData? = await Task.detached(priority: .userInitiated) {
            JavRankingParser.parseMakerDetail(html, slug: slug)
        }.value
        guard let parsed else { throw JavError.parse("片商详情解析失败") }
        makerDetailCache[slug] = parsed
        return parsed
    }
}
