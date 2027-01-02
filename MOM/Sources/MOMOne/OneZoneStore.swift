import Foundation

// MARK: - One 专区（LTX / FC2）

enum OneZone: String, CaseIterable, Identifiable {
    case ltx
    case fc2

    var id: String { rawValue }
    var title: String { self == .ltx ? "LTX专区" : "FC2专区" }
    var keyword: String { self == .ltx ? "LTX" : "FC2" }
    var symbol: String { self == .ltx ? "bolt.fill" : "sparkles" }
}

/// 专区共享状态：进入 One 模块即静默预载 LTX / FC2 内容并预热封面；
/// 进入专区时直接复用内存/磁盘快照与已解码封面，不再现场等待完整分页爬取。
@MainActor
final class OneZoneStore: ObservableObject {
    static let shared = OneZoneStore()

    @Published var selected: OneZone = .ltx
    @Published private(set) var results: [OneZone: [OneArticle]] = [:]
    @Published private var loadingZones = Set<OneZone>()
    @Published private var errors: [OneZone: String] = [:]

    private var loadedAt: [OneZone: Date] = [:]
    private var prefetchedArticleIDs = Set<Int>()
    private var prefetchedCount: [OneZone: Int] = [:]
    private var zonePreloadTasks: [OneZone: Task<Void, Never>] = [:]
    /// 300 秒内视为新鲜，直接复用；过期后保留旧内容同时后台刷新。
    private let freshWindow: TimeInterval = 300

    init() {
        for zone in OneZone.allCases {
            if let snapshot = OneFeedSnapshotStore.loadZoneSnapshot(keyword: zone.keyword, maxAge: nil) {
                results[zone] = snapshot.articles
                loadedAt[zone] = snapshot.savedAt
            }
        }
    }

    func items(for zone: OneZone) -> [OneArticle] {
        results[zone] ?? []
    }

    func isLoading(_ zone: OneZone) -> Bool {
        loadingZones.contains(zone)
    }

    func error(for zone: OneZone) -> String? {
        errors[zone]
    }

    /// 进入 One 模块时调用：不阻塞主界面，后台按 LTX → FC2 顺序静默拉取并预热封面。
    func preloadIfNeeded(using store: OneStore) {
        for zone in OneZone.allCases {
            if let cached = results[zone], !cached.isEmpty {
                prefetchCovers(cached, for: zone, using: store)
            }
        }
        for zone in OneZone.allCases {
            let current = results[zone] ?? []
            let last = loadedAt[zone]
            let fresh = last.map { Date().timeIntervalSince($0) < freshWindow } ?? false
            guard current.isEmpty || !fresh, zonePreloadTasks[zone] == nil else { continue }
            let force = !current.isEmpty
            zonePreloadTasks[zone] = Task { @MainActor [weak self, weak store] in
                guard let self, let store else { return }
                defer { self.zonePreloadTasks[zone] = nil }
                await self.load(zone, using: store, force: force, silent: true)
            }
        }
    }

    func load(_ zone: OneZone, using store: OneStore, force: Bool = false, silent: Bool = false) async {
        if loadingZones.contains(zone) { return }
        let current = results[zone] ?? []
        let last = loadedAt[zone]
        let fresh = last.map { Date().timeIntervalSince($0) < freshWindow } ?? false
        if !force, !current.isEmpty, fresh { return }

        loadingZones.insert(zone)
        if !silent { errors[zone] = nil }
        defer { loadingZones.remove(zone) }

        do {
            let items = try await store.zoneArticles(
                keyword: zone.keyword,
                force: force || (current.isEmpty ? false : !fresh)
            ) { [weak self] partial in
                guard let self else { return }
                self.results[zone] = partial
                self.prefetchCovers(partial, for: zone, using: store)
            }
            guard !Task.isCancelled else { return }
            if !items.isEmpty {
                results[zone] = items
                loadedAt[zone] = Date()
                errors[zone] = nil
                prefetchCovers(items, for: zone, using: store)
            } else if current.isEmpty {
                results[zone] = []
                loadedAt[zone] = Date()
            }
        } catch is CancellationError {
            // 切换专区导致的上一次请求取消不展示错误。
        } catch {
            guard !Task.isCancelled else { return }
            if !silent { errors[zone] = error.localizedDescription }
        }
    }

    /// 预热专区瀑布流首批 100 条封面，写入 OneImageLoader 内存 + 磁盘缓存。
    private func prefetchCovers(_ items: [OneArticle], for zone: OneZone, using store: OneStore, limit: Int = 100) {
        // 每个专区预热首批 100 条封面：首屏 20 多条先可见，其余在后台静默落盘；
        // 后续滚到第 100 条前全部命中内存 / 持久盘，不再现场等待。
        var budget = max(0, 100 - (prefetchedCount[zone] ?? 0))
        guard budget > 0 else { return }
        var lists: [[URL]] = []
        for article in items.prefix(limit) where budget > 0 {
            guard prefetchedArticleIDs.insert(article.id).inserted else { continue }
            let urls = store.imageURLs(for: article)
            if !urls.isEmpty {
                lists.append(urls)
                prefetchedCount[zone, default: 0] += 1
                budget -= 1
            }
        }
        guard !lists.isEmpty else { return }
        Task.detached(priority: .utility) {
            await OneImageLoader.shared.prefetch(lists, concurrency: 12)
        }
    }
}
