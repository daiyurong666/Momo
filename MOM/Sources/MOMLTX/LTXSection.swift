import SwiftUI
import UIKit
import Combine
import MOMCloud
import MOMDesign

// MARK: - 列表模型

@MainActor
final class LTXCatalogModel: ObservableObject {
    @Published var items: [LTXItem] = []
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var isSyncing = false
    @Published var isRefreshing = false
    @Published var hasMore = true
    @Published var total = 0
    @Published var errorMessage: String?
    @Published var statusHint = ""
    @Published var syncHint = ""
    @Published var lastSyncedAt: Date?
    @Published var searchResults: [LTXItem] = []
    @Published var isSearching = false
    @Published var searchError: String?

    private var offset = 0
    private var generation = UUID()
    private var searchGeneration = UUID()
    private var didStart = false
    private var monitorTask: Task<Void, Never>?
    private var storeObserver: AnyCancellable?
    private var syncStateObserver: AnyCancellable?
    private let pageSize = 60
    private static let monitorInterval: UInt64 = 12 * 60 * 60 * 1_000_000_000

    init() {
        lastSyncedAt = LTXCatalogStore.shared.lastSyncAt
        isSyncing = LTXCatalogStore.shared.isSyncing
        storeObserver = LTXCatalogStore.shared.$syncGeneration
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.refreshVisibleItemsFromStore()
                }
            }
        syncStateObserver = LTXCatalogStore.shared.$syncSummary
            .combineLatest(LTXCatalogStore.shared.$isSyncing)
            .sink { [weak self] summary, syncing in
                Task { @MainActor in
                    guard !MOMCloudConfig.isEnabled else { return }
                    self?.isSyncing = syncing
                    if !summary.isEmpty { self?.syncHint = summary }
                }
            }
    }

    deinit {
        monitorTask?.cancel()
    }

    func start() async {
        guard !didStart else { return }
        didStart = true
        if MOMCloudConfig.isEnabled {
            await load(reset: true)
            return
        }
        await LTXCatalogStore.shared.loadIfNeededAsync()
        await load(reset: true)
        startMonitorIfNeeded()
    }

    func reload() async {
        isRefreshing = true
        defer { isRefreshing = false }
        if MOMCloudConfig.isEnabled {
            await load(reset: true)
        } else {
            await syncAndReload(force: true)
        }
    }

    /// 切换 MOM-Cloud 开关：清空列表、搜索状态与定时同步，立即按新模式重新加载。
    func resetAndReload() async {
        monitorTask?.cancel()
        monitorTask = nil
        generation = UUID()
        searchGeneration = UUID()
        items = []
        total = 0
        offset = 0
        hasMore = true
        isLoading = false
        isLoadingMore = false
        isRefreshing = false
        isSyncing = false
        errorMessage = nil
        statusHint = ""
        syncHint = ""
        lastSyncedAt = nil
        searchResults = []
        isSearching = false
        searchError = nil
        didStart = true
        if MOMCloudConfig.isEnabled {
            await load(reset: true)
        } else {
            await LTXCatalogStore.shared.loadIfNeededAsync()
            await load(reset: true)
            startMonitorIfNeeded()
        }
    }

    func loadMoreIfNeeded(_ item: LTXItem) async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        guard let index = items.firstIndex(where: { $0.code == item.code }) else { return }
        guard index >= max(items.count - 5, 0) else { return }
        await load(reset: false)
    }

    /// 搜索：本机模式读内置目录；MOM-Cloud 模式异步请求云端全字段搜索（番号/标题/女优/标签）。
    func performSearch(query: String) async {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = UUID()
        searchGeneration = token
        guard !keyword.isEmpty else {
            searchResults = []
            isSearching = false
            searchError = nil
            return
        }
        if !MOMCloudConfig.isEnabled {
            let local = await LTXService.shared.search(keyword, limit: 200)
            guard searchGeneration == token else { return }
            searchResults = local
            isSearching = false
            searchError = nil
            return
        }
        isSearching = true
        searchError = nil
        do {
            let cloud = try await LTXCloudService.shared.search(keyword, limit: 200)
            guard searchGeneration == token, !Task.isCancelled else { return }
            searchResults = cloud
            isSearching = false
            if cloud.isEmpty { statusHint = "" }
        } catch is CancellationError {
            if searchGeneration == token { isSearching = false }
        } catch {
            guard searchGeneration == token else { return }
            searchResults = []
            isSearching = false
            searchError = error.localizedDescription
            MOMRuntimeLog.log("[LTX][Cloud] 搜索失败 q=\(keyword) error=\(error.localizedDescription)")
        }
    }

    private func refreshVisibleItemsFromStore() {
        guard !MOMCloudConfig.isEnabled else { return }
        guard !isLoading else { return }
        let store = LTXCatalogStore.shared
        if !items.isEmpty {
            let updated = items.map { store.item(code: $0.code) ?? $0 }
            if updated != items { items = updated }
        }
        if store.total != total { total = store.total }
        if store.lastSyncAt != lastSyncedAt { lastSyncedAt = store.lastSyncAt }
        if !store.syncSummary.isEmpty { syncHint = store.syncSummary }
    }

    private func startMonitorIfNeeded() {
        guard monitorTask == nil, !MOMCloudConfig.isEnabled else { return }
        monitorTask = Task { [weak self] in
            await self?.syncAndReload(force: false)
            while !Task.isCancelled {
                let interval = TimeInterval(Self.monitorInterval / 1_000_000_000)
                let last = LTXCatalogStore.shared.lastSyncAt
                let elapsed = last.map { Date().timeIntervalSince($0) } ?? interval
                let remaining = max(300, interval - elapsed)
                let nanos = UInt64(remaining * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                if Task.isCancelled { break }
                await self?.syncAndReload(force: false)
            }
        }
    }

    private func syncAndReload(force: Bool) async {
        if MOMCloudConfig.isEnabled {
            await load(reset: true)
            return
        }
        let beforeTotal = total
        let beforeGeneration = LTXCatalogStore.shared.syncGeneration
        isSyncing = true
        await LTXCatalogStore.shared.syncIfNeeded(force: force)
        let store = LTXCatalogStore.shared
        isSyncing = store.isSyncing
        syncHint = store.syncSummary
        lastSyncedAt = store.lastSyncAt
        let itemsChanged = store.syncGeneration != beforeGeneration
        if store.total != beforeTotal || itemsChanged || force {
            await load(reset: true)
        } else {
            refreshVisibleItemsFromStore()
        }
    }

    /// 每次重新进入 LTX 专区时触发一次自动新鲜度检查（Store 内 12 秒防抖，已过门走 snapshot 轻量校验）。
    func entryCheck() async {
        guard didStart else { return }
        if MOMCloudConfig.isEnabled {
            if items.isEmpty { await load(reset: true) }
            return
        }
        await syncAndReload(force: false)
    }

    /// App 从后台回到前台：若当前停在 LTX 专区，自动检查一次最新目录。
    func handleAppBecameActive() async {
        guard didStart else { return }
        if MOMCloudConfig.isEnabled { return }
        await syncAndReload(force: false)
    }

    private func load(reset: Bool) async {
        let token = UUID()
        generation = token
        let cloudEnabled = MOMCloudConfig.isEnabled
        if reset {
            offset = 0
            isLoading = items.isEmpty
            isLoadingMore = false
            hasMore = true
            errorMessage = nil
        } else {
            isLoadingMore = true
        }
        if reset, items.isEmpty {
            statusHint = cloudEnabled ? "正在从 MOM-Cloud 加载 LTX 目录…" : "正在加载 LTX 目录…"
        }
        let requestedOffset = offset
        do {
            let page: LTXCatalogPage
            if cloudEnabled {
                page = try await LTXCloudService.shared.catalog(offset: requestedOffset, limit: pageSize)
            } else {
                page = try await LTXService.shared.catalog(offset: requestedOffset, limit: pageSize)
            }
            guard generation == token, !Task.isCancelled else { return }
            if reset {
                items = page.items
            } else {
                let existing = Set(items.map(\.code))
                items.append(contentsOf: page.items.filter { !existing.contains($0.code) })
            }
            total = page.total
            offset = requestedOffset + page.items.count
            hasMore = page.hasMore && !page.items.isEmpty
            errorMessage = nil
            statusHint = ""
            if cloudEnabled {
                syncHint = ""
                syncHint = "MOM-Cloud 云端目录 · 共 \(page.total) 条"
            } else if syncHint.isEmpty {
                syncHint = "共 \(page.total) 条 · 每次进入自动检查最新目录"
            }
            LTXCoverCache.shared.prefetch(Array(page.items.prefix(60)).map(\.coverURLString))
            MOMRuntimeLog.log("[LTX] \(cloudEnabled ? "MOM-Cloud" : "内置")列表已更新 offset=\(requestedOffset) 收到=\(page.items.count) 累计=\(items.count) total=\(page.total) hasMore=\(hasMore)")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            if reset || items.isEmpty {
                errorMessage = error.localizedDescription
                MOMRuntimeLog.log("[LTX] \(cloudEnabled ? "MOM-Cloud" : "内置")列表读取失败 offset=\(requestedOffset) error=\(error.localizedDescription)")
            } else {
                statusHint = "加载更多失败：\(error.localizedDescription)"
                MOMRuntimeLog.log("[LTX] 加载更多失败 offset=\(requestedOffset) error=\(error.localizedDescription)")
            }
        }
        if generation == token {
            isLoading = false
            isLoadingMore = false
        }
    }
}

// MARK: - LTX 专区入口页

/// 发现 → 模块 → LTX 专区：内置全量目录 + 运行期监控 sitemap 新增并自动同步。
/// 顶部固定搜索栏（不依赖导航栏 searchable 布局，zoom 返回不闪烁）；
/// 右上角「更多」聚合 过门 / 刷新 / 导出；顶部摘要显示资源总数与实时更新状态。
public struct LTXSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var model = LTXCatalogModel()
    @StateObject private var gateSession = LTXGateSession.shared
    @AppStorage(MOMCloudConfig.enabledDefaultsKey) private var momCloudEnabled = true
    @State private var showManualGate = false
    @State private var searchText = ""
    @State private var refreshNotice: String?
    @State private var noticeShowsProgress = false
    @State private var noticeTask: Task<Void, Never>?
    @State private var showExportConfirm = false
    @State private var showExportError = false
    @State private var exportErrorMessage = ""
    @State private var coverRefreshToken = 0
    @FocusState private var searchFocused: Bool
    @Namespace private var zoomNamespace

    private let embeddedInParentNavigation: Bool
    private let parentZoomNamespace: Namespace.ID?

    public init(embeddedInParentNavigation: Bool = true, parentZoomNamespace: Namespace.ID? = nil) {
        self.embeddedInParentNavigation = embeddedInParentNavigation
        self.parentZoomNamespace = parentZoomNamespace
    }

    private var activeZoomNamespace: Namespace.ID {
        parentZoomNamespace ?? zoomNamespace
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var body: some View {
        Group {
            if embeddedInParentNavigation {
                content
                    .hidesTabBar()
            } else {
                MOMNavigationStack {
                    content
                }
                .navigationViewStyle(.stack)
            }
        }
        .task {
            if !momCloudEnabled { gateSession.refreshVerificationState() }
            await model.start()
        }
        .task(id: trimmedSearch) {
            // 输入防抖：停止输入 350ms 后才触发本机/云端搜索，避免每敲一个字都全量扫描/发请求。
            if !trimmedSearch.isEmpty {
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            guard !Task.isCancelled else { return }
            await model.performSearch(query: trimmedSearch)
        }
        .onAppear {
            if !momCloudEnabled { gateSession.refreshVerificationState() }
            Task { await model.entryCheck() }
        }
        .onDisappear {
            noticeTask?.cancel()
            noticeTask = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if !momCloudEnabled { gateSession.refreshVerificationState() }
            Task { await model.handleAppBecameActive() }
        }
        .onChange(of: momCloudEnabled) { _ in
            searchText = ""
            Task { await model.resetAndReload() }
        }
        .sheet(isPresented: $showManualGate) {
            LTXManualGateView {
                gateSession.refreshVerificationState()
                showManualGate = false
                Task { await model.reload() }
            }
        }
        .alert("导出 LTX 全站链接", isPresented: $showExportConfirm) {
            Button("确认") { beginExport() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将导出全站 \(model.total) 条资源的磁力与 ed2k 链接，按女优分类保存为 TXT；确认后后台静默执行，可在「下载与磁力 → 下载中心」查看进度。")
        }
        .alert("无法开始导出", isPresented: $showExportError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(exportErrorMessage)
        }
    }

    private var content: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.md) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Text("LTX专区")
                            .font(.largeTitle.bold())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                        Text("共 \(model.total) 条")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                            .accessibilityLabel("共 \(model.total) 条资源")
                            .accessibilityValue(summaryStatusText)
                        Spacer(minLength: 0)
                    }
                    .padding(.top, Space.xs)
                    LTXSearchBar(text: $searchText, isFocused: $searchFocused)
                    stateArea
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.xs)
                .padding(.bottom, Space.xxxl)
            }
            .refreshable {
                await performManualRefresh()
            }
        }
        .overlay(alignment: .top) {
            if refreshNotice != nil {
                HStack(spacing: Space.xs) {
                    if noticeShowsProgress {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(StateColor.success)
                    }
                    Text(noticeDisplayText)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Space.md)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(LineColor.hairline, lineWidth: 1))
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.xs)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                .zIndex(4)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    if !momCloudEnabled {
                        Button {
                            showManualGate = true
                        } label: {
                            Label("过门", systemImage: gateSession.isVerified ? "checkmark.shield.fill" : "shield")
                        }
                    }

                    Button {
                        Task { await performManualRefresh() }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }

                    Button {
                        performCoverRefresh()
                    } label: {
                        Label("刷新封面列表", systemImage: "photo.on.rectangle.angled")
                    }

                    if !momCloudEnabled {
                        Button {
                            showExportConfirm = true
                        } label: {
                            Label("导出", systemImage: "square.and.arrow.up.on.square")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body.weight(.semibold))
                        .frame(minWidth: 40, minHeight: 44)
                }
                .accessibilityLabel("更多")
            }
        }
    }

    private var summaryStatusText: String {
        if model.isRefreshing { return "正在刷新…" }
        if momCloudEnabled { return model.syncHint.isEmpty ? "MOM-Cloud 云端目录" : model.syncHint }
        if model.isSyncing { return "正在检查更新…" }
        if !model.syncHint.isEmpty { return model.syncHint }
        return "每次进入自动检查最新目录"
    }

    private var noticeDisplayText: String {
        guard noticeShowsProgress else { return refreshNotice ?? "" }
        if model.syncHint.hasPrefix("正在") { return model.syncHint }
        return refreshNotice ?? "正在检查更新…"
    }

    @ViewBuilder
    private var stateArea: some View {
        if !trimmedSearch.isEmpty {
            searchArea
        } else {
            catalogArea
        }
    }

    @ViewBuilder
    private var searchArea: some View {
        let results = model.searchResults
        if model.isSearching && results.isEmpty {
            VStack(spacing: Space.sm) {
                ProgressView().controlSize(.regular)
                Text(momCloudEnabled ? "正在 MOM-Cloud 搜索…" : "正在搜索…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else if let searchError = model.searchError, results.isEmpty {
            VStack(spacing: Space.sm) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(StateColor.warning)
                Text("搜索失败")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(searchError)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("重试") {
                    Task { await model.performSearch(query: trimmedSearch) }
                }
                .buttonStyle(LTXPrimaryButtonStyle())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else if results.isEmpty {
            VStack(spacing: Space.sm) {
                Image(systemName: "magnifyingglass")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("未找到「\(trimmedSearch)」")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("可尝试输入番号、标题或女优名")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            VStack(alignment: .leading, spacing: Space.sm) {
                Text("找到 \(results.count) 条\(results.count >= 200 ? "（仅显示前 200 条）" : "")")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)
                cardGrid(items: results, enableLoadMore: false)
            }
        }
    }

    @ViewBuilder
    private var catalogArea: some View {
        if model.isLoading && model.items.isEmpty {
            VStack(spacing: Space.md) {
                ProgressView()
                    .controlSize(.large)
                Text(model.statusHint.isEmpty ? "正在加载 LTX 专区…" : model.statusHint)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 56)
        } else if let error = model.errorMessage, model.items.isEmpty {
            VStack(spacing: Space.md) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(StateColor.warning)
                Text(momCloudEnabled ? "MOM-Cloud 目录加载失败" : "LTX 内置目录加载失败")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.sm) {
                    Button("重试") {
                        Task { await performManualRefresh() }
                    }
                    .buttonStyle(LTXPrimaryButtonStyle())
                    if !momCloudEnabled {
                        Button("手动过门") {
                            showManualGate = true
                        }
                        .buttonStyle(LTXSecondaryButtonStyle())
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else if model.items.isEmpty {
            VStack(spacing: Space.sm) {
                Image(systemName: "tray")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("暂无资源")
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            VStack(alignment: .leading, spacing: Space.sm) {
                cardGrid(items: model.items, enableLoadMore: true)
                if !model.statusHint.isEmpty {
                    Text(model.statusHint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, Space.sm)
                }
                if model.isLoadingMore {
                    HStack(spacing: Space.sm) {
                        ProgressView().controlSize(.small)
                        Text("加载更多…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Space.md)
                }
            }
        }
    }

    private func cardGrid(items: [LTXItem], enableLoadMore: Bool) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: Space.md, alignment: .top),
                GridItem(.flexible(), spacing: Space.md, alignment: .top)
            ],
            alignment: .leading,
            spacing: Space.lg
        ) {
            ForEach(items) { item in
                let zoomID = "ltx-\(item.code)"
                NavigationLink {
                    LTXDetailView(
                        item: item,
                        parentZoomNamespace: activeZoomNamespace
                    )
                    .momZoomDestination(id: zoomID, in: activeZoomNamespace)
                } label: {
                    LTXVideoCard(
                        item: item,
                        gateVerified: momCloudEnabled || gateSession.isVerified,
                        zoomID: zoomID,
                        zoomNamespace: activeZoomNamespace,
                        reloadToken: coverRefreshToken
                    )
                }
                .buttonStyle(LTXCardPressStyle())
                .task {
                    guard enableLoadMore, trimmedSearch.isEmpty else { return }
                    await model.loadMoreIfNeeded(item)
                }
            }
        }
    }

    @MainActor
    private func performManualRefresh() async {
        guard !model.isRefreshing else { return }
        if momCloudEnabled {
            showNotice("正在从 MOM-Cloud 刷新目录…", autoHide: nil, showsProgress: true)
            await model.reload()
            if let error = model.errorMessage, model.items.isEmpty {
                showNotice("刷新失败：\(error)", autoHide: 4, showsProgress: false)
            } else {
                showNotice("刷新完成 · 共 \(model.total) 条 · MOM-Cloud", autoHide: 3, showsProgress: false)
            }
            return
        }
        let before = model.total
        showNotice("正在检查新增资源…", autoHide: nil, showsProgress: true)
        await model.reload()
        if let error = model.errorMessage, model.items.isEmpty {
            showNotice("刷新失败：\(error)", autoHide: 4, showsProgress: false)
            return
        }
        if model.syncHint.hasPrefix("同步失败") {
            showNotice(model.syncHint, autoHide: 5, showsProgress: false)
            return
        }
        let added = max(0, model.total - before)
        if added > 0 {
            showNotice("刷新完成 · 新增 \(added) 条 · 共 \(model.total) 条", autoHide: 4, showsProgress: false)
        } else if model.syncHint.hasPrefix("已是最新") {
            showNotice("刷新完成 · 共 \(model.total) 条 · 已是最新", autoHide: 3, showsProgress: false)
        } else {
            showNotice("刷新完成 · \(model.syncHint)", autoHide: 4, showsProgress: false)
        }
    }

    /// 清空封面缓存并让当前可见的封面视图重新拉取，解决 nowprinting / 比例与圆角异常。
    @MainActor
    private func performCoverRefresh() {
        LTXCoverCache.shared.removeAll()
        coverRefreshToken &+= 1
        showNotice("封面列表已刷新", autoHide: 3, showsProgress: false)
    }

    @MainActor
    private func beginExport() {
        do {
            _ = try LTXExportManager.shared.startExport()
            showNotice("已开始后台导出，可在「下载与磁力 → 下载中心」查看进度", autoHide: 4, showsProgress: false)
        } catch {
            exportErrorMessage = error.localizedDescription
            showExportError = true
        }
    }

    @MainActor
    private func showNotice(_ text: String, autoHide: Double?, showsProgress: Bool) {
        noticeTask?.cancel()
        noticeTask = nil
        noticeShowsProgress = showsProgress
        withAnimation(reduceMotion ? nil : Motion.control) {
            refreshNotice = text
        }
        guard let autoHide else { return }
        noticeTask = Task { @MainActor in
            let nanoseconds = UInt64(max(0.1, autoHide) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : Motion.control) {
                if refreshNotice == text { refreshNotice = nil }
            }
            noticeTask = nil
        }
    }
}

// MARK: - 固定搜索栏

private struct LTXSearchBar: View {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TextColor.secondary)
            TextField("搜索番号 / 标题 / 女优", text: $text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .submitLabel(.search)
                .focused(isFocused)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(TextColor.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, Space.md)
        .frame(height: 44)
        .background {
            if reduceTransparency {
                Capsule()
                    .fill(scheme == .dark ? Color(hex: 0x1E1E24) : Color.white)
                    .overlay(Capsule().strokeBorder(LineColor.hairline, lineWidth: 0.5))
            } else if #available(iOS 26.0, *) {
                Color.clear.glassEffect(.regular, in: Capsule())
            } else {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule().strokeBorder(LineColor.hairline, lineWidth: 1))
            }
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 卡片

struct LTXVideoCard: View {
    let item: LTXItem
    let gateVerified: Bool
    let zoomID: String
    let zoomNamespace: Namespace.ID
    var reloadToken: Int = 0

    private var visibleActors: [String] {
        Array(item.actors.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.prefix(2))
    }

    private var displayDate: String {
        let trimmed = item.date.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed.count >= 10 ? String(trimmed.prefix(10)) : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            cover
                .momZoomSource(id: zoomID, in: zoomNamespace, cornerRadius: Radius.thumb)

            tags

            Text(item.displayTitle)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            if !visibleActors.isEmpty || !displayDate.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !visibleActors.isEmpty {
                        Text(visibleActors.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if !displayDate.isEmpty {
                        Text(displayDate)
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.code) \(item.displayTitle)")
    }

    private var cover: some View {
        LTXCoverImage(
            urlString: item.coverURLString,
            fallbackAspectRatio: 3.0 / 2.0,
            fixedAspectRatio: 3.0 / 2.0,
            reloadToken: reloadToken
        )
            .frame(maxWidth: .infinity)
            .aspectRatio(3.0 / 2.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if item.size >= 4_900_000_000 {
                    LTXBadge(text: "4K", foreground: Brand.onAccent, background: Brand.accent)
                        .padding(7)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
    }

    private var tags: some View {
        HStack(spacing: 5) {
            LTXBadge(text: item.code, foreground: .primary, background: Color.primary.opacity(0.08))
            if item.hasPlayableLink {
                LTXBadge(
                    text: item.linkTypeLabel,
                    foreground: .primary,
                    background: Color.primary.opacity(0.12)
                )
            } else if !gateVerified {
                // 已过门时不再显示过门状态；仅未过门显示，过门成功后由 gateSession 实时移除。
                LTXBadge(
                    text: "未过门",
                    foreground: .secondary,
                    background: Color.primary.opacity(0.06)
                )
            }
            if !item.displaySize.isEmpty {
                LTXBadge(text: item.displaySize, foreground: .secondary, background: Color.primary.opacity(0.06))
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
    }
}