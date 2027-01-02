import SwiftUI
import UIKit
import MOMDesign

@MainActor
final class HubSourceViewModel: ObservableObject {
    let subscription: ImportedSubscription

    @Published var package: SubscriptionPackage?
    @Published var channels: [SubscriptionPackage.Manifest.Channel] = []
    @Published var selectedChannelID: String?
    @Published var query = ""
    @Published var activeKeyword = ""
    @Published var items: [HubItem] = []
    @Published var loading = false
    @Published var loadingMore = false
    @Published var hasMore = false
    @Published var errorText: String?
    @Published var siteAccessMessage: String?
    @Published var searchKind = "video"

    private var runtime: HubRuntime?
    private var page = 1
    private var generation = 0
    private let pageSize = 24

    init(subscription: ImportedSubscription) {
        self.subscription = subscription
    }

    var referer: String {
        guard let origin = package?.primaryOrigin, !origin.isEmpty else { return "" }
        return origin.hasSuffix("/") ? origin : origin + "/"
    }

    var supportsSearch: Bool {
        package?.capabilities?.search != false
    }

    func start() async {
        guard runtime == nil else { return }
        do {
            let decoded = try HubStore.shared.decodedPackage(id: subscription.id)
            package = decoded
            channels = decoded.catalog?.channels ?? []
            searchKind = decoded.isPostFirstSource ? "post" : "video"
            runtime = try HubRuntimeManager.shared.runtime(for: decoded)
            await reload()
        } catch {
            let parsed = HubSiteAccessSignal.parse(error)
            errorText = parsed.message
            if parsed.needsSiteAccess || HubSiteAccessCenter.shared.issue(for: subscription.id) != nil {
                siteAccessMessage = parsed.message
            }
        }
    }

    func selectChannel(_ id: String?) async {
        guard selectedChannelID != id || !activeKeyword.isEmpty || !query.isEmpty else { return }
        selectedChannelID = id
        activeKeyword = ""
        query = ""
        await reload()
    }

    func search() async {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        activeKeyword = keyword
        await reload()
    }

    func setSearchKind(_ kind: String) async {
        guard searchKind != kind else { return }
        searchKind = kind
        if !activeKeyword.isEmpty { await reload() }
    }

    func reloadAfterSiteAccess() async {
        errorText = nil
        siteAccessMessage = nil
        await reload()
    }

    func clearSearch() async {
        guard !activeKeyword.isEmpty || !query.isEmpty else { return }
        query = ""
        activeKeyword = ""
        await reload()
    }

    private func searchInput(keyword: String, page: Int) -> [String: Any] {
        var input: [String: Any] = ["q": keyword, "keyword": keyword, "page": page, "size": pageSize]
        if package?.supportsPosts == true {
            input["kind"] = searchKind
        }
        return input
    }

    /// 仅频道级补全 kind：首页可能混排视频卡（例如海角频道全声明 post，但 home 返回视频归档，必须保留 video 才能进影片详情）。
    private func pageDefaultKind(method: String, input: [String: Any]) -> String? {
        if method == "search" { return searchKind.lowercased() == "post" ? "post" : nil }
        if method == "category" {
            let cate = input["cate"] as? String ?? ""
            return channels.first(where: { $0.id == cate })?.kind?.lowercased() == "post" ? "post" : nil
        }
        return nil
    }

    private func categoryInput(channel: String, page: Int) -> [String: Any] {
        var input: [String: Any] = ["cate": channel, "sort": "", "page": page, "size": pageSize]
        if let kind = channels.first(where: { $0.id == channel })?.kind?.lowercased(), kind == "post" {
            input["kind"] = "post"
        }
        return input
    }

    func loadMore() async {
        guard !loading, !loadingMore, hasMore, let runtime else { return }
        loadingMore = true
        let currentGeneration = generation
        let nextPage = page + 1
        let method: String
        let input: [String: Any]
        if !activeKeyword.isEmpty {
            method = "search"
            input = searchInput(keyword: activeKeyword, page: nextPage)
        } else if let channel = selectedChannelID {
            method = "category"
            input = categoryInput(channel: channel, page: nextPage)
        } else {
            method = "home"
            input = ["page": nextPage, "size": pageSize]
        }
        do {
            let result = try await runtime.callPage(method, input: input, page: nextPage, size: pageSize, defaultKind: pageDefaultKind(method: method, input: input))
            guard currentGeneration == generation else { return }
            let known = Set(items.map(\.uid))
            items.append(contentsOf: result.items.filter { !known.contains($0.uid) })
            page = max(result.page, nextPage)
            hasMore = result.hasMore && !result.items.isEmpty
            loadingMore = false
        } catch {
            guard currentGeneration == generation else { return }
            loadingMore = false
            let parsed = HubSiteAccessSignal.parse(error)
            errorText = parsed.message
            if parsed.needsSiteAccess || HubSiteAccessCenter.shared.issue(for: subscription.id) != nil {
                siteAccessMessage = parsed.message
            }
        }
    }

    private func reload() async {
        guard let runtime else { return }
        generation += 1
        let currentGeneration = generation
        loading = true
        loadingMore = false
        errorText = nil
        siteAccessMessage = nil
        items = []
        page = 1
        hasMore = false

        let method: String
        let input: [String: Any]
        if !activeKeyword.isEmpty {
            method = "search"
            input = searchInput(keyword: activeKeyword, page: 1)
        } else if let channel = selectedChannelID {
            method = "category"
            input = categoryInput(channel: channel, page: 1)
        } else {
            method = "home"
            input = ["page": 1, "size": pageSize]
        }
        do {
            var result = try await runtime.callPage(method, input: input, page: 1, size: pageSize, defaultKind: pageDefaultKind(method: method, input: input))
            if result.items.isEmpty, activeKeyword.isEmpty, selectedChannelID == nil {
                result = try await runtime.callPage("rank", input: ["kind": "hot"], page: 1, size: pageSize)
            }
            guard currentGeneration == generation else { return }
            items = result.items
            page = max(result.page, 1)
            hasMore = result.hasMore && !result.items.isEmpty
            loading = false
            HubSiteAccessCenter.shared.clear(sourceID: subscription.id)
            HubLog.write("\(subscription.id) \(method) items=\(items.count) pages=\(result.pages) total=\(result.total)")
        } catch {
            guard currentGeneration == generation else { return }
            loading = false
            let parsed = HubSiteAccessSignal.parse(error)
            errorText = parsed.message
            if parsed.needsSiteAccess || HubSiteAccessCenter.shared.issue(for: subscription.id) != nil {
                siteAccessMessage = parsed.message
            }
            HubLog.write("\(subscription.id) \(method) 失败: \(parsed.message)")
        }
    }
}

// MARK: - 封面比例

public enum HubCoverRatio {
    /// 尚未拿到图片真实宽高前使用的占位比例；图片到达后立即按真实宽高比替换。
    public static let fallback: CGFloat = 0.72

    public static func ratio(of image: UIImage) -> CGFloat? {
        guard image.size.width > 1, image.size.height > 1 else { return nil }
        let raw = image.size.width / image.size.height
        guard raw.isFinite, raw > 0 else { return nil }
        // 只拦截异常值，不做固定 0.72 归一化：横图保持横向、竖图保持纵向。
        return min(max(raw, 0.2), 4.5)
    }

    public static func cachedRatio(for urlString: String) -> CGFloat? {
        guard let image = HubImageLoader.shared.cachedImage(for: urlString),
              let ratio = ratio(of: image) else { return nil }
        return ratio
    }

    public static func displayRatio(for urlString: String) -> CGFloat {
        cachedRatio(for: urlString) ?? fallback
    }
}

// MARK: - 两列瀑布流布局

private struct HubCoverGridMetrics {
    let spacing: CGFloat
    let itemWidth: CGFloat
    let cornerRadius: CGFloat

    init(width: CGFloat) {
        let spacing: CGFloat = Space.sm
        let available = max(width - Space.margin * 2, 1)
        let rawItemWidth = max((available - spacing) / 2, 1)
        // 留出 0.5pt 精度并向下取整，两列总宽一定不超过可用宽度；
        // 外层 HStack 居中，左右留白严格对称，不再贴屏幕边。
        let itemWidth = max(floor(rawItemWidth * 2) / 2, 1)
        self.spacing = spacing
        self.itemWidth = itemWidth
        self.cornerRadius = min(max(itemWidth * 0.095, 10), 20)
    }
}

private struct HubWaterfallColumns {
    var leading: [HubItem] = []
    var trailing: [HubItem] = []
}

public struct HubSourceView: View {
    @Environment(\.accessibilityReduceMotion) private var momReduceMotion
    public let subscription: ImportedSubscription

    @StateObject private var model: HubSourceViewModel
    @FocusState private var searchFocused: Bool
    @StateObject private var siteCenter = HubSiteAccessCenter.shared
    @Namespace private var zoomNamespace
    @State private var viewWidth: CGFloat = 0
    @State private var showSiteAccess = false
    private let parentZoomNamespace: Namespace.ID?

    public init(subscription: ImportedSubscription, parentZoomNamespace: Namespace.ID? = nil) {
        self.subscription = subscription
        self.parentZoomNamespace = parentZoomNamespace
        _model = StateObject(wrappedValue: HubSourceViewModel(subscription: subscription))
    }

    private var activeZoomNamespace: Namespace.ID {
        parentZoomNamespace ?? zoomNamespace
    }

    public var body: some View {
        ScrollViewReader { scrollProxy in
            ZStack {
                DynamicBackground()
                    .ignoresSafeArea()

                // 与设置页二级页一致：整页只有这一个根 ScrollView，搜索栏与瀑布流都放在其中；
                // 不再出现固定 VStack 外壳 + GeometryReader 内嵌 ScrollView，避免成为下一次 zoom 的源页时整页被缩放。
                ScrollView {
                    VStack(spacing: 0) {
                        headerRow
                        content
                    }
                    .id("hub-source-scroll-top")
                }
                .momScrollDismissKeyboard()
            }
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { viewWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { newValue in viewWidth = newValue }
                }
            )
            .navigationTitle(subscription.name)
            .navigationBarTitleDisplayMode(.inline)
            .hidesTabBar()
            .toolbar {
                ToolbarItem(placement: .principal) {
                    navTitleIcon {
                        scrollProxy.momScrollToTop("hub-source-scroll-top", reduceMotion: momReduceMotion)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showSiteAccess = true
                    } label: {
                        Image(systemName: HubCookieJar.shared.hasCookies(sourceID: subscription.id) ? "shield.checkered" : "shield.lefthalf.filled")
                            .foregroundStyle(.primary)
                    }
                    .accessibilityLabel("站点验证与 Cookie")
                }
            }
            .task { await model.start() }
            .sheet(isPresented: $showSiteAccess) {
                HubSiteAccessPanel(subscription: subscription, initialMessage: model.siteAccessMessage) {
                    Task { await model.reloadAfterSiteAccess() }
                }
            }
        }
    }

    /// 顶部原生导航栏品牌图标；双击回到订阅封面顶部。
    private func navTitleIcon(scrollToTop: @escaping () -> Void) -> some View {
        Image(systemName: "dot.radiowaves.left.and.right")
            .font(.headline.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { scrollToTop() }
            .accessibilityLabel("\(subscription.name)，双击回到顶部")
    }

    // MARK: 搜索与分类（内容区内联顶部操作行）

    private var headerRow: some View {
        HStack(spacing: Space.xs) {
            if model.supportsSearch {
                searchBar
                    .padding(.leading, Space.margin)
            } else {
                Spacer(minLength: 0)
            }
            channelMenu
                .padding(.horizontal, 12)
                .frame(height: 36)
                .modifier(HubGlassCapsule())
                .padding(.trailing, Space.margin)
        }
        .padding(.top, Space.xs)
        .padding(.bottom, Space.sm)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("搜索 \(subscription.name)", text: $model.query)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit {
                    dismissSearch()
                    Task { await model.search() }
                }
            if !model.query.isEmpty {
                Button {
                    dismissSearch()
                    Task { await model.clearSearch() }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.momRowPress)
                .accessibilityLabel("清除搜索")
            }
            Button("搜索") {
                dismissSearch()
                Task { await model.search() }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Brand.accentText)
            .buttonStyle(.momRowPress)
        }
        .padding(.horizontal, 13)
        .frame(height: 42)
        .modifier(HubGlassCapsule())
    }

    // MARK: 分类（液态玻璃胶囊菜单）

    private var channelMenu: some View {
        Menu {
            Picker("分类", selection: Binding<String?>(
                get: { model.selectedChannelID },
                set: { newValue in
                    dismissSearch()
                    Task { await model.selectChannel(newValue) }
                }
            )) {
                Text("首页").tag(Optional<String>.none)
                if model.channels.isEmpty {
                    Text("最新").tag(Optional(channelID(for: "最新")))
                    Text("热门").tag(Optional(channelID(for: "热门")))
                    Text("推荐").tag(Optional(channelID(for: "推荐")))
                } else {
                    ForEach(model.channels) { channel in
                        Text((channel.kind ?? "").lowercased() == "post" ? "\(channel.label)（图文）" : channel.label)
                            .tag(Optional(channel.id))
                    }
                }
            }
            if model.package?.supportsPosts == true {
                Divider()
                Picker("搜索类型", selection: Binding<String>(
                    get: { model.searchKind },
                    set: { newValue in
                        dismissSearch()
                        Task { await model.setSearchKind(newValue) }
                    }
                )) {
                    Text("搜索视频").tag("video")
                    Text("搜索图文").tag("post")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.footnote.weight(.semibold))
                Text("分类")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(.primary)
        }
        .accessibilityLabel("分类")
    }

    private func channelID(for name: String) -> String {
        switch name {
        case "推荐": return "recommend"
        case "热门": return "hot"
        default: return "latest"
        }
    }

    private func dismissSearch() {
        searchFocused = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        if model.loading && model.items.isEmpty {
            VStack(spacing: Space.sm) {
                ProgressView()
                Text("正在加载 \(model.activeKeyword.isEmpty ? "内容" : "搜索结果")…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 120)
            .padding(.bottom, 120)
            .contentShape(Rectangle())
            .onTapGesture { dismissSearch() }
        } else if model.items.isEmpty {
            emptyState
        } else {
            let metrics = HubCoverGridMetrics(width: viewWidth > 0 ? viewWidth : 393)
            let columns = splitColumns(model.items)
            VStack(spacing: Space.md) {
                HStack(alignment: .top, spacing: metrics.spacing) {
                    waterfallColumn(columns.leading, metrics: metrics)
                    waterfallColumn(columns.trailing, metrics: metrics)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, Space.margin)

                if model.loadingMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else if model.hasMore {
                    Button {
                        Task { await model.loadMore() }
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
            .padding(.top, Space.xs)
            .padding(.bottom, Space.xl)
        }
    }

    /// 双列各自纵向堆叠，形成真正的瀑布流：横封面保持横向矮卡，竖封面保持竖向高卡，互不拉伸对齐。
    private func splitColumns(_ items: [HubItem]) -> HubWaterfallColumns {
        var columns = HubWaterfallColumns()
        // 固定按奇偶交替分列：追加分页时已有条目的列归属不变，
        // 不会因封面缓存先后到达而整屏跳列；两列内部再按各自真实封面高度自然堆叠。
        for (index, item) in items.enumerated() {
            if index.isMultiple(of: 2) {
                columns.leading.append(item)
            } else {
                columns.trailing.append(item)
            }
        }
        return columns
    }

    private func waterfallColumn(_ items: [HubItem], metrics: HubCoverGridMetrics) -> some View {
        LazyVStack(alignment: .leading, spacing: Space.md) {
            ForEach(items, id: \.uid) { item in
                let zoomID = "hub-\(subscription.id)-\(item.uid)"
                NavigationLink {
                    HubDetailView(subscription: subscription, item: item, referer: model.referer)
                        .momZoomDestination(id: zoomID, in: activeZoomNamespace)
                } label: {
                    HubItemCard(
                        item: item,
                        referer: model.referer,
                        cornerRadius: metrics.cornerRadius,
                        coverWidth: metrics.itemWidth,
                        zoomID: zoomID,
                        zoomNamespace: activeZoomNamespace
                    )
                    .frame(width: metrics.itemWidth, alignment: .topLeading)
                }
                .buttonStyle(.momRowPress)
            }
        }
        .frame(width: metrics.itemWidth, alignment: .top)
    }

    private var emptyState: some View {
        VStack(spacing: Space.sm) {
            Image(systemName: model.errorText == nil ? "rectangle.stack" : "exclamationmark.triangle")
                .font(.largeTitle.weight(.light))
                .foregroundStyle(Brand.accentText)
            Text(model.errorText == nil ? "没有找到内容" : "加载失败")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
            if let error = model.errorText {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                HStack(spacing: 10) {
                    if model.siteAccessMessage != nil || siteCenter.issue(for: subscription.id) != nil {
                        Button {
                            showSiteAccess = true
                        } label: {
                            Label("站点验证与 Cookie", systemImage: "shield.lefthalf.filled")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Brand.onAccentControl)
                                .padding(.horizontal, 18)
                                .frame(height: 38)
                                .background(Brand.accentControl, in: Capsule())
                        }
                        .buttonStyle(.momRowPress)
                    }
                    Button("重试") {
                        Task { await model.reloadAfterSiteAccess() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
                    .padding(.horizontal, 18)
                    .frame(height: 38)
                    .background(Brand.accent.opacity(0.12), in: Capsule())
                    .buttonStyle(.momRowPress)
                }
            } else if !model.activeKeyword.isEmpty {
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
        .simultaneousGesture(TapGesture().onEnded { dismissSearch() })
    }
}

public struct HubItemCard: View {
    let item: HubItem
    let referer: String
    var cornerRadius: CGFloat = 14
    var coverWidth: CGFloat?
    var zoomID: String? = nil
    var zoomNamespace: Namespace.ID? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var aspectRatio: CGFloat

    public init(
        item: HubItem,
        referer: String,
        cornerRadius: CGFloat = 14,
        coverWidth: CGFloat? = nil,
        zoomID: String? = nil,
        zoomNamespace: Namespace.ID? = nil
    ) {
        self.item = item
        self.referer = referer
        self.cornerRadius = cornerRadius
        self.coverWidth = coverWidth
        self.zoomID = zoomID
        self.zoomNamespace = zoomNamespace
        _aspectRatio = State(initialValue: HubCoverRatio.displayRatio(for: item.cover))
    }

    private var metaLine: String {
        if !item.tags.isEmpty {
            return item.tags.prefix(2).joined(separator: " · ")
        }
        return item.subtitle
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            cover

            Text(item.title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !metaLine.isEmpty {
                Text(metaLine)
                    .font(.caption2)
                    .foregroundStyle(TextColor.secondary)
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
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

    @ViewBuilder
    private var coverContent: some View {
        let image = HubRemoteImage(
            urlString: item.cover,
            referer: referer,
            aspectRatio: aspectRatio,
            onImageLoaded: { loaded in
                guard let next = HubCoverRatio.ratio(of: loaded) else { return }
                guard abs(next - aspectRatio) > 0.01 else { return }
                withAnimation(reduceMotion ? nil : Motion.coverRatio) {
                    aspectRatio = next
                }
            }
        )
        if let coverWidth {
            image.frame(width: coverWidth)
        } else {
            image.frame(maxWidth: .infinity)
        }
    }

    private var coverBase: some View {
        coverContent
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if item.isPost {
                    Label("图文", systemImage: "text.alignleft")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .padding(7)
                } else if item.episodeCount > 1 {
                    Text("\(item.episodeCount) 集")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .padding(7)
                }
            }
    }
}

public struct HubRemoteImage: View {
    let urlString: String
    let referer: String
    var aspectRatio: CGFloat = HubCoverRatio.fallback
    var onImageLoaded: ((UIImage) -> Void)?
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var failed = false

    public init(
        urlString: String,
        referer: String,
        aspectRatio: CGFloat = HubCoverRatio.fallback,
        onImageLoaded: ((UIImage) -> Void)? = nil
    ) {
        self.urlString = urlString
        self.referer = referer
        self.aspectRatio = aspectRatio
        self.onImageLoaded = onImageLoaded
    }

    public var body: some View {
        Color.clear
            .aspectRatio(max(aspectRatio, 0.2), contentMode: .fit)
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
                                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .center)))
                        } else if failed || urlString.isEmpty {
                            Image(systemName: "photo")
                                .font(.title2.weight(.light))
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
                .clipped()
            }
            .clipped()
            .task(id: urlString) {
                if let hit = HubImageLoader.shared.cachedImage(for: urlString) {
                    image = hit
                    failed = false
                    onImageLoaded?(hit)
                    return
                }
                image = nil
                failed = false
                let loaded = await HubImageLoader.shared.loadImage(urlString: urlString, referer: referer)
                if reduceMotion {
                    image = loaded
                } else {
                    withAnimation(Motion.coverRatio) {
                        image = loaded
                    }
                }
                failed = loaded == nil
                if let loaded {
                    onImageLoaded?(loaded)
                }
            }
    }
}