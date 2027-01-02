import SwiftUI
import UIKit
import MOMDesign
import MOMPlayer
import MOMHub

// MARK: - 发现 → 订阅中的 BOX 列表（独立于 Hub JSON 订阅）

public struct BOXSection: View {
    @StateObject private var store = BOXStore.shared
    @State private var pendingDelete: BOXSubscription?

    private let embeddedInParentScroll: Bool
    private let parentZoomNamespace: Namespace.ID?
    @Namespace private var zoomNamespace

    public init(embeddedInParentScroll: Bool = false, parentZoomNamespace: Namespace.ID? = nil) {
        self.embeddedInParentScroll = embeddedInParentScroll
        self.parentZoomNamespace = parentZoomNamespace
    }

    private var activeZoomNamespace: Namespace.ID { parentZoomNamespace ?? zoomNamespace }

    public var body: some View {
        Group {
            if embeddedInParentScroll {
                boxContent
            } else {
                ScrollView { boxContent }
            }
        }
        .alert(item: $pendingDelete) { item in
            Alert(
                title: Text("删除「\(item.name)」？"),
                message: Text("只删除本机 BOX 订阅与已安装脚本，不会影响订阅源本身。"),
                primaryButton: .destructive(Text("删除")) {
                    store.deleteSubscription(id: item.id)
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }

    private var boxContent: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            if let notice = store.upgradeNotice {
                upgradeNoticeCard(notice)
            }
            if !store.subscriptions.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text("BOX 订阅")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("\(store.subscriptions.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                    Spacer(minLength: 0)
                    Text("WeBox · JS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.xs)

                LazyVStack(spacing: Space.sm) {
                    ForEach(store.subscriptions) { item in
                        let zoomID = "box-\(item.id)"
                        NavigationLink {
                            BOXSubscriptionScreen(subscriptionID: item.id, parentZoomNamespace: activeZoomNamespace)
                                .momZoomDestination(id: zoomID, in: activeZoomNamespace)
                        } label: {
                            card(item, zoomID: zoomID)
                        }
                        .buttonStyle(.momRowPress)
                        .contextMenu {
                            Button(role: .destructive) {
                                pendingDelete = item
                            } label: {
                                Label("删除订阅", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.margin)
            }
        }
        .padding(.bottom, store.subscriptions.isEmpty ? 0 : Space.xxl)
    }

    private func upgradeNoticeCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(Brand.accentText)
                .padding(.top, 1)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                store.dismissUpgradeNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.momRowPress)
            .accessibilityLabel("关闭提示")
        }
        .padding(12)
        .background(Brand.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Brand.accent.opacity(0.18), lineWidth: 0.5)
        )
        .padding(.horizontal, Space.margin)
    }

    private func card(_ item: BOXSubscription, zoomID: String) -> some View {
        HStack(spacing: Space.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Brand.accent.opacity(0.12))
                Text("BOX")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(Brand.accentText)
            }
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(item.formatLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Brand.accent.opacity(0.12), in: Capsule())
                }
                Text(item.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("\(item.moduleIDs.count) 个已安装内容源 · 独立 BOX 运行时")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .frame(minHeight: 68)
        .padding(Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .momZoomSource(id: zoomID, in: activeZoomNamespace, cornerRadius: Radius.card)
        .background {
            GlassCard(radius: Radius.card, padding: 0) {
                Color.clear
            }
        }
    }
}

// MARK: - BOX 订阅入口：直接进入 Hub 同款封面列表（多内容源时提供导航栏切换菜单）

struct BOXSubscriptionScreen: View {
    let subscriptionID: String
    let parentZoomNamespace: Namespace.ID?
    @StateObject private var store = BOXStore.shared
    @State private var selectedModuleID: String?

    private var subscription: BOXSubscription? { store.subscription(id: subscriptionID) }
    private var modules: [BOXInstalledModule] { store.modules(for: subscriptionID) }
    private var activeModule: BOXInstalledModule? {
        if let selectedModuleID, let picked = modules.first(where: { $0.id == selectedModuleID }) {
            return picked
        }
        return modules.first
    }

    var body: some View {
        Group {
            if let module = activeModule {
                // 进入 BOX 订阅后首屏即封面列表，不再经过订阅信息或内容源中转页。
                BOXCatalogView(module: module)
                    .id(module.id)
            } else {
                emptyState
            }
        }
        .navigationTitle(activeModule?.title ?? subscription?.name ?? "BOX 订阅")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if modules.count > 1 {
                    Menu {
                        ForEach(modules) { module in
                            Button {
                                selectedModuleID = module.id
                            } label: {
                                Label(
                                    module.title,
                                    systemImage: module.id == activeModule?.id ? "checkmark.circle.fill" : "circle"
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "square.stack.3d.up")
                    }
                    .accessibilityLabel("切换内容源")
                }
            }
        }
    }

    private var emptyState: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            VStack(spacing: Space.sm) {
                Image(systemName: "shippingbox")
                    .font(.largeTitle.weight(.light))
                    .foregroundStyle(Brand.accentText)
                Text("没有已安装的 BOX 内容源")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("删除订阅或导入失败后可重新导入来源合集。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, Space.margin)
        }
    }
}

// MARK: - BOX 目录（分类 / 搜索 / Hub 同款瀑布流 / 分页）

struct BOXFilterOption: Identifiable, Hashable {
    let label: String
    let value: String
    var id: String { value }
}

struct BOXSelectFilter: Identifiable, Hashable {
    let key: String
    let label: String
    let options: [BOXFilterOption]
    var id: String { key }
}

@MainActor
final class BOXCatalogViewModel: ObservableObject {
    let module: BOXInstalledModule
    @Published var items: [BOXCatalogItem] = []
    @Published var filterDefinitions: [[String: Any]] = []
    @Published var selectedFilters: [String: Any] = [:]
    @Published var loading = false
    @Published var loadingMore = false
    @Published var errorText: String?
    @Published var nextCursor: String?
    @Published var query: String = ""

    private var runtime: BOXRuntime?
    private var started = false

    init(module: BOXInstalledModule) {
        self.module = module
        BOXHubImageBridge.installIfNeeded()
        do {
            self.runtime = try BOXStore.shared.runtime(for: module)
        } catch {
            self.errorText = error.localizedDescription
        }
    }

    var selectFilters: [BOXSelectFilter] {
        filterDefinitions.compactMap { definition in
            guard (definition["type"] as? String) == "select",
                  let key = definition["key"] as? String, !key.isEmpty,
                  let rawOptions = definition["options"] as? [[String: Any]] else { return nil }
            let options: [BOXFilterOption] = rawOptions.compactMap { option in
                let value = String(describing: option["value"] ?? "")
                guard !value.isEmpty else { return nil }
                return BOXFilterOption(label: (option["label"] as? String) ?? value, value: value)
            }
            guard !options.isEmpty else { return nil }
            return BOXSelectFilter(key: key, label: (definition["label"] as? String) ?? key, options: options)
        }
    }

    var hubItems: [HubItem] {
        items.map { $0.hubItem(moduleTitle: module.title) }
    }

    func boxItem(forHubID id: String) -> BOXCatalogItem? {
        items.first(where: { $0.id == id })
    }

    func start() async {
        guard !started else { return }
        started = true
        guard let runtime else { return }
        loading = true
        errorText = nil
        // 分类定义失败不应阻断封面列表：分类只用于筛选菜单，列表仍应正常加载。
        if let rawFilters = try? await runtime.filters() {
            filterDefinitions = BOXValueParser.filters(rawFilters)
        } else {
            filterDefinitions = []
        }
        loading = false
        await load(reset: true)
    }

    func selectFilter(key: String, value: String?) async {
        if let value { selectedFilters[key] = value } else { selectedFilters.removeValue(forKey: key) }
        await load(reset: true)
    }

    func search(_ text: String) async {
        query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        await load(reset: true)
    }

    func load(reset: Bool) async {
        guard let runtime else { return }
        if reset {
            if loading && !items.isEmpty { return }
            loading = true
        } else {
            guard !loadingMore, nextCursor != nil else { return }
            loadingMore = true
        }
        errorText = nil
        do {
            let raw: Any
            if !query.isEmpty {
                raw = try await runtime.search(query: query, cursor: reset ? nil : nextCursor, filters: selectedFilters)
            } else {
                raw = try await runtime.list(cursor: reset ? nil : nextCursor, filters: selectedFilters, refresh: reset)
            }
            let page = BOXValueParser.page(raw)
            if reset {
                items = page.items
            } else {
                let existing = Set(items.map(\.id))
                items.append(contentsOf: page.items.filter { !existing.contains($0.id) })
            }
            nextCursor = page.nextCursor
            loading = false
            loadingMore = false
        } catch {
            loading = false
            loadingMore = false
            errorText = error.localizedDescription
        }
    }
}

extension BOXCatalogItem {
    func hubItem(moduleTitle: String) -> HubItem {
        var tags: [String] = []
        let cleanedKind = kind.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedKind.isEmpty, cleanedKind.lowercased() != "unknown" {
            tags.append(cleanedKind)
        }
        if !ratingText.isEmpty { tags.append(ratingText) }
        return HubItem(
            id: id,
            title: title,
            cover: poster?.hubCoverString ?? "",
            tags: Array(tags.prefix(2)),
            score: 0,
            episodeCount: 1,
            cateName: moduleTitle,
            subtitle: subtitle.isEmpty ? summary : subtitle
        )
    }
}

struct BOXCatalogView: View {
    let module: BOXInstalledModule
    @StateObject private var viewModel: BOXCatalogViewModel
    @State private var searchText = ""
    @Environment(\.accessibilityReduceMotion) private var momReduceMotion

    init(module: BOXInstalledModule) {
        self.module = module
        _viewModel = StateObject(wrappedValue: BOXCatalogViewModel(module: module))
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            ZStack {
                DynamicBackground()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 0) {
                        headerRow
                        content
                    }
                    .id("box-source-scroll-top")
                }
                .momScrollDismissKeyboard()
            }
            .navigationTitle(module.title)
            .navigationBarTitleDisplayMode(.inline)
            .hidesTabBar()
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            scrollProxy.momScrollToTop("box-source-scroll-top", reduceMotion: momReduceMotion)
                        }
                        .accessibilityLabel("\(module.title)，双击回到顶部")
                }
            }
            .task { await viewModel.start() }
            .onChange(of: searchText) { value in
                if value.isEmpty, !viewModel.query.isEmpty {
                    Task { await viewModel.search("") }
                }
            }
        }
    }

    // MARK: Hub 同款搜索栏与分类胶囊

    private var headerRow: some View {
        HStack(spacing: Space.xs) {
            HubInlineSearchBar(
                text: $searchText,
                placeholder: "搜索 \(module.title)",
                onSubmit: {
                    Task { await viewModel.search(searchText) }
                },
                onClear: {
                    searchText = ""
                    Task { await viewModel.search("") }
                }
            )
            .padding(.leading, Space.margin)

            HubMenuCapsule(title: "分类") {
                filterMenuContent
            }
            .padding(.trailing, Space.margin)
        }
        .padding(.top, Space.xs)
        .padding(.bottom, Space.sm)
    }

    @ViewBuilder
    private var filterMenuContent: some View {
        if viewModel.selectFilters.isEmpty {
            Button("全部") {}
        } else {
            ForEach(viewModel.selectFilters) { filter in
                Menu {
                    Button {
                        Task { await viewModel.selectFilter(key: filter.key, value: nil) }
                    } label: {
                        if viewModel.selectedFilters[filter.key] == nil {
                            Label("全部", systemImage: "checkmark")
                        } else {
                            Text("全部")
                        }
                    }
                    ForEach(filter.options) { option in
                        Button {
                            Task { await viewModel.selectFilter(key: filter.key, value: option.value) }
                        } label: {
                            if (viewModel.selectedFilters[filter.key] as? String) == option.value {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    Text(filter.label)
                }
            }
        }
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        if viewModel.loading && viewModel.items.isEmpty {
            VStack(spacing: Space.sm) {
                ProgressView()
                Text("正在加载 \(viewModel.query.isEmpty ? "内容" : "搜索结果")…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 120)
            .padding(.bottom, 120)
            .contentShape(Rectangle())
            .onTapGesture { dismissSearchKeyboard() }
        } else if viewModel.items.isEmpty {
            emptyState
        } else {
            VStack(spacing: Space.md) {
                HubCoverWaterfall(
                    items: viewModel.hubItems,
                    referer: "",
                    zoomPrefix: "box-\(module.id)"
                ) { hubItem in
                    if let item = viewModel.boxItem(forHubID: hubItem.id) {
                        BOXDetailView(module: module, item: item)
                    } else {
                        EmptyView()
                    }
                }
                .padding(.top, Space.xs)

                if viewModel.loadingMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else if viewModel.nextCursor != nil {
                    Button {
                        Task { await viewModel.load(reset: false) }
                    } label: {
                        Text("加载更多")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                            .padding(.horizontal, 20)
                            .frame(height: 40)
                            .modifier(HubGlassCapsule())
                    }
                    .buttonStyle(.momRowPress)
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, Space.xl)
        }
    }

    private var emptyState: some View {
        VStack(spacing: Space.sm) {
            Image(systemName: viewModel.errorText == nil ? "rectangle.stack" : "exclamationmark.triangle")
                .font(.largeTitle.weight(.light))
                .foregroundStyle(Brand.accentText)
            Text(viewModel.errorText == nil ? (viewModel.query.isEmpty ? "暂无内容" : "没有找到内容") : "加载失败")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
            if let error = viewModel.errorText {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                Button("重试") {
                    Task { await viewModel.load(reset: true) }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Brand.accentText)
                .padding(.horizontal, 18)
                .frame(height: 38)
                .background(Brand.accent.opacity(0.12), in: Capsule())
                .buttonStyle(.momRowPress)
            } else if !viewModel.query.isEmpty {
                Text("换一个关键词试试")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(Space.margin)
        .padding(.top, 80)
        .padding(.bottom, 80)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { dismissSearchKeyboard() })
    }

    private func dismissSearchKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}

struct BOXRemoteImage: View {
    let ref: BOXImageRef?
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?
    @State private var loaded = false

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    ZStack {
                        Color.primary.opacity(0.06)
                        if let image {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height)
                                .clipped()
                                .blur(radius: privacyMode ? 22 : 0)
                                .animation(Motion.control, value: privacyMode)
                        } else if loaded {
                            Image(systemName: "photo")
                                .font(.title2.weight(.ultraLight))
                                .foregroundStyle(.tertiary)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        if privacyMode, image != nil {
                            PrivacyLockOverlay(maxSize: 38)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                }
            }
            .clipped()
            .task(id: ref?.cacheKey ?? "nil") {
                image = nil
                loaded = false
                guard let ref else {
                    loaded = true
                    return
                }
                if let cached = BOXImageLoader.shared.cachedImage(for: ref) {
                    image = cached
                    loaded = true
                    return
                }
                let loadedImage = await BOXImageLoader.shared.loadImage(for: ref)
                await MainActor.run {
                    image = loadedImage
                    loaded = true
                }
            }
    }
}

// MARK: - BOX 详情页（复用 Hub 详情骨架）

@MainActor
final class BOXDetailViewModel: ObservableObject {
    let module: BOXInstalledModule
    let item: BOXCatalogItem
    @Published var detail: BOXDetail?
    @Published var loading = false
    @Published var errorText: String?
    @Published var playbackBusy = false
    @Published var playbackError: String?
    @Published var playbackSources: [BOXPlaybackSource] = []
    @Published var showSourcePicker = false
    @Published var playingEpisode: BOXEpisode?
    @Published var playerRoute: BOXPlayerRoute?

    private var runtime: BOXRuntime?

    init(module: BOXInstalledModule, item: BOXCatalogItem) {
        self.module = module
        self.item = item
        self.runtime = try? BOXStore.shared.runtime(for: module)
    }

    var display: BOXDetail {
        detail ?? BOXDetail(item: item, summary: item.summary, episodes: [BOXEpisode(id: "", name: "正片", groupID: "default", groupName: "默认")])
    }

    func episode(at hubIndex: Int) -> BOXEpisode? {
        let list = display.episodes
        guard hubIndex >= 1, hubIndex <= list.count else { return nil }
        return list[hubIndex - 1]
    }

    func start() async {
        guard detail == nil, !loading else { return }
        loading = true
        errorText = nil
        guard let runtime else {
            loading = false
            errorText = "BOX 运行时初始化失败"
            return
        }
        do {
            let raw = try await runtime.detail(id: item.id)
            detail = BOXValueParser.detail(raw, fallback: item)
            loading = false
            Task { [weak self] in
                await self?.prefetchLineCount(runtime: runtime)
            }
        } catch {
            loading = false
            errorText = error.localizedDescription
        }
    }

    /// 静默预取首集线路，用于判断是否展示播放按钮右侧的「线路」按钮；失败不影响详情展示。
    private func prefetchLineCount(runtime: BOXRuntime) async {
        guard playbackSources.isEmpty, let first = display.episodes.first else { return }
        guard let sources = try? await requestSources(runtime: runtime, episode: first), !sources.isEmpty else { return }
        if playingEpisode == nil {
            playingEpisode = first
        }
        if playbackSources.isEmpty {
            playbackSources = sources
        }
    }

    /// 播放按钮与选集点击后直接起播默认第一条线路，不再弹线路选择。
    func play(_ episode: BOXEpisode) async {
        guard !playbackBusy, let runtime else { return }
        playbackBusy = true
        playbackError = nil
        do {
            let sources = try await requestSources(runtime: runtime, episode: episode)
            playingEpisode = episode
            playbackSources = sources
            playbackBusy = false
            guard let first = sources.first else {
                throw BOXError.runtime("播放接口未返回可用线路")
            }
            let subtitle = episode.name.isEmpty ? first.name : episode.name
            playerRoute = BOXPlayerRoute(
                source: first,
                title: display.item.title,
                subtitle: subtitle
            )
        } catch {
            playbackBusy = false
            playbackError = error.localizedDescription
        }
    }

    /// 播放按钮右侧「线路」按钮：解析并打开线路选择面板；已有当前集线路时直接复用。
    func showLines(for episode: BOXEpisode) async {
        guard !playbackBusy, let runtime else { return }
        if playingEpisode?.id == episode.id, !playbackSources.isEmpty {
            showSourcePicker = true
            return
        }
        playbackBusy = true
        playbackError = nil
        do {
            let sources = try await requestSources(runtime: runtime, episode: episode)
            playingEpisode = episode
            playbackSources = sources
            playbackBusy = false
            showSourcePicker = true
        } catch {
            playbackBusy = false
            playbackError = error.localizedDescription
        }
    }

    private func requestSources(runtime: BOXRuntime, episode: BOXEpisode) async throws -> [BOXPlaybackSource] {
        let contentID = detail?.item.id ?? item.id
        let raw = try await runtime.play(contentId: contentID, groupId: episode.groupID, episodeId: episode.id)
        let sources = BOXValueParser.playbackSources(raw)
        guard !sources.isEmpty else { throw BOXError.runtime("播放接口未返回可用线路") }
        return sources
    }
}

struct BOXDetailView: View {
    let module: BOXInstalledModule
    let item: BOXCatalogItem
    @StateObject private var viewModel: BOXDetailViewModel
    @StateObject private var favorites = HubFavoritesStore.shared

    init(module: BOXInstalledModule, item: BOXCatalogItem) {
        self.module = module
        self.item = item
        _viewModel = StateObject(wrappedValue: BOXDetailViewModel(module: module, item: item))
    }

    private var subscriptionID: String { "box-\(module.id)" }

    private var hubItem: HubItem {
        viewModel.display.item.hubItem(moduleTitle: module.title)
    }

    private var hubEpisodes: [HubEpisode] {
        viewModel.display.episodes.enumerated().map { index, episode in
            let cleaned = episode.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = cleaned.isEmpty ? "第 \(index + 1) 集" : cleaned
            return HubEpisode(index: index + 1, title: title, duration: episode.subtitle)
        }
    }

    private var isLiked: Bool {
        favorites.isFavorite(subscriptionID: subscriptionID, itemID: item.id)
    }

    var body: some View {
        HubDetailShell(
            item: hubItem,
            referer: "",
            descriptionText: viewModel.display.summary,
            episodes: hubEpisodes,
            playbackBusy: viewModel.playbackBusy,
            detailLoading: viewModel.loading,
            detailError: viewModel.errorText,
            isLiked: isLiked,
            onPlay: {
                guard let episode = viewModel.display.episodes.first else { return }
                Task { await viewModel.play(episode) }
            },
            onEpisodeTap: { index in
                guard let episode = viewModel.episode(at: index) else { return }
                Task { await viewModel.play(episode) }
            },
            onToggleFavorite: {
                _ = favorites.toggle(subscriptionID: subscriptionID, itemID: item.id)
            },
            extraPlayTitle: "线路",
            extraPlaySymbol: "list.bullet",
            extraPlayVisible: viewModel.playbackSources.count > 1,
            extraPlayBusy: false,
            onExtraPlay: {
                guard let episode = viewModel.playingEpisode ?? viewModel.display.episodes.first else { return }
                Task { await viewModel.showLines(for: episode) }
            },
            footer: {
                EmptyView()
            }
        )
        .navigationTitle(hubItem.title)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .task { await viewModel.start() }
        .sheet(isPresented: $viewModel.showSourcePicker) {
            sourcePicker
        }
        .fullScreenCover(item: $viewModel.playerRoute) { route in
            BOXPlayerView(title: route.title, subtitle: route.subtitle, source: route.source)
        }
        .alert("播放失败", isPresented: Binding(
            get: { viewModel.playbackError != nil },
            set: { if !$0 { viewModel.playbackError = nil } }
        )) {
            Button("好") { viewModel.playbackError = nil }
        } message: {
            Text(viewModel.playbackError ?? "")
        }
    }

    private var sourcePicker: some View {
        MOMNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.sm) {
                    Text(viewModel.playingEpisode?.name ?? viewModel.display.item.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .padding(.bottom, Space.xs)
                    ForEach(viewModel.playbackSources) { source in
                        Button {
                            viewModel.showSourcePicker = false
                            viewModel.playerRoute = BOXPlayerRoute(
                                source: source,
                                title: viewModel.display.item.title,
                                subtitle: viewModel.playingEpisode?.name ?? source.name
                            )
                        } label: {
                            HStack(spacing: Space.sm) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(source.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    if !source.summary.isEmpty {
                                        Text(source.summary)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 0)
                                Text(source.isHLS ? "HLS" : "直链")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Brand.accentText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Brand.accent.opacity(0.12), in: Capsule())
                            }
                            .padding(Space.md)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.momRowPress)
                    }
                }
                .padding(Space.margin)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("选择播放线路")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { viewModel.showSourcePicker = false }
                        .foregroundStyle(Brand.accentText)
                }
            }
        }
        .boxPresentationDetents()
    }
}

private extension View {
    @ViewBuilder
    func boxPresentationDetents() -> some View {
        if #available(iOS 16.0, *) {
            self.presentationDetents([.medium, .large])
        } else {
            self
        }
    }
}

// MARK: - BOX 播放器（复用公共 MOMPlayer 与 Hub HLS 回环网关）

struct BOXPlayerRoute: Identifiable {
    let id = UUID()
    let source: BOXPlaybackSource
    let title: String
    let subtitle: String
}

extension BOXPlaybackSource {
    func resolvedRemoteURL() -> URL? {
        if let urlString, let url = URL(string: urlString) { return url }
        guard let manifest, manifest.hasPrefix("#EXTM3U") else { return nil }
        let baseURL = baseUrl.flatMap { URL(string: $0) }
        let normalized = Self.normalizeManifest(manifest, baseURL: baseURL)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("box-memory-\(UUID().uuidString).m3u8")
        do {
            try normalized.write(to: temp, atomically: true, encoding: .utf8)
            return temp
        } catch {
            return nil
        }
    }

    private static func normalizeManifest(_ manifest: String, baseURL: URL?) -> String {
        var lines: [String] = []
        for rawLine in manifest.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                // 解析标签里的 URI="..." 属性（EXT-X-MAP / EXT-X-KEY / EXT-X-MEDIA）。
                if let baseURL {
                    lines.append(resolveTagURIs(line, baseURL: baseURL))
                } else {
                    lines.append(line)
                }
                continue
            }
            if let baseURL, let absolute = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                lines.append(absolute.absoluteString)
            } else {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func resolveTagURIs(_ line: String, baseURL: URL) -> String {
        guard let regex = try? NSRegularExpression(pattern: "URI=\"([^\"]+)\"", options: []) else { return line }
        let ns = line as NSString
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
        var result = line
        for match in matches.reversed() {
            let range = match.range(at: 1)
            guard range.location != NSNotFound else { continue }
            let raw = ns.substring(with: range)
            if let absolute = URL(string: raw, relativeTo: baseURL)?.absoluteURL.absoluteString {
                result = result.replacingOccurrences(of: raw, with: absolute)
            }
        }
        return result
    }
}

struct BOXPlayerView: View {
    let title: String
    let subtitle: String
    let source: BOXPlaybackSource
    @Environment(\.dismiss) private var dismiss
    @AppStorage("mom.privacyMode") private var privacyMode = false

    var body: some View {
        MOMPlayerView(
            title: title,
            episode: 1,
            totalEpisodes: 1,
            autoNext: false,
            autoplay: true,
            showsCloseButton: true,
            closeSymbol: "xmark",
            resumeAt: 0,
            privacyMode: privacyMode,
            load: { _ in try await makePlan() },
            failureMapper: { error, status in
                MOMPlayerFailure.generic(error, status: status)
            },
            onProgress: nil,
            onFinished: nil,
            onClose: nil,
            onPullDownClose: nil
        )
        .onDisappear { }
        .overlay(alignment: .topLeading) {
            // MOMPlayerView 自带关闭按钮；这里不重复绘制。
            EmptyView()
        }
    }

    private func makePlan() async throws -> MOMPlayerPlan {
        guard let remote = source.resolvedRemoteURL() else {
            throw BOXError.runtime("播放地址无效")
        }
        if source.isHLS {
            // memoryHls 会先落成临时 m3u8，仍需经过回环网关按任务 headers 拉分片与密钥。
            let lease = await Task.detached(priority: .userInitiated) {
                HubHLSGateway.shared.lease(for: remote, headers: source.headers)
            }.value
            guard let lease else { throw BOXError.runtime("BOX HLS 回环网关启动失败") }
            return MOMPlayerPlan(episode: 1, totalEpisodes: 1, title: title, subtitle: subtitle, sources: [
                MOMPlayerSource(id: lease.token, url: lease.url, headers: [:], subtitleTitle: title, label: "BOX · HLS")
            ])
        }
        if remote.isFileURL {
            return MOMPlayerPlan(episode: 1, totalEpisodes: 1, title: title, subtitle: subtitle, sources: [
                MOMPlayerSource(id: remote.absoluteString, url: remote, headers: [:], subtitleTitle: title, label: "BOX")
            ])
        }
        var headers = source.headers
        if !headers.keys.contains(where: { $0.lowercased() == "user-agent" }) {
            headers["User-Agent"] = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
        }
        return MOMPlayerPlan(episode: 1, totalEpisodes: 1, title: title, subtitle: subtitle, sources: [
            MOMPlayerSource(id: remote.absoluteString, url: remote, headers: headers, subtitleTitle: title, label: "BOX · 直链")
        ])
    }
}