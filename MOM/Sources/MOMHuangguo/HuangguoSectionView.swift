import SwiftUI
import UIKit
import MOMDesign
import MOMSecurity

// MARK: - 发现页入口
/// 独立的黄果短剧模块：分类、排行、专题、详情、选集、播放与线路全部在 MOMHuangguo 内。
public struct HuangguoSection: View {
    @StateObject private var store = HGStore()
    @Environment(\.accessibilityReduceMotion) private var momReduceMotion
    @State private var showRank = false
    @State private var showTopics = false
    @State private var showLines = false

    private let embeddedInParentNavigation: Bool
    private let parentZoomNamespace: Namespace.ID?

    public init(embeddedInParentNavigation: Bool = true, parentZoomNamespace: Namespace.ID? = nil) {
        self.embeddedInParentNavigation = embeddedInParentNavigation
        self.parentZoomNamespace = parentZoomNamespace
    }

    private var activeZoomNamespace: Namespace.ID {
        parentZoomNamespace ?? zoomNamespace
    }

    @Namespace private var zoomNamespace

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            // 与设置根页一致：原生大标题、无自定义 toolbar / principal 项。
            // 整页只有唯一根 ScrollView，品牌行、线路按钮、分类栏和卡片列表同处一个滚动容器。
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        actionBar
                            .id("hg-scroll-top")
                        feedList
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .searchable(
                    text: $store.searchText,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "搜索黄果短剧"
                )
                .onSubmit(of: .search) {
                    Task { await store.submitSearch() }
                }
                .onChange(of: store.searchText) { newValue in
                    if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Task { await store.submitSearch() }
                    }
                }
                .refreshable {
                    MOMScrollOffsetMemory.shared.set(0, for: store.feedScrollKey)
                    await store.reload()
                }
                .momScrollDismissKeyboard()
                .onChange(of: store.selectedCategory) { _ in
                    resetFeedScroll(proxy)
                }
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        navTitleIcon {
                            proxy.momScrollToTop("hg-scroll-top", reduceMotion: momReduceMotion)
                        }
                    }
                }
            }
        }
        .navigationTitle("黄果短剧")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .task { await store.start() }
        .sheet(isPresented: $showRank) { HGRankSheet() }
        .sheet(isPresented: $showTopics) { HGTopicSheet(store: store) }
        .sheet(isPresented: $showLines) { HGLineSheet() }
        .fullScreenCover(item: $store.playback) { request in
            HGPlayerView(
                videoID: request.videoID,
                title: request.title,
                episode: request.episode,
                totalEpisodes: request.totalEpisodes,
                autoNext: store.autoNext,
                preparedPlan: request.preparedPlan
            )
            .environment(\.locale, Locale(identifier: "zh-Hans"))
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, Space.md)
                    .padding(.vertical, Space.xs)
                    .background(.black.opacity(0.74), in: Capsule())
                    .padding(.bottom, Space.lg)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    // MARK: 顶栏

    /// 顶部原生导航栏黄果短剧图标；双击回到列表顶部。
    private func navTitleIcon(scrollToTop: @escaping () -> Void) -> some View {
        huangguoMark
            .frame(width: 29, height: 29)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { scrollToTop() }
            .accessibilityLabel("黄果短剧，双击回到顶部")
    }

    private var linesButton: some View {
        Button {
            showLines = true
        } label: {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .momScaledFont(14, weight: .semibold)
                .foregroundStyle(Color.primary)
                .frame(width: 36, height: 36)
                .modifier(HGGlassCapsule())
                .contentShape(Capsule())
        }
        .buttonStyle(HGPressStyle())
        .accessibilityLabel("线路与测速")
    }

    @ViewBuilder
    private var huangguoMark: some View {
        if let image = MOMSecureImage.named( "HuangguoMark") {
            Image(uiImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(.primary)
                .accessibilityLabel("黄果短剧")
        } else {
            Text("黄")
                .font(.title3.weight(.black))
                .foregroundStyle(.primary)
                .accessibilityLabel("黄果短剧")
        }
    }

    // MARK: 顶部分类 / 排行 / 专题 / 线路

    private var actionBar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(HGCategory.all) { category in
                    Button {
                        Task { await store.selectCategory(category) }
                    } label: {
                        if store.selectedCategory == category {
                            Label(category.name, systemImage: "checkmark")
                        } else {
                            Text(category.name)
                        }
                    }
                }
            } label: {
                actionLabel(icon: "square.grid.2x2", title: "分类")
            }
            .buttonStyle(HGPressStyle())
            .accessibilityLabel("分类，当前\(store.selectedCategory.name)")

            Button {
                showRank = true
            } label: {
                actionLabel(icon: "chart.bar.fill", title: "排行")
            }
            .buttonStyle(HGPressStyle())

            Button {
                showTopics = true
            } label: {
                actionLabel(icon: "square.stack.3d.up.fill", title: "专题")
            }
            .buttonStyle(HGPressStyle())

            linesButton
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.xs)
    }

    private func actionLabel(icon: String, title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .momScaledFont(13, weight: .semibold)
            Text(title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        // 顶部入口固定使用原生 label 色，不再跟随冷启动随机强调色。
        .foregroundStyle(Color.primary)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .modifier(HGGlassCapsule())
        .contentShape(Capsule())
    }

    // MARK: 内容

    private var feedList: some View {
        let scrollKey = store.feedScrollKey
        return LazyVStack(alignment: .leading, spacing: Space.md) {
            // 顶部锚点：仅用于切换分类 / 下拉刷新时回顶，
            // 从详情返回不再触发，由 MOMScrollOffsetBridge 恢复原位置。
            Color.clear
                .frame(height: 0)
                .id("hg-feed-top")

            HStack(alignment: .firstTextBaseline) {
                Text(store.isSearching ? "搜索“\(store.trimmedSearchText)”" : store.selectedCategory.name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                if !store.items.isEmpty {
                    Text("\(store.items.count) 部")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
            }
            .padding(.horizontal, Space.margin)

            if let error = store.errorText, store.items.isEmpty {
                errorBanner(error)
                    .padding(.horizontal, Space.margin)
            }

            if store.isLoading, store.items.isEmpty {
                loadingGrid
                    .padding(.horizontal, Space.margin)
            } else {
                HGPosterGrid(items: store.items, onReachEnd: store.loadMoreIfNeeded, parentZoomNamespace: activeZoomNamespace)
                    .padding(.horizontal, Space.margin)
            }

            if store.isLoading, !store.items.isEmpty {
                HStack {
                    Spacer()
                    ProgressView().tint(Brand.accentText)
                    Spacer()
                }
                .padding(.vertical, Space.sm)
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

    private func resetFeedScroll(_ proxy: ScrollViewProxy) {
        MOMScrollOffsetMemory.shared.set(0, for: store.feedScrollKey)
        DispatchQueue.main.async {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                proxy.scrollTo("hg-scroll-top", anchor: .top)
            }
        }
    }

    private var loadingGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: Space.sm)], spacing: Space.lg) {
            ForEach(0..<6, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .frame(height: 12)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                        .frame(width: 80, height: 10)
                }
            }
        }
    }

    private func errorBanner(_ text: String) -> some View {
        GlassCard(radius: Radius.row, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Label("内容读取失败", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .lineLimit(3)
                HStack(spacing: Space.xs) {
                    Button("重试") { Task { await store.reload() } }
                        .buttonStyle(.borderedProminent)
                        .tint(Brand.accentControl)
                    Button("线路设置") { showLines = true }
                        .buttonStyle(.bordered)
                }
            }
        }
    }
}

// MARK: - 海报网格
struct HGPosterGrid: View {
    let items: [HGItem]
    var onReachEnd: ((HGItem) -> Void)? = nil
    var parentZoomNamespace: Namespace.ID? = nil
    @Namespace private var zoomNamespace

    private var activeZoomNamespace: Namespace.ID {
        parentZoomNamespace ?? zoomNamespace
    }

    private let columns = [GridItem(.adaptive(minimum: 148), spacing: Space.sm)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: Space.lg) {
            ForEach(items) { item in
                NavigationLink {
                    HGDetailView(item: item)
                        .momZoomDestination(id: "hg-\(item.id)", in: activeZoomNamespace)
                } label: {
                    HGPosterCard(
                        item: item,
                        onAppear: { onReachEnd?(item) },
                        zoomID: "hg-\(item.id)",
                        zoomNamespace: activeZoomNamespace
                    )
                }
                .buttonStyle(HGPressStyle())
            }
        }
    }
}

struct HGPosterCard: View {
    let item: HGItem
    var onAppear: (() -> Void)? = nil
    var zoomID: String? = nil
    var zoomNamespace: Namespace.ID? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var aspectRatio: CGFloat = 2.0 / 3.0

    @ViewBuilder
    private var poster: some View {
        if let zoomID, let zoomNamespace {
            posterBase
                .momZoomSource(id: zoomID, in: zoomNamespace, cornerRadius: Radius.row)
        } else {
            posterBase
        }
    }

    private var posterBase: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
                .aspectRatio(aspectRatio, contentMode: .fit)
                .overlay {
                    HGPosterImage(remote: item.coverRemote, onLoaded: applyCoverRatio)
                }
                .animation(reduceMotion ? nil : Motion.coverRatio, value: aspectRatio)
                .clipShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                )

            if !item.scoreText.isEmpty {
                Text(item.scoreText)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(accentLabel)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Brand.accent, in: Capsule())
                    .padding(6)
            }

            if item.episodeCount > 0 {
                VStack {
                    Spacer()
                    HStack {
                        Text("\(item.episodeCount) 集")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.56), in: Capsule())
                        Spacer()
                    }
                    .padding(6)
                }
            }
        }
        .onAppear { onAppear?() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            poster

            Text(item.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !item.subtitle.isEmpty {
                Text(item.subtitle)
                    .font(.caption2)
                    .foregroundStyle(TextColor.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func applyCoverRatio(_ image: UIImage) {
        guard image.size.width > 1, image.size.height > 1 else { return }
        let raw = image.size.width / image.size.height
        let clamped = min(max(raw, 0.55), 1.9)
        guard abs(clamped - aspectRatio) > 0.01 else { return }
        withAnimation(reduceMotion ? nil : Motion.coverRatio) {
            aspectRatio = clamped
        }
    }

    private var accentLabel: Color {
        Brand.onAccent
    }
}

// MARK: - 海报图
struct HGPosterImage: View {
    let remote: String
    var showsPlaceholder: Bool = true
    var onLoaded: ((UIImage) -> Void)? = nil
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?

    init(remote: String, showsPlaceholder: Bool = true, onLoaded: ((UIImage) -> Void)? = nil) {
        self.remote = remote
        self.showsPlaceholder = showsPlaceholder
        self.onLoaded = onLoaded
        _image = State(initialValue: HGImageLoader.shared.cachedImage(for: remote))
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Rectangle().fill(showsPlaceholder ? Color.primary.opacity(0.06) : Color.clear)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .blur(radius: privacyMode ? 22 : 0)
                        .animation(Motion.control, value: privacyMode)
                        .transition(.opacity)
                } else {
                    Image(systemName: "film")
                        .font(.title2.weight(.light))
                        .foregroundStyle(.tertiary)
                }
                if privacyMode, image != nil {
                    PrivacyLockOverlay(maxSize: 42)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .clipped()
        .onAppear {
            if let image { onLoaded?(image) }
        }
        .task(id: remote) {
            let loaded = await HGImageLoader.shared.image(for: remote)
            image = loaded
            if let loaded { onLoaded?(loaded) }
        }
    }
}

// MARK: - 排行
struct HGRankSheet: View {
    @State private var kind: HGRankKind = .recommend
    @State private var items: [HGItem] = []
    @State private var loading = false
    @State private var errorText: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MOMNavigationStack {
            ZStack {
                SheetSurfaceBackground().ignoresSafeArea()
                VStack(spacing: 0) {
                    Picker("榜单", selection: $kind) {
                        ForEach(HGRankKind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, Space.margin)
                    .padding(.vertical, Space.sm)

                    ScrollView {
                        if loading, items.isEmpty {
                            ProgressView().tint(Brand.accentText).padding(.top, 80)
                        } else if let errorText, items.isEmpty {
                            VStack(spacing: Space.sm) {
                                Text(errorText)
                                    .font(.footnote)
                                    .foregroundStyle(TextColor.secondary)
                                    .multilineTextAlignment(.center)
                                Button("重试") { Task { await load() } }
                                    .buttonStyle(HGPressStyle())
                                    .foregroundStyle(Brand.accentText)
                            }
                            .padding(Space.lg)
                        } else if items.isEmpty {
                            Text("该榜单暂无数据，请切换榜单或稍后重试")
                                .font(.footnote)
                                .foregroundStyle(TextColor.secondary)
                                .multilineTextAlignment(.center)
                                .padding(Space.lg)
                        } else {
                            HGPosterGrid(items: items)
                                .padding(.horizontal, Space.margin)
                                .padding(.bottom, Space.xxl)
                        }
                    }
                }
            }
            .navigationTitle("排行榜")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task(id: kind) { await load() }
    }

    private func load() async {
        loading = true
        errorText = nil
        do {
            items = try await HGService.shared.rankItems(kind: kind)
            HGImageLoader.shared.warm(items.map(\.coverRemote), limit: 100)
        } catch {
            errorText = error.localizedDescription
            items = []
        }
        loading = false
    }
}

// MARK: - 专题
struct HGTopicSheet: View {
    @ObservedObject var store: HGStore
    @Environment(\.dismiss) private var dismiss
    @Namespace private var zoomNamespace

    var body: some View {
        MOMNavigationStack {
            ZStack {
                SheetSurfaceBackground().ignoresSafeArea()
                ScrollView {
                    VStack(spacing: Space.sm) {
                        if store.topics.isEmpty {
                            ProgressView().tint(Brand.accentText).padding(.top, 80)
                        } else {
                            ForEach(store.topics) { topic in
                                NavigationLink {
                                    HGTopicItemsView(topic: topic)
                                        .momZoomDestination(id: "hg-topic-\(topic.slug)", in: zoomNamespace)
                                } label: {
                                    topicRow(topic)
                                        .momZoomSource(id: "hg-topic-\(topic.slug)", in: zoomNamespace)
                                }
                                .buttonStyle(HGPressStyle())
                            }
                        }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.vertical, Space.sm)
                }
            }
            .navigationTitle("专题")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task { await store.loadTopics() }
    }

    private func topicRow(_ topic: HGTopic) -> some View {
        GlassCard(radius: Radius.row, padding: Space.sm) {
            HStack(spacing: Space.sm) {
                HGPosterImage(remote: topic.coverRemote)
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(topic.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !topic.intro.isEmpty {
                        Text(topic.intro)
                            .font(.footnote)
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(2)
                    }
                    Text(topic.countText)
                        .font(.caption)
                        .foregroundStyle(Brand.accentText)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

struct HGTopicItemsView: View {
    let topic: HGTopic
    @State private var items: [HGItem] = []
    @State private var loading = true
    @State private var errorText: String?

    var body: some View {
        ZStack {
            SheetSurfaceBackground().ignoresSafeArea()
            ScrollView {
                if loading, items.isEmpty {
                    ProgressView().tint(Brand.accentText).padding(.top, 80)
                } else if let errorText, items.isEmpty {
                    VStack(spacing: Space.sm) {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(TextColor.secondary)
                            .multilineTextAlignment(.center)
                        Button("重试") { Task { await load() } }
                            .buttonStyle(HGPressStyle())
                            .foregroundStyle(Brand.accentText)
                    }
                    .padding(Space.lg)
                } else {
                    HGPosterGrid(items: items)
                        .padding(.horizontal, Space.margin)
                        .padding(.bottom, Space.xxl)
                }
            }
        }
        .navigationTitle(topic.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        loading = true
        errorText = nil
        do {
            items = try await HGService.shared.topicItems(slug: topic.slug)
            HGImageLoader.shared.warm(items.map(\.coverRemote), limit: 100)
        } catch {
            errorText = error.localizedDescription
            items = []
        }
        loading = false
    }
}

// MARK: - 线路
struct HGLineSheet: View {
    @StateObject private var model = HGLineStore()
    @State private var customLine = ""
    @State private var showCustom = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MOMNavigationStack {
            ZStack {
                SheetSurfaceBackground().ignoresSafeArea()
                ScrollView {
                    VStack(spacing: Space.sm) {
                        GlassCard(radius: Radius.card, padding: Space.md) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("当前线路")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(model.currentLine)
                                    .font(.footnote.monospaced())
                                    .foregroundStyle(TextColor.secondary)
                                    .lineLimit(2)
                                Text(model.summary)
                                    .font(.caption)
                                    .foregroundStyle(Brand.accentText)
                            }
                        }

                        GlassCard(radius: Radius.row, padding: Space.sm) {
                            HStack(spacing: Space.xs) {
                                actionButton("自动测速", icon: "speedometer", busy: model.isProbing) {
                                    Task { await model.autoSelect() }
                                }
                                actionButton("检测候选", icon: "waveform.path.ecg", busy: model.isProbing) {
                                    Task { await model.probe() }
                                }
                                actionButton("刷新线路", icon: "arrow.clockwise", busy: model.isRefreshing) {
                                    Task { await model.refresh() }
                                }
                            }
                        }

                        GlassCard(radius: Radius.row, padding: Space.sm) {
                            HStack(spacing: Space.xs) {
                                actionButton("发布页核对", icon: "doc.text.magnifyingglass", busy: model.isRefreshing) {
                                    Task { await model.checkPublishLines() }
                                }
                                actionButton("恢复自动", icon: "arrow.uturn.backward", busy: false) {
                                    model.reset()
                                }
                                actionButton("检测失效", icon: "trash", busy: model.isProbing) {
                                    Task { await model.probeDead() }
                                }
                                if !model.deadLines.isEmpty {
                                    actionButton("删除 \(model.deadLines.count)", icon: "trash.slash", busy: false) {
                                        model.removeDead()
                                    }
                                }
                            }
                        }

                        if let message = model.message {
                            Text(message)
                                .font(.footnote)
                                .foregroundStyle(TextColor.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                        }

                        HStack {
                            Text("候选线路")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Spacer()
                            Button {
                                showCustom.toggle()
                            } label: {
                                Label("自定义", systemImage: "plus")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Brand.accentText)
                            }
                            .buttonStyle(HGPressStyle())
                        }
                        .padding(.top, Space.xs)

                        if showCustom {
                            GlassCard(radius: Radius.row, padding: Space.sm) {
                                HStack(spacing: Space.xs) {
                                    TextField("https://example.com", text: $customLine)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .font(.footnote.monospaced())
                                    Button("保存") {
                                        model.custom(customLine)
                                        customLine = ""
                                        showCustom = false
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(Brand.accentControl)
                                    .disabled(!customLine.lowercased().hasPrefix("http"))
                                }
                            }
                        }

                        ForEach(model.lines, id: \.self) { line in
                            lineRow(line)
                        }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.vertical, Space.sm)
                }
            }
            .navigationTitle("线路与测速")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { model.reload() }
        .alert(item: $model.alert) { item in
            if item.confirmsRemoveDead {
                return Alert(
                    title: Text(item.title),
                    message: Text(item.message),
                    primaryButton: .destructive(Text("删除失效线路")) { model.removeDead() },
                    secondaryButton: .cancel(Text("取消"))
                )
            }
            return Alert(
                title: Text(item.title),
                message: Text(item.message),
                dismissButton: .default(Text("好"))
            )
        }
    }

    private func actionButton(_ title: String, icon: String, busy: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                if busy {
                    ProgressView().tint(Brand.accentText).frame(height: 20)
                } else {
                    Image(systemName: icon)
                        .momScaledFont(17, weight: .semibold)
                        .foregroundStyle(Brand.accentText)
                        .frame(height: 20)
                }
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(HGPressStyle())
        .disabled(busy)
    }

    private func lineRow(_ line: String) -> some View {
        let probe = model.probes[line]
        let selected = line == model.currentLine
        return ZStack(alignment: .trailing) {
            Button {
                model.select(line)
            } label: {
                GlassCard(radius: Radius.row, padding: Space.sm) {
                    HStack(spacing: Space.sm) {
                        Image(systemName: selected ? "checkmark.circle.fill" : (probe?.reachable == true ? "circle.fill" : "circle"))
                            .momScaledFont(16, weight: .semibold)
                            .foregroundStyle(selected ? Brand.accentText : (probe?.reachable == true ? Brand.accentText : Color.primary.opacity(0.24)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(URL(string: line)?.host ?? line)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text(line)
                                .font(.caption2.monospaced())
                                .foregroundStyle(TextColor.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if let probe {
                            Text(probe.latencyText)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(probe.reachable ? Brand.accentText : TextColor.secondary)
                        }
                        // 给右上角删除按钮留出命中区，避免文字与按钮重叠。
                        Color.clear.frame(width: 30, height: 28)
                    }
                }
            }
            .buttonStyle(HGPressStyle())
            .accessibilityLabel("切换到线路 \(line)")

            Button {
                model.remove(line)
            } label: {
                Image(systemName: "trash")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TextColor.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HGPressStyle())
            .padding(.trailing, Space.sm)
            .disabled(model.lines.count <= 1 || selected)
            .accessibilityLabel("删除线路")
        }
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
    }
}

// MARK: - 玻璃与返回

/// 黄果统一按压反馈：缩放 + 透明度 + 轻触感，覆盖所有自绘玻璃按钮。
/// One 模块的按钮反馈更明显，这里对齐到同一强度，避免玻璃胶囊“按下去没反应”。
struct HGPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var scale: CGFloat = 0.93

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? scale : 1))
            .opacity(configuration.isPressed ? 0.76 : 1)
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { pressed in
                guard pressed else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
    }
}

struct HGGlassCircle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Circle().fill(scheme == .dark ? Color(hex: 0x1E1E24) : .white))
                .overlay(Circle().stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

struct HGGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Capsule().fill(scheme == .dark ? Color(hex: 0x1E1E24) : .white))
                .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

private struct HGSelectedCapsule: ViewModifier {
    let selected: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if selected {
            content
                .background(Brand.accent, in: Capsule())
        } else if reduceTransparency {
            content
                .background(Capsule().fill(scheme == .dark ? Color(hex: 0x1E1E24) : .white))
                .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

private struct ScrollClipDisabledIfAvailable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.scrollClipDisabled()
        } else {
            content
        }
    }
}

extension View {
    @ViewBuilder
    func scrollClipDisabledIfAvailable() -> some View {
        modifier(ScrollClipDisabledIfAvailable())
    }
}

struct HGNativeSwipeBackEnabler: UIViewControllerRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        HGSwipeBackController(coordinator: context.coordinator)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var navigation: UINavigationController?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigation else { return false }
            // 推入/返回转场进行中不再次触发，避免连击导致一次多退一层。
            return navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
        }
    }

    private final class HGSwipeBackController: UIViewController {
        weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            let navigation = navigationController
                ?? view.window?.rootViewController.flatMap(Self.findNavigation)
            guard let navigation else { return }
            coordinator?.navigation = navigation
            navigation.interactivePopGestureRecognizer?.delegate = coordinator
            navigation.interactivePopGestureRecognizer?.isEnabled = true
        }

        private static func findNavigation(_ controller: UIViewController) -> UINavigationController? {
            if let navigation = controller as? UINavigationController { return navigation }
            for child in controller.children {
                if let found = findNavigation(child) { return found }
            }
            return controller.presentedViewController.flatMap(findNavigation)
        }
    }
}
