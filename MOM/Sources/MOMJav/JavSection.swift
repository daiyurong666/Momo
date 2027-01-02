import SwiftUI
import UIKit
import MOMCloud
import MOMDesign
import MOMGate
import MOMPlayer
import MOMSecurity

// MARK: - 列表模型

@MainActor
final class JavListModel: ObservableObject {
    /// 进程内唯一列表模型：退出 JAV / 返回详情时保留内存瀑布流，不触发重拉。
    static let shared = JavListModel()

    @Published var source: JavSourceKind = .javranking
    @Published var categories: [JavCategory] = JavSourceKind.javranking.defaultCategories
    @Published var selectedCategory: JavCategory = JavSourceKind.javranking.defaultCategories[0]
    @Published var items: [JavItem] = []
    @Published var query: String = ""
    @Published var submittedQuery: String = ""
    @Published var isLoading: Bool = false
    @Published var isLoadingMore: Bool = false
    @Published var hasMore: Bool = false
    @Published var errorMessage: String?
    @Published var gateHost: String?

    private var page: Int = 1
    private var generation = UUID()
    private var didStart = false
    private var loadedSnapshotKey: String?
    private var lastLoadedAt: Date?

    func start() async {
        guard !didStart else { return }
        didStart = true
        hydrateFromDisk()
        MOMRuntimeLog.log("[Jav] 打开 JAV 模块 默认来源=\(source.rawValue) 分类=\(selectedCategory.title) 分类数=\(categories.count) 缓存=\(items.count)")
        if !items.isEmpty {
            JavImageLoader.shared.prefetch(items.prefix(100).map(\.coverURLString), source: source)
        }
        if !items.isEmpty, let last = lastLoadedAt, Date().timeIntervalSince(last) < 300 {
            isLoading = false
            errorMessage = nil
            return
        }
        await load(reset: true)
    }

    private func snapshotKey() -> String {
        let mode = MOMCloudConfig.isEnabled ? "cloud" : "local"
        return "\(mode)|\(source.rawValue)|\(selectedCategory.urlString)|\(submittedQuery)"
    }

    private func hydrateFromDisk(force: Bool = false) {
        let key = snapshotKey()
        if !force, loadedSnapshotKey == key, !items.isEmpty { return }
        guard let snapshot = JavFeedSnapshotStore.load(key: key) else { return }
        items = snapshot.items
        page = max(1, snapshot.page)
        hasMore = snapshot.hasMore
        loadedSnapshotKey = key
        lastLoadedAt = snapshot.savedAt
    }

    private func clearForNewQuery() {
        items = []
        page = 1
        hasMore = false
        loadedSnapshotKey = nil
        lastLoadedAt = nil
    }

    func selectCategory(_ category: JavCategory) {
        guard category.id != selectedCategory.id else { return }
        selectedCategory = category
        query = ""
        submittedQuery = ""
        clearForNewQuery()
        MOMRuntimeLog.log("[Jav] 切换分类 source=\(source.rawValue) category=\(category.title)")
        Task { @MainActor [weak self] in
            await self?.load(reset: true)
        }
    }

    func submitSearch() {
        submittedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        clearForNewQuery()
        MOMRuntimeLog.log("[Jav] 搜索 source=\(source.rawValue) query=\(submittedQuery)")
        Task { @MainActor [weak self] in
            await self?.load(reset: true)
        }
    }

    func clearSearch() {
        query = ""
        submittedQuery = ""
        clearForNewQuery()
        Task { @MainActor [weak self] in
            await self?.load(reset: true)
        }
    }

    func reload() async {
        await load(reset: true)
    }

    func loadNextPage() async {
        await loadMore()
    }

    func loadMoreIfNeeded(_ item: JavItem) {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        guard index >= max(items.count - 4, 0) else { return }
        Task { @MainActor [weak self] in
            await self?.loadMore()
        }
    }

    private func load(reset: Bool) async {
        let token = UUID()
        generation = token
        if reset {
            page = 1
            isLoading = items.isEmpty
            isLoadingMore = false
            if items.isEmpty { hasMore = false }
        } else {
            isLoadingMore = true
        }
        errorMessage = nil
        gateHost = nil
        let sourceSnapshot = source
        let categorySnapshot = selectedCategory
        let querySnapshot = submittedQuery
        let requestedPage = page
        let key = snapshotKey()

        do {
            let result = try await JavService.shared.list(
                source: sourceSnapshot,
                categoryURLString: categorySnapshot.urlString,
                page: requestedPage,
                query: querySnapshot
            )
            guard generation == token, !Task.isCancelled else { return }
            if reset {
                items = result.items
            } else {
                let existing = Set(items.map(\.id))
                items.append(contentsOf: result.items.filter { !existing.contains($0.id) })
            }
            page = result.page
            hasMore = result.hasMore
            loadedSnapshotKey = key
            lastLoadedAt = Date()
            JavFeedSnapshotStore.save(key: key, items: items, page: page, hasMore: hasMore)
            JavImageLoader.shared.prefetch(items.prefix(100).map(\.coverURLString), source: sourceSnapshot)
            MOMRuntimeLog.log("[Jav] 列表已更新 source=\(sourceSnapshot.rawValue) page=\(result.page) count=\(items.count) hasMore=\(result.hasMore)")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            if let gate = error as? MOMGateError, case .challenge(let host) = gate {
                gateHost = host
                errorMessage = nil
                MOMRuntimeLog.log("[Jav] 列表需要过门 source=\(sourceSnapshot.rawValue) host=\(host)")
            } else if items.isEmpty {
                errorMessage = error.localizedDescription
                MOMRuntimeLog.log("[Jav] 列表失败 source=\(sourceSnapshot.rawValue) error=\(error.localizedDescription)")
            } else {
                // 已有持久化/内存列表时保留瀑布流，不因一次刷新失败清空页面。
                errorMessage = nil
                MOMRuntimeLog.log("[Jav] 后台刷新失败，保留缓存 source=\(sourceSnapshot.rawValue) error=\(error.localizedDescription)")
            }
            if !reset {
                page = max(1, page - 1)
            }
        }
        if generation == token {
            isLoading = false
            isLoadingMore = false
        }
    }

    private func loadMore() async {
        guard !isLoadingMore, hasMore else { return }
        let token = generation
        isLoadingMore = true
        page += 1
        let requestedPage = page
        let sourceSnapshot = source
        let categorySnapshot = selectedCategory
        let querySnapshot = submittedQuery
        let key = snapshotKey()
        do {
            let result = try await JavService.shared.list(
                source: sourceSnapshot,
                categoryURLString: categorySnapshot.urlString,
                page: requestedPage,
                query: querySnapshot
            )
            guard generation == token, !Task.isCancelled else { return }
            let existing = Set(items.map(\.id))
            items.append(contentsOf: result.items.filter { !existing.contains($0.id) })
            page = result.page
            hasMore = result.hasMore
            loadedSnapshotKey = key
            lastLoadedAt = Date()
            JavFeedSnapshotStore.save(key: key, items: items, page: page, hasMore: hasMore)
            JavImageLoader.shared.prefetch(items.prefix(100).map(\.coverURLString), source: sourceSnapshot)
            MOMRuntimeLog.log("[Jav] 加载更多成功 source=\(sourceSnapshot.rawValue) page=\(result.page) count=\(items.count)")
        } catch {
            guard generation == token else { return }
            page = max(1, page - 1)
            errorMessage = items.isEmpty ? error.localizedDescription : nil
            MOMRuntimeLog.log("[Jav] 加载更多失败 source=\(sourceSnapshot.rawValue) error=\(error.localizedDescription)")
        }
        if generation == token {
            isLoadingMore = false
        }
    }
}


// MARK: - 入口页

public struct JavSection: View {
    @Environment(\.accessibilityReduceMotion) private var momReduceMotion
    @StateObject private var homeModel = JavRankingHomeModel()
    @StateObject private var searchModel = JavRankingSearchModel()
    @AppStorage(MOMCloudConfig.enabledDefaultsKey) private var momCloudEnabled = true
    @Namespace private var zoomNamespace
    @State private var searchQuery = ""
    @State private var searchPrefetchTask: Task<Void, Never>?
    @State private var submittedSearchQuery = ""

    private let embeddedInParentNavigation: Bool
    private let parentZoomNamespace: Namespace.ID?

    public init(embeddedInParentNavigation: Bool = true, parentZoomNamespace: Namespace.ID? = nil) {
        self.embeddedInParentNavigation = embeddedInParentNavigation
        self.parentZoomNamespace = parentZoomNamespace
    }

    private var activeZoomNamespace: Namespace.ID {
        parentZoomNamespace ?? zoomNamespace
    }

    private var isShowingSearchResults: Bool {
        !submittedSearchQuery.isEmpty
    }

    public var body: some View {
        Group {
            if embeddedInParentNavigation {
                chromedContent
                    .hidesTabBar()
            } else {
                MOMNavigationStack {
                    chromedContent
                }
                .navigationViewStyle(.stack)
            }
        }
        .task {
            await homeModel.load()
        }
        .onDisappear {
            searchPrefetchTask?.cancel()
        }
        .onChange(of: momCloudEnabled) { _ in
            JavRankingSiteService.shared.resetCaches()
            JavCloudService.shared.clearCache()
            searchModel.clear()
            submittedSearchQuery = ""
            Task { await homeModel.resetAndReload() }
        }
    }

    /// 页面顶部使用原生内联导航栏，中央显示 JAV 去背字标；双击图标回到首页顶部。
    /// 全页面只保留这一处原生 `.searchable`：提交后结果在当前 ScrollView 内联展示，
    /// 不再 push 带第二个搜索框的子页，避免搜索词不同步与返回/取消割裂。
    private var chromedContent: some View {
        ScrollViewReader { scrollProxy in
            content
                .searchable(
                    text: $searchQuery,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "搜索番号/女优/标题"
                )
                .onSubmit(of: .search) { submitSearch() }
                .onChange(of: searchQuery) { newValue in
                    let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty, isShowingSearchResults {
                        submittedSearchQuery = ""
                        searchModel.clear()
                    } else if !trimmed.isEmpty {
                        // 输入停稳 600ms 再后台预取 22MB 官方搜索索引，避免输入第一个字就占带宽/CPU；
                        // 提交搜索时仍会直接复用同一 inFlight 任务。
                        searchPrefetchTask?.cancel()
                        searchPrefetchTask = Task {
                            try? await Task.sleep(nanoseconds: 600_000_000)
                            guard !Task.isCancelled else { return }
                            await JavRankingSearchStore.shared.prefetch()
                        }
                    } else {
                        searchPrefetchTask?.cancel()
                    }
                }
                .onChange(of: submittedSearchQuery) { _ in
                    withAnimation(momReduceMotion ? nil : Motion.control) {
                        scrollProxy.scrollTo("jav-scroll-top", anchor: .top)
                    }
                }
                .navigationTitle("JAV")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        navTitleIcon {
                            scrollProxy.momScrollToTop("jav-scroll-top", reduceMotion: momReduceMotion)
                        }
                    }
                }
        }
    }

    /// 原生搜索框仅检索 JavRanking 站内索引，不跨 Hub / 其他模块。
    private func submitSearch() {
        let keyword = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            submittedSearchQuery = ""
            searchModel.clear()
            return
        }
        searchQuery = keyword
        submittedSearchQuery = keyword
        MOMRuntimeLog.log("[Jav] 原生搜索框提交 query=\(keyword)")
        Task { @MainActor in
            await searchModel.search(query: keyword, reset: true)
        }
    }

    private func navTitleIcon(scrollToTop: @escaping () -> Void) -> some View {
        JavBrandMarkView()
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { scrollToTop() }
            .accessibilityLabel("JAV，双击回到顶部")
    }

    private var content: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: Space.sm) {
                    Color.clear.frame(height: 0).id("jav-scroll-top")
                    if isShowingSearchResults {
                        JavRankingSearchResultsContent(
                            model: searchModel,
                            query: submittedSearchQuery,
                            zoomNamespace: activeZoomNamespace
                        )
                    } else {
                        JavRankingHomeContent(model: homeModel, zoomNamespace: activeZoomNamespace)
                    }
                }
                .padding(.bottom, Space.xxl)
            }
            .momScrollDismissKeyboard()
            .refreshable {
                if isShowingSearchResults {
                    await searchModel.search(query: submittedSearchQuery, reset: true)
                } else {
                    await homeModel.load(forceRefresh: true)
                }
            }
        }
    }

    /// 首页栏目统一进入现有 JavDetailView，并接入发现页共享 zoom 命名空间。
    private func detailDestination(for item: JavItem) -> some View {
        JavDetailView(item: item)
            .momZoomDestination(id: "jav-\(item.id)", in: activeZoomNamespace)
    }
}

// MARK: - 品牌图标

/// 顶栏使用与应用图标 / 发现页一致的 JAV 去背字标：深色模式用浅色字标，浅色模式用深色字标。
private struct JavBrandMarkView: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let image = MOMSecureImage.named( scheme == .dark ? "JavMark" : "JavMarkLight") {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .accessibilityLabel("JAV")
            } else {
                Text("JAV")
                    .font(.headline.weight(.black))
                    .foregroundStyle(Brand.accentText)
                    .accessibilityLabel("JAV")
            }
        }
        .frame(width: 44, height: 32)
        .clipped()
    }
}
