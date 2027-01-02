import SwiftUI
import Foundation
import MOMDesign
import MOMPlayer

// MARK: - 播放入口
struct HGPlaybackRequest: Identifiable {
    let id = UUID()
    let videoID: String
    let title: String
    let episode: Int
    let totalEpisodes: Int
    let preparedPlan: MOMPlayerPlan?
}

// MARK: - 首页 Store
@MainActor
final class HGStore: ObservableObject {
    @Published var selectedCategory: HGCategory = HGCategory.all[2]
    @Published var items: [HGItem] = []
    @Published var isLoading = false
    @Published var errorText: String?
    @Published var hasMore = true
    @Published var topics: [HGTopic] = []
    @Published var topicsLoaded = false
    @Published var toast: String?
    @Published var playback: HGPlaybackRequest?
    @Published var searchText: String = ""

    private let service = HGService.shared
    private var page = 1
    private var generation = 0
    private var loadTask: Task<Void, Never>?
    private var hasStarted = false

    init() {}

    /// 首页海报流的滚动记忆键；切换分类回到顶部，同一分类从详情返回时恢复原偏移。
    var feedScrollKey: String {
        "huangguo|\(selectedCategory.id)|\(trimmedSearchText)"
    }

    var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isSearching: Bool { !trimmedSearchText.isEmpty }

    /// 原生顶部搜索框提交：走黄果站内搜索接口，清空后回到当前分类列表。
    func submitSearch() async {
        MOMScrollOffsetMemory.shared.set(0, for: feedScrollKey)
        await loadCategory(reset: true)
    }

    /// 首页直接起播也要遵循详情页写下的「自动下一集」偏好。
    var autoNext: Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: HGDetailStore.autoNextKey) != nil {
            return defaults.bool(forKey: HGDetailStore.autoNextKey)
        }
        return true
    }

    deinit {
        loadTask?.cancel()
    }

    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        async let topics: Void = loadTopics()
        async let category: Void = loadCategory(reset: true)
        _ = await (topics, category)
        checkPublishLinesIfDue()
    }

    func selectCategory(_ category: HGCategory) async {
        guard category != selectedCategory else { return }
        MOMScrollOffsetMemory.shared.set(0, for: "huangguo|\(category.id)")
        selectedCategory = category
        await loadCategory(reset: true)
    }

    func reload() async {
        await loadCategory(reset: true)
    }

    func loadTopics() async {
        guard !topicsLoaded else { return }
        topicsLoaded = true
        do {
            topics = try await service.loadTopics()
            HGImageLoader.shared.warm(topics.map(\.coverRemote), limit: 12, concurrency: 4)
        } catch {
            topicsLoaded = false
        }
    }

    func loadCategory(reset: Bool) async {
        loadTask?.cancel()
        generation += 1
        let currentGeneration = generation
        if reset {
            page = 1
            hasMore = true
            items = []
        }
        let keyword = isSearching ? trimmedSearchText : nil
        guard hasMore else { return }
        isLoading = true
        errorText = nil
        let route = routeForPage(page)
        loadTask = Task { @MainActor in
            do {
                let result = try await service.loadItems(route: route, query: keyword)
                guard !Task.isCancelled, currentGeneration == generation else { return }
                if reset {
                    items = result
                } else {
                    let existing = Set(items.map(\.id))
                    items.append(contentsOf: result.filter { !existing.contains($0.id) })
                }
                hasMore = keyword == nil && result.count >= 20
                page += 1
                HGImageLoader.shared.warm(items.map(\.coverRemote), limit: 100)
                isLoading = false
                if items.isEmpty { errorText = keyword == nil ? "该分类当前没有内容" : "没有找到相关短剧" }
            } catch {
                guard !Task.isCancelled, currentGeneration == generation else { return }
                isLoading = false
                if reset { items = [] }
                errorText = message(error)
            }
        }
        await loadTask?.value
    }

    func loadMoreIfNeeded(current item: HGItem) {
        guard item.id == items.last?.id, hasMore, !isLoading else { return }
        Task { await loadCategory(reset: false) }
    }

    func loadRank(_ kind: HGRankKind) async throws -> [HGItem] {
        try await service.rankItems(kind: kind)
    }

    func loadTopicItems(_ topic: HGTopic) async throws -> [HGItem] {
        try await service.topicItems(slug: topic.slug)
    }

    func play(_ item: HGItem, episode: Int) {
        playback = HGPlaybackRequest(
            videoID: item.id,
            title: item.title,
            episode: max(1, episode),
            totalEpisodes: item.episodeCount,
            preparedPlan: nil
        )
    }

    func flash(_ text: String) {
        toast = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if toast == text { toast = nil }
        }
    }

    private func routeForPage(_ page: Int) -> String {
        let route = selectedCategory.route
        if route.contains("page=1") {
            return route.replacingOccurrences(of: "page=1", with: "page=\(page)")
        }
        if route.contains("page=") { return route }
        return route + (route.contains("?") ? "&" : "?") + "page=\(page)&size=30"
    }

    private func checkPublishLinesIfDue() {
        Task {
            _ = try? await service.checkPublishKeywordLines(forced: false)
        }
    }

    private func message(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let text = localized.errorDescription, !text.isEmpty {
            return text
        }
        return error.localizedDescription
    }
}

// MARK: - 详情 Store
@MainActor
final class HGDetailStore: ObservableObject {
    static let autoNextKey = "PeachHuangguo.autoNext"

    @Published var item: HGItem
    @Published var detail: HGDetail?
    @Published var episodes: [HGEpisode] = []
    @Published var isLoading = false
    @Published var errorText: String?
    @Published var isLiked = false
    @Published var isCollected = false
    @Published var isFollowing = false
    @Published var actionBusy = false
    @Published var toast: String?
    @Published var playback: HGPlaybackRequest?
    @Published var isPreparingPlayback = false
    @Published var selectedEpisode = 1
    @Published var autoNext: Bool
    @Published var ascending = true
    @Published var lineStatus: String?

    private let service = HGService.shared
    private var loaded = false
    private var autoLineTask: Task<Void, Never>?

    init(item: HGItem) {
        self.item = item
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.autoNextKey) != nil {
            autoNext = defaults.bool(forKey: Self.autoNextKey)
        } else {
            autoNext = true
        }
        isLiked = defaults.bool(forKey: "MOMHuangguo.local.like.\(item.id)")
        isCollected = defaults.bool(forKey: "MOMHuangguo.local.collect.\(item.id)")
        isFollowing = defaults.bool(forKey: "MOMHuangguo.local.follow.\(item.id)")
    }

    deinit {
        autoLineTask?.cancel()
    }

    var authorID: String { detail?.authorID ?? "" }

    var orderedEpisodes: [HGEpisode] {
        episodes.sorted { ascending ? $0.number < $1.number : $0.number > $1.number }
    }

    var resumeText: String {
        let seconds = ProgressStore.read(videoID: item.id, episode: selectedEpisode)
        guard seconds > 1 else { return "" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    var currentEpisode: HGEpisode? {
        episodes.first { $0.number == selectedEpisode }
    }

    func load() async {
        guard !loaded else { return }
        loaded = true
        isLoading = true
        errorText = nil
        do {
            let value = try await service.loadDetail(item: item)
            detail = value
            item = value.item
            episodes = value.episodes
            if let first = orderedEpisodes.first { selectedEpisode = first.number }
            isLoading = false
            HGImageLoader.shared.warm([item.coverRemote], limit: 1)
            scheduleAutoLineSelection()
        } catch {
            isLoading = false
            errorText = message(error)
        }
    }

    func retry() async {
        loaded = false
        await load()
    }

    func selectEpisode(_ episode: HGEpisode) {
        selectedEpisode = episode.number
    }

    func toggleEpisodeOrder() {
        withAnimation(Motion.press) {
            ascending.toggle()
        }
    }

    func toggleAutoNext() {
        autoNext.toggle()
        UserDefaults.standard.set(autoNext, forKey: Self.autoNextKey)
    }

    func play(episode: Int? = nil) {
        let value = episode ?? selectedEpisode
        selectedEpisode = value
        guard !isPreparingPlayback else { return }
        let videoID = item.id
        let title = item.title
        let total = max(episodes.count, item.episodeCount)
        isPreparingPlayback = true
        Task { @MainActor in
            defer { isPreparingPlayback = false }
            do {
                let plan = try await HGPlaybackPlanBuilder.make(
                    videoID: videoID,
                    title: title,
                    episode: max(1, value),
                    totalEpisodes: max(1, total)
                )
                // 详情页不再做首帧预检：预检会把 HLS 的正常起播判成失败，
                // 用户点一次却停在详情页。直接进播放器，由播放器真实起播/换源。
                HGLog.write("播放点击（无预检）video=\(videoID) ep=\(value) sources=\(plan.sources.count)")
                playback = HGPlaybackRequest(
                    videoID: videoID,
                    title: title,
                    episode: max(1, value),
                    totalEpisodes: max(1, total),
                    preparedPlan: plan
                )
            } catch {
                toast = error.localizedDescription
            }
        }
    }

    func toggleLike() async {
        isLiked.toggle()
        persistFlag("like", value: isLiked)
    }

    func toggleCollect() async {
        isCollected.toggle()
        persistFlag("collect", value: isCollected)
    }

    func toggleFollow() async {
        guard !authorID.isEmpty else { return }
        isFollowing.toggle()
        persistFlag("follow", value: isFollowing)
    }

    private func persistFlag(_ action: String, value: Bool) {
        UserDefaults.standard.set(value, forKey: "MOMHuangguo.local.\(action).\(item.id)")
    }

    func flash(_ text: String) {
        toast = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if toast == text { toast = nil }
        }
    }

    private func scheduleAutoLineSelection() {
        autoLineTask?.cancel()
        lineStatus = "正在自动测速并优选最低延迟线路…"
        autoLineTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, !Task.isCancelled else { return }
            let result = await self.service.autoSelectLine()
            guard !Task.isCancelled else { return }
            if result.reachable {
                let host = URL(string: result.line)?.host ?? result.line
                self.lineStatus = "已自动选择最低延迟线路：\(host)"
            } else {
                self.lineStatus = "自动测速未找到可用线路；请检查本机网络或手动切换线路"
            }
        }
    }

    private func message(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let text = localized.errorDescription, !text.isEmpty {
            return text
        }
        return error.localizedDescription
    }
}

struct HGLineAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var confirmsRemoveDead: Bool = false
}

// MARK: - 线路面板 Store
@MainActor
final class HGLineStore: ObservableObject {
    @Published var lines: [String] = []
    @Published var probes: [String: HGLineProbe] = [:]
    @Published var isRefreshing = false
    @Published var isProbing = false
    @Published var message: String?
    @Published var deadLines: [String] = []
    @Published var currentLine: String
    @Published var summary: String
    @Published var alert: HGLineAlert?

    private let service = HGService.shared

    init() {
        currentLine = service.baseURLString
        summary = service.publishKeywordSummaryText
        lines = service.lineCandidates
    }

    func reload() {
        currentLine = service.baseURLString
        summary = service.publishKeywordSummaryText
        lines = service.lineCandidates
        if let status = service.lastProbeStatus { probes = status }
    }

    func refresh() async {
        isRefreshing = true
        message = nil
        lines = await service.refreshLineCandidates()
        summary = service.publishKeywordSummaryText
        currentLine = service.baseURLString
        isRefreshing = false
    }

    func probe() async {
        isProbing = true
        message = nil
        let results = await service.probeLineCandidates(lines)
        probes = Dictionary(uniqueKeysWithValues: results.map { ($0.line, $0) })
        isProbing = false
        let reachable = results.filter(\.reachable).count
        message = "已检测 \(results.count) 条，\(reachable) 条可用"
    }

    func select(_ line: String) {
        service.selectLine(line)
        reload()
        message = "已切换到 \(line)"
    }

    func custom(_ line: String) {
        service.setCustomLine(line)
        reload()
        message = "已保存自定义线路"
    }

    func autoSelect() async {
        isProbing = true
        message = "正在测速并选择最快线路…"
        let result = await service.autoSelectLine()
        reload()
        isProbing = false
        message = result.reachable ? "已选择 \(result.line)" : "没有找到可用线路，请检查网络"
    }

    func reset() {
        service.resetToAutomaticLine()
        reload()
        message = "已恢复自动线路"
    }

    func remove(_ line: String) {
        service.removeLines([line])
        lines.removeAll { $0 == line }
        message = "已删除线路"
    }

    func checkPublishLines() async {
        isRefreshing = true
        message = nil
        do {
            let newLines = try await service.checkPublishKeywordLines(forced: true)
            await refresh()
            let feedback = newLines.isEmpty ? "发布页没有发现新增线路" : "新增 \(newLines.count) 条线路：\n\(newLines.joined(separator: "\n"))"
            message = newLines.isEmpty ? "发布页没有新增线路" : "新增 \(newLines.count) 条线路"
            alert = HGLineAlert(title: "发布页核对", message: feedback)
        } catch {
            isRefreshing = false
            message = error.localizedDescription
            alert = HGLineAlert(title: "发布页核对失败", message: error.localizedDescription)
        }
    }

    func probeDead() async {
        isProbing = true
        message = "正在检测既有线路…"
        let dead = await service.probeExistingLines()
        deadLines = dead
        isProbing = false
        if dead.isEmpty {
            message = "全部线路可用"
            alert = HGLineAlert(title: "检测失效完成", message: "全部线路可用")
            return
        }
        // 只把结果交给用户确认，不在用户未确认时自动删除。
        message = "发现 \(dead.count) 条不可用线路，确认后可删除"
        alert = HGLineAlert(
            title: "检测到 \(dead.count) 条失效线路",
            message: "以下线路当前不可用：\n\(dead.joined(separator: "\n"))\n\n是否删除这些失效线路？",
            confirmsRemoveDead: true
        )
    }

    func removeDead() {
        guard !deadLines.isEmpty else { return }
        service.removeLines(deadLines)
        let removed = deadLines
        deadLines = []
        lines.removeAll { removed.contains($0) }
        message = "已删除 \(removed.count) 条失效线路"
    }
}