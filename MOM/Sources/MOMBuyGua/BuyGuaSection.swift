import SwiftUI
import UIKit
import MOMDesign

// MARK: - 列表模型
@MainActor
final class BuyGuaListModel: ObservableObject {
    @Published var selectedCategory: BuyGuaCategory = .recommend
    @Published var items: [BuyGuaItem] = []
    @Published var query: String = ""
    @Published private(set) var submittedQuery: String = ""
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var hasMore = false
    @Published var errorText: String?

    private var page = 1
    private var generation = UUID()
    private(set) var didStart = false

    var feedScrollKey: String {
        "buygua|\(selectedCategory.id)|\(submittedQuery)"
    }

    func start() async {
        guard !didStart else { return }
        didStart = true
        await reload()
    }

    func select(_ category: BuyGuaCategory) async {
        guard category != selectedCategory else { return }
        selectedCategory = category
        query = ""
        submittedQuery = ""
        MOMScrollOffsetMemory.shared.set(0, for: feedScrollKey)
        await reload()
    }

    func submitSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        submittedQuery = trimmed
        MOMScrollOffsetMemory.shared.set(0, for: feedScrollKey)
        await reload()
    }

    func clearSearch() async {
        guard !query.isEmpty || !submittedQuery.isEmpty else { return }
        query = ""
        submittedQuery = ""
        MOMScrollOffsetMemory.shared.set(0, for: feedScrollKey)
        await reload()
    }

    func reload() async {
        let token = UUID()
        generation = token
        isLoading = true
        isLoadingMore = false
        errorText = nil
        page = 1
        items = []
        hasMore = false

        do {
            let result = try await BuyGuaService.shared.loadList(
                route: selectedCategory.route,
                query: submittedQuery,
                page: 1
            )
            guard generation == token else { return }
            items = result.items
            hasMore = result.hasMore
            page = result.page
            prefetchCovers(result.items)
        } catch {
            guard generation == token else { return }
            if !Task.isCancelled {
                errorText = error.localizedDescription
            }
        }
        if generation == token {
            isLoading = false
        }
    }

    func loadMoreIfNeeded(currentItem: BuyGuaItem) async {
        guard currentItem.id == items.last?.id else { return }
        guard hasMore, !isLoading, !isLoadingMore else { return }
        await loadMore()
    }

    func loadMore() async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        let token = generation
        isLoadingMore = true
        let nextPage = page + 1
        do {
            let result = try await BuyGuaService.shared.loadList(
                route: selectedCategory.route,
                query: submittedQuery,
                page: nextPage
            )
            guard generation == token else { return }
            let existing = Set(items.map { $0.id })
            let appended = result.items.filter { !existing.contains($0.id) }
            items.append(contentsOf: appended)
            page = result.page
            hasMore = result.hasMore && !appended.isEmpty
            prefetchCovers(appended)
        } catch {
            guard generation == token else { return }
            if !Task.isCancelled {
                errorText = error.localizedDescription
            }
        }
        if generation == token {
            isLoadingMore = false
        }
    }

    private func prefetchCovers(_ newItems: [BuyGuaItem]) {
        let urls = newItems.map(\.coverRemote).filter { !$0.isEmpty }
        guard !urls.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            await BuyGuaImageLoader.shared.prefetchCovers(
                urls,
                maxPixel: BuyGuaImageLoader.coverPixel,
                concurrency: 8
            )
        }
    }
}

// MARK: - 列表页
public struct BuyGuaSection: View {
    @Environment(\.accessibilityReduceMotion) private var momReduceMotion
    @StateObject private var model = BuyGuaListModel()
    @Namespace private var zoomNamespace
    private let parentZoomNamespace: Namespace.ID?

    private let columns = [
        GridItem(.flexible(), spacing: Space.sm),
        GridItem(.flexible(), spacing: Space.sm)
    ]

    public init(parentZoomNamespace: Namespace.ID? = nil) {
        self.parentZoomNamespace = parentZoomNamespace
    }

    private var activeZoomNamespace: Namespace.ID {
        parentZoomNamespace ?? zoomNamespace
    }

    public var body: some View {
        ScrollViewReader { scrollProxy in
            ZStack {
                DynamicBackground()
                    .ignoresSafeArea()

                // 页面顶部使用原生内联导航栏，中央标题位置显示买瓜图标；
                // 内容区只保留刷新等操作入口。
                ScrollView {
                    VStack(spacing: 0) {
                        filterArea
                            .id("buygua-scroll-top")
                        content
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buyGuaScrollDismissKeyboard()
                .momScrollDismissKeyboard()
                .refreshable {
                    MOMScrollOffsetMemory.shared.set(0, for: model.feedScrollKey)
                    await model.reload()
                }
            }
            .navigationTitle("买瓜")
            .navigationBarTitleDisplayMode(.inline)
            .hidesTabBar()
            .toolbar {
                ToolbarItem(placement: .principal) {
                    navTitleIcon {
                        scrollProxy.momScrollToTop("buygua-scroll-top", reduceMotion: momReduceMotion)
                    }
                }
            }
            .searchable(
                text: $model.query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索买瓜内容"
            )
            .onSubmit(of: .search) {
                Task { await model.submitSearch() }
            }
            .onChange(of: model.query) { newValue in
                guard newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !model.submittedQuery.isEmpty else { return }
                Task { await model.clearSearch() }
            }
            .task { await model.start() }
        }
    }

    // MARK: 顶部

    /// 顶部原生导航栏买瓜图标；双击回到列表顶部。
    private func navTitleIcon(scrollToTop: @escaping () -> Void) -> some View {
        BuyGuaMarkView(height: 31)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { scrollToTop() }
            .accessibilityLabel("买瓜，双击回到顶部")
    }

    private var refreshButton: some View {
        Button {
            Task { await model.reload() }
        } label: {
            Group {
                if model.isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                }
            }
            .foregroundStyle(.primary)
            .frame(width: 36, height: 36)
            .contentShape(Circle())
            .modifier(BuyGuaGlassCircle())
        }
        .buttonStyle(BuyGuaPressStyle())
        .frame(width: 44, height: 44)
        .accessibilityLabel("刷新")
    }

    // MARK: 分类与搜索

    private var filterArea: some View {
        // 搜索栏交给系统原生 searchable；全部分类归集到一个液态玻璃菜单按钮，右侧保留刷新按钮。
        HStack(spacing: Space.xs) {
            Spacer(minLength: 0)

            Menu {
                ForEach(BuyGuaCategory.all) { category in
                    Button {
                        guard category != model.selectedCategory else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        Task { await model.select(category) }
                    } label: {
                        if category == model.selectedCategory {
                            Label(category.title, systemImage: "checkmark")
                        } else {
                            Text(category.title)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.footnote.weight(.semibold))
                    Text(model.selectedCategory.title)
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .modifier(BuyGuaGlassCapsule())
                .frame(minHeight: 44)
                .contentShape(Capsule())
                .foregroundStyle(.primary)
            }
            .tint(.primary)
            .accessibilityLabel("分类：\(model.selectedCategory.title)")
            .accessibilityHint("切换买瓜分类")

            refreshButton
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Space.margin)
        .padding(.bottom, Space.xs)
    }

    // MARK: 内容

    private var content: some View {
        let scrollKey = model.feedScrollKey
        return LazyVStack(alignment: .leading, spacing: Space.md) {
                Color.clear
                    .frame(height: 0)
                    .id("bg-feed-top")

                if let error = model.errorText, model.items.isEmpty, !model.isLoading {
                    errorBanner(error)
                        .padding(.horizontal, Space.margin)
                }

                if model.isLoading, model.items.isEmpty {
                    skeletonGrid
                        .padding(.horizontal, Space.margin)
                } else if model.items.isEmpty, model.errorText == nil, !model.isLoading {
                    emptyBanner
                        .padding(.horizontal, Space.margin)
                } else {
                    LazyVGrid(columns: columns, spacing: Space.sm) {
                        ForEach(model.items) { item in
                            NavigationLink {
                                BuyGuaDetailView(item: item)
                                    .momZoomDestination(id: "buygua-\(item.id)", in: activeZoomNamespace)
                            } label: {
                                BuyGuaCard(
                                    item: item,
                                    zoomID: "buygua-\(item.id)",
                                    zoomNamespace: activeZoomNamespace
                                )
                            }
                            .buttonStyle(BuyGuaPressStyle(scale: 0.97))
                            .onAppear {
                                Task { await model.loadMoreIfNeeded(currentItem: item) }
                            }
                        }
                    }
                    .padding(.horizontal, Space.margin)

                    if model.isLoadingMore {
                        HStack {
                            Spacer()
                            ProgressView()
                                .tint(Brand.accentText)
                            Spacer()
                        }
                        .padding(.vertical, Space.sm)
                    } else if !model.hasMore, !model.items.isEmpty {
                        Text("已经到底了")
                            .font(.caption2)
                            .foregroundStyle(TextColor.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Space.sm)
                    }
                }
            }
            .padding(.top, Space.xs)
            .padding(.bottom, Space.xxl)
            .background(
                MOMScrollOffsetBridge(
                    currentOffset: { MOMScrollOffsetMemory.shared.offset(for: scrollKey) },
                    onOffsetChange: { MOMScrollOffsetMemory.shared.set($0, for: scrollKey) }
                )
            )
            .id(scrollKey)
    }

    private var skeletonGrid: some View {
        LazyVGrid(columns: columns, spacing: Space.sm) {
            ForEach(0..<4, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                        .aspectRatio(3.0 / 2.0, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.09))
                        .frame(height: 12)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .frame(width: 90, height: 10)
                }
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(spacing: Space.xs) {
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundStyle(.primary)
                    Text("加载失败")
                        .font(.headline)
                        .foregroundStyle(.primary)
                }
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await model.reload() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                        Text("重试")
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .modifier(BuyGuaGlassCapsule())
                }
                .buttonStyle(BuyGuaPressStyle())
                .accessibilityLabel("重试")
            }
        }
    }

    private var emptyBanner: some View {
        GlassCard(radius: Radius.card, padding: Space.lg) {
            VStack(spacing: Space.xs) {
                Image(systemName: "tray")
                    .font(.title2)
                    .foregroundStyle(TextColor.secondary)
                Text("这里暂时没有内容")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("换个分类或搜索词试试")
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.xs)
        }
    }
}

// MARK: - 卡片

struct BuyGuaCard: View {
    let item: BuyGuaItem
    var zoomID: String? = nil
    var zoomNamespace: Namespace.ID? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var aspectRatio: CGFloat = 3.0 / 2.0
    @State private var cardWidth: CGFloat = 168

    private var cornerRadius: CGFloat {
        let adaptive = cardWidth * 0.08
        return min(18, max(11, adaptive))
    }

    @ViewBuilder
    private var cover: some View {
        if let zoomID, let zoomNamespace {
            coverBase
                .momZoomSource(id: zoomID, in: zoomNamespace, cornerRadius: cornerRadius)
        } else {
            coverBase
        }
    }

    private var coverBase: some View {
        Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                BuyGuaCoverImage(urlString: item.coverRemote, contentMode: .fill)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { updateWidth(proxy.size.width) }
                        .onChange(of: proxy.size.width) { width in updateWidth(width) }
                }
            )
            .contentShape(Rectangle())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            cover

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(item.detailLine)
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .task(id: item.coverRemote) {
            let maxPixel = BuyGuaImageLoader.coverPixel
            if let cached = BuyGuaImageLoader.shared.cachedImage(for: item.coverRemote, maxPixel: maxPixel) {
                applyImageSize(cached)
                return
            }
            if let image = await BuyGuaImageLoader.shared.loadImage(urlString: item.coverRemote, maxPixel: maxPixel) {
                guard !Task.isCancelled else { return }
                applyImageSize(image)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title)，\(item.detailLine)")
        .accessibilityAddTraits(.isButton)
    }

    private func updateWidth(_ width: CGFloat) {
        guard width > 1, abs(width - cardWidth) > 0.5 else { return }
        cardWidth = width
    }

    private func applyImageSize(_ image: UIImage) {
        guard image.size.height > 1, image.size.width > 1 else { return }
        let raw = image.size.width / image.size.height
        let clamped = min(max(raw, 0.62), 2.0)
        if abs(clamped - aspectRatio) > 0.01 {
            withAnimation(reduceMotion ? nil : Motion.coverRatio) {
                aspectRatio = clamped
            }
        }
    }
}

// MARK: - 键盘

private extension View {
    @ViewBuilder
    func buyGuaScrollDismissKeyboard() -> some View {
        if #available(iOS 16.0, *) {
            scrollDismissesKeyboard(.immediately)
        } else {
            self
        }
    }
}
