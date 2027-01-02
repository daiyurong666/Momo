import Foundation
import MOMDesign
import MOMCloud

// MARK: - 快闪源
/// 拉取排行榜页面并解析成条目；每次打开或刷新都会随机抽取页面、打乱后展示，并排除已展示过的 id。
/// 开启 MOM-Cloud 后，随机池、动漫/时长过滤与去重全部由云端 `/api/flash/random` 完成；
/// 关闭云端时仍使用本机 1~10 页随机 + 元数据过滤逻辑。
@MainActor
final class FlashFeedStore: ObservableObject {
    @Published private(set) var items: [FlashItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorText: String?
    @Published private(set) var hasMore = true

    /// 站点排行榜实际可翻页范围为 1~10；11 页以后只会返回同一组兜底内容。
    private let randomPages = Array(1...10)
    private var pageQueue: [Int] = []
    private var running = false
    private var lastFirstID: Int?
    private var lastError: String?

    /// 跨刷新、跨冷启动记住已经展示过的 id，避免再次抽到同一批视频。
    private var seenIDs = Set<Int>()
    private var seenOrder: [Int] = []
    private static let seenDefaultsKey = "MOMFlashRandomSeenIDs"
    private static let seenMaxCount = 3500

    /// 每页元数据并发批次：小步并发，首屏约 2 秒内完成，避免一次性打满站点。
    private static let metadataBatchSize = 20
    /// 单次刷新/续页最多连续尝试 3 个随机页面，避免整页被过滤时空转。
    private static let maxPagesPerLoad = 3
    /// 云端随机接口每次返回条数。
    private static let cloudBatchSize = 24
    /// 元数据判定缓存有效期 24 小时；过期后重新拉取，允许站点后补动漫标签纠正结果。
    private static let filterCacheTTL: TimeInterval = 24 * 60 * 60
    private static let filterCacheMaxEntries = 2000
    private static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    private static let filterCacheURL: URL? = {
        MOMCacheNamespace.supportFile("filter-cache-v2.json", in: "Flash")
    }()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.requestCachePolicy = .reloadRevalidatingCacheData
        cfg.urlCache = URLCache(
            memoryCapacity: 8 * 1024 * 1024,
            diskCapacity: 32 * 1024 * 1024,
            directory: MOMCacheNamespace.cacheDirectory("FlashFeedURLCache")
        )
        return URLSession(configuration: cfg)
    }()

    private func url(page: Int) -> URL? {
        URL(string: "https://pektino.com/zh-CN?sort=favorite&page=\(page)")
    }

    private struct FilterCacheEntry: Codable {
        let blocked: Bool
        let checkedAt: Date
    }

    private var filterCache: [String: FilterCacheEntry] = [:]

    init() {
        loadFilterCache()
        loadSeenIDs()
        pageQueue = randomPages.shuffled()
        _ = FlashCloudRandomService.clientID()
    }

    // MARK: 随机去重记录

    private func loadSeenIDs() {
        let saved = UserDefaults.standard.array(forKey: Self.seenDefaultsKey) as? [Int] ?? []
        seenOrder = Array(saved.suffix(Self.seenMaxCount))
        seenIDs = Set(seenOrder)
    }

    private func rememberSeen(_ ids: [Int]) {
        for id in ids where seenIDs.insert(id).inserted {
            seenOrder.append(id)
        }
        if seenOrder.count > Self.seenMaxCount {
            let overflow = seenOrder.count - Self.seenMaxCount
            let dropped = seenOrder.prefix(overflow)
            seenOrder.removeFirst(overflow)
            for id in dropped { seenIDs.remove(id) }
        }
        UserDefaults.standard.set(seenOrder, forKey: Self.seenDefaultsKey)
    }

    private func clearSeenIDs() {
        seenIDs.removeAll()
        seenOrder.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.seenDefaultsKey)
    }

    // MARK: 过滤判定缓存

    private func loadFilterCache() {
        guard let url = Self.filterCacheURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: FilterCacheEntry].self, from: data) else { return }
        let cutoff = Date().addingTimeInterval(-Self.filterCacheTTL)
        filterCache = decoded.filter { $0.value.checkedAt >= cutoff }
    }

    private func validCachedEntry(for code: String) -> FilterCacheEntry? {
        guard let entry = filterCache[code] else { return nil }
        if Date().timeIntervalSince(entry.checkedAt) <= Self.filterCacheTTL {
            return entry
        }
        filterCache.removeValue(forKey: code)
        return nil
    }

    private func storeCachedVerdict(blocked: Bool, for code: String) {
        filterCache[code] = FilterCacheEntry(blocked: blocked, checkedAt: Date())
    }

    private func saveFilterCache() {
        guard let url = Self.filterCacheURL else { return }
        if filterCache.count > Self.filterCacheMaxEntries {
            let sorted = filterCache.sorted { $0.value.checkedAt > $1.value.checkedAt }
            let kept = sorted.prefix(Self.filterCacheMaxEntries * 3 / 4)
            filterCache = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        guard let data = try? JSONEncoder().encode(filterCache) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: 随机页拉取

    private func fetchPage(_ page: Int) async throws -> [FlashItem] {
        guard let target = url(page: page) else { return [] }
        var request = URLRequest(url: target)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // 站点按 UA 分发移动端结构，这里固定桌面 UA，解析规则才稳定
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (data, _) = try await session.data(for: request)
        guard let html = String(data: data, encoding: .utf8) else {
            throw URLError(.cannotDecodeContentData)
        }
        return FlashParser.parse(html)
    }

    /// 从随机页队列里依次取页面，过滤动漫/短视频，并排除历史已展示 id 与当前列表 id。
    private func takeFreshFromRandomPages(maxAttempts: Int) async -> [FlashItem] {
        var attempts = 0
        while attempts < maxAttempts, !pageQueue.isEmpty {
            let page = pageQueue.removeFirst()
            attempts += 1
            do {
                let parsed = try await fetchPage(page)
                guard !parsed.isEmpty else { continue }
                let filtered = await filterItems(parsed)
                let fresh = filtered.filter { !seenIDs.contains($0.id) }
                if !fresh.isEmpty { return fresh }
            } catch {
                lastError = error.localizedDescription
                continue
            }
        }
        return []
    }

    // MARK: 对外入口

    /// 兼容旧调用：列表为空时做一次随机首屏；已有内容时只做本地重排。
    func loadFirstPageIfNeeded() async {
        guard !running else { return }
        if items.isEmpty {
            await refreshRandom()
        } else {
            reshuffle()
        }
    }

    /// 每次打开快闪或点击刷新：重新随机抽取页面、完全打乱，并排除所有已经展示过的视频。
    func refreshRandom() async {
        guard !running else { return }
        if MOMCloudFeatureFlags.isEnabled(.flash) {
            await refreshRandomFromCloud()
            return
        }
        running = true
        isLoading = true
        errorText = nil
        lastError = nil
        defer { running = false; isLoading = false }

        pageQueue = randomPages.shuffled()
        var fresh = await takeFreshFromRandomPages(maxAttempts: Self.maxPagesPerLoad)

        // 1~10 页都看过一遍后允许循环清零，再抽一轮仍随机且不与当前屏重复。
        if fresh.isEmpty {
            clearSeenIDs()
            let currentIDs = Set(items.map(\.id))
            pageQueue = randomPages.shuffled()
            fresh = await takeFreshFromRandomPages(maxAttempts: Self.maxPagesPerLoad)
            let filtered = fresh.filter { !currentIDs.contains($0.id) }
            if !filtered.isEmpty { fresh = filtered }
        }

        guard !fresh.isEmpty else {
            errorText = lastError.map { "网络请求失败：\($0)" } ?? "暂无可播放的视频"
            return
        }

        var next = fresh.shuffled()
        if next.count > 1, next.first?.id == lastFirstID {
            next.swapAt(0, Int.random(in: 1..<next.count))
        }
        items = next
        lastFirstID = next.first?.id
        rememberSeen(next.map(\.id))
        hasMore = !pageQueue.isEmpty
    }

    /// 滑到底自动续页：从剩余的随机页队列里取一页，过滤并打乱后追加，不产生重复条目。
    func loadNext() async {
        guard !running, hasMore else { return }
        if MOMCloudFeatureFlags.isEnabled(.flash) {
            await loadNextFromCloud()
            return
        }
        running = true
        isLoading = true
        errorText = nil
        lastError = nil
        defer { running = false; isLoading = false }

        let fresh = await takeFreshFromRandomPages(maxAttempts: Self.maxPagesPerLoad)
        guard !fresh.isEmpty else {
            hasMore = !pageQueue.isEmpty
            if items.isEmpty {
                errorText = lastError.map { "网络请求失败：\($0)" } ?? "暂无可播放的视频"
            }
            return
        }

        let known = Set(items.map(\.id))
        let unique = fresh.filter { !known.contains($0.id) }
        guard !unique.isEmpty else {
            hasMore = !pageQueue.isEmpty
            return
        }
        items.append(contentsOf: unique.shuffled())
        rememberSeen(unique.map(\.id))
        hasMore = !pageQueue.isEmpty
    }

    // MARK: 云端随机源

    private func applyRandomBatch(_ fresh: [FlashItem]) {
        // 云端随机池不知道本机历史记录，这里再按本地 seenIDs 过滤，整批都看过时才原样展示避免空屏。
        let unseen = fresh.filter { !seenIDs.contains($0.id) }
        var next = (unseen.isEmpty ? fresh : unseen).shuffled()
        if next.count > 1, next.first?.id == lastFirstID {
            next.swapAt(0, Int.random(in: 1..<next.count))
        }
        items = next
        lastFirstID = next.first?.id
        rememberSeen(next.map(\.id))
        hasMore = true
    }

    private func localFallbackRandom() async -> [FlashItem] {
        pageQueue = randomPages.shuffled()
        return await takeFreshFromRandomPages(maxAttempts: Self.maxPagesPerLoad)
    }

    private func appendUnique(_ fresh: [FlashItem]) -> Bool {
        let known = Set(items.map(\.id))
        let unique = fresh.filter { !known.contains($0.id) && !seenIDs.contains($0.id) }
        guard !unique.isEmpty else { return false }
        items.append(contentsOf: unique.shuffled())
        rememberSeen(unique.map(\.id))
        hasMore = true
        return true
    }

    private func refreshRandomFromCloud() async {
        running = true
        isLoading = true
        errorText = nil
        defer { running = false; isLoading = false }

        // 冷启动预加载已完成时直接复用同一批已预热视频，不再二次请求云端。
        if let preloaded = await FlashPreloadCenter.shared.takePreloaded(), !preloaded.isEmpty {
            applyRandomBatch(preloaded)
            return
        }

        do {
            let batch = try await FlashCloudRandomService.fetch(limit: Self.cloudBatchSize)
            let items = batch.items
            if !items.isEmpty {
                FlashVideoAssetCache.shared.prewarmNeighbors(in: items, around: 0)
                FlashThumbnailCache.shared.prefetchNeighbors(in: items, around: 0)
            }
            var fresh = batch.items
            if fresh.isEmpty {
                // 云端空池/已走完一轮时直接回退本机，避免再发第二次注定为空的云端请求。
                fresh = await localFallbackRandom()
            }
            guard !fresh.isEmpty else {
                errorText = lastError.map { "云端快闪加载失败：\($0)" } ?? "暂无可播放的视频"
                return
            }
            applyRandomBatch(fresh)
        } catch is CancellationError {
            return
        } catch {
            // 云端超时/网络错误同样立即回退本机，不把等待停留在错误提示上。
            let fresh = await localFallbackRandom()
            guard !fresh.isEmpty else {
                errorText = "云端快闪加载失败：\(error.localizedDescription)"
                return
            }
            applyRandomBatch(fresh)
        }
    }

    private func loadNextFromCloud() async {
        running = true
        isLoading = true
        errorText = nil
        defer { running = false; isLoading = false }

        do {
            let batch = try await FlashCloudRandomService.fetch(limit: Self.cloudBatchSize)
            if batch.items.isEmpty || !appendUnique(batch.items) {
                let local = await localFallbackRandom()
                guard appendUnique(local) else {
                    hasMore = false
                    return
                }
            }
        } catch is CancellationError {
            return
        } catch {
            let local = await localFallbackRandom()
            guard appendUnique(local) else {
                hasMore = false
                errorText = "云端快闪续页失败：\(error.localizedDescription)"
                return
            }
        }
    }

    /// 首页列表 → 时长/关键词过滤 → 并行元数据补判动漫标签 → 返回保留下来的条目。
    private func filterItems(_ candidates: [FlashItem]) async -> [FlashItem] {
        let prelim = candidates.filter { FlashContentFilter.allowsBeforeMetadata($0) }
        guard !prelim.isEmpty else { return [] }

        var allowedIDs = Set<Int>()
        var pending: [(id: Int, code: String)] = []

        for item in prelim {
            guard let code = item.urlCode, !code.isEmpty else {
                // 缺少 url_cd 无法查询元数据，保留已通过列表过滤的条目。
                allowedIDs.insert(item.id)
                continue
            }
            if let cached = validCachedEntry(for: code) {
                if !cached.blocked { allowedIDs.insert(item.id) }
                continue
            }
            pending.append((item.id, code))
        }

        if !pending.isEmpty {
            let session = self.session
            var cursor = 0
            while cursor < pending.count {
                let end = min(cursor + Self.metadataBatchSize, pending.count)
                let batch = Array(pending[cursor..<end])

                let results = await withTaskGroup(of: (Int, String, Bool?).self) { group -> [(Int, String, Bool?)] in
                    for row in batch {
                        let request = Self.metadataRequest(for: row.code)
                        group.addTask {
                            do {
                                let (data, response) = try await session.data(for: request)
                                guard let http = response as? HTTPURLResponse,
                                      (200..<300).contains(http.statusCode),
                                      let metadata = FlashContentFilter.parseMetadata(data) else {
                                    return (row.id, row.code, nil)
                                }
                                return (row.id, row.code, FlashContentFilter.isBlocked(metadata: metadata))
                            } catch {
                                return (row.id, row.code, nil)
                            }
                        }
                    }
                    var collected: [(Int, String, Bool?)] = []
                    for await result in group {
                        collected.append(result)
                    }
                    return collected
                }

                for (id, code, blocked) in results {
                    if let blocked {
                        storeCachedVerdict(blocked: blocked, for: code)
                        if !blocked { allowedIDs.insert(id) }
                    } else {
                        // 元数据请求失败时不误删已通过时长/关键词过滤的条目；下次刷新会重新判定。
                        allowedIDs.insert(id)
                    }
                }
                cursor = end
            }
            saveFilterCache()
        }

        return prelim.filter { allowedIDs.contains($0.id) }
    }

    private static func metadataRequest(for code: String) -> URLRequest {
        let encoded = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        let url = URL(string: "https://pektino.com/api/media/\(encoded)")
            ?? URL(string: "https://pektino.com/zh-CN")!
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        return request
    }

    /// 自动刷新：与手动刷新一致，重新随机抽取页面并打乱，不重复已展示内容。
    func refreshFromScratch() async {
        await refreshRandom()
    }

    /// 本地重排兜底：确保重排后第一条不再与上一次相同。
    func reshuffle() {
        guard items.count > 1 else { return }
        items.shuffle()
        if items.first?.id == lastFirstID {
            items.swapAt(0, Int.random(in: 1..<items.count))
        }
        lastFirstID = items.first?.id
    }

    func retry() async {
        errorText = nil
        if items.isEmpty {
            await refreshRandom()
        } else {
            await loadNext()
        }
    }
}