import SwiftUI
import UIKit
import MOMDesign

// MARK: - 复用 Hub 视觉的可组合组件
// BOX 独立模块复用这里的搜索栏、分类胶囊、两列瀑布流、封面卡与详情页骨架，
// 保持与 Hub 订阅完全一致的封面列表和详情页体验；数据与运行时仍由各自模块隔离。

public struct HubInlineSearchBar: View {
    @Binding private var text: String
    private let placeholder: String
    private let onSubmit: () -> Void
    private let onClear: () -> Void
    @FocusState private var focused: Bool

    public init(
        text: Binding<String>,
        placeholder: String,
        onSubmit: @escaping () -> Void,
        onClear: @escaping () -> Void
    ) {
        self._text = text
        self.placeholder = placeholder
        self.onSubmit = onSubmit
        self.onClear = onClear
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .onSubmit {
                    dismissSearch()
                    onSubmit()
                }
            if !text.isEmpty {
                Button {
                    dismissSearch()
                    onClear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.momRowPress)
                .accessibilityLabel("清除搜索")
            }
            Button("搜索") {
                dismissSearch()
                onSubmit()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Brand.accentText)
            .buttonStyle(.momRowPress)
        }
        .padding(.horizontal, 13)
        .frame(height: 42)
        .modifier(HubGlassCapsule())
    }

    private func dismissSearch() {
        focused = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}

public struct HubMenuCapsule<Content: View>: View {
    private let title: String
    private let content: () -> Content

    public init(title: String = "分类", @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    public var body: some View {
        Menu {
            content()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.footnote.weight(.semibold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .modifier(HubGlassCapsule())
        .accessibilityLabel(title)
    }
}

private struct HubReusableGridMetrics {
    let spacing: CGFloat
    let itemWidth: CGFloat
    let cornerRadius: CGFloat

    init(width: CGFloat) {
        let spacing: CGFloat = Space.sm
        let available = max(width - Space.margin * 2, 1)
        let rawItemWidth = max((available - spacing) / 2, 1)
        let itemWidth = max(floor(rawItemWidth * 2) / 2, 1)
        self.spacing = spacing
        self.itemWidth = itemWidth
        self.cornerRadius = min(max(itemWidth * 0.095, 10), 20)
    }
}

private struct HubReusableColumns {
    var leading: [HubItem] = []
    var trailing: [HubItem] = []
}

/// Hub 同款双列瀑布流：固定奇偶分列，卡片按真实封面比例自适应高度。
public struct HubCoverWaterfall<Destination: View>: View {
    private let items: [HubItem]
    private let referer: String
    private let zoomPrefix: String
    private let parentZoomNamespace: Namespace.ID?
    private let destination: (HubItem) -> Destination
    @Namespace private var localNamespace
    @State private var viewWidth: CGFloat = 0

    public init(
        items: [HubItem],
        referer: String = "",
        zoomPrefix: String,
        parentZoomNamespace: Namespace.ID? = nil,
        @ViewBuilder destination: @escaping (HubItem) -> Destination
    ) {
        self.items = items
        self.referer = referer
        self.zoomPrefix = zoomPrefix
        self.parentZoomNamespace = parentZoomNamespace
        self.destination = destination
    }

    private var activeZoomNamespace: Namespace.ID {
        parentZoomNamespace ?? localNamespace
    }

    public var body: some View {
        let metrics = HubReusableGridMetrics(width: viewWidth > 0 ? viewWidth : 393)
        let columns = splitColumns(items)
        HStack(alignment: .top, spacing: metrics.spacing) {
            waterfallColumn(columns.leading, metrics: metrics)
            waterfallColumn(columns.trailing, metrics: metrics)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, Space.margin)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { viewWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { newValue in viewWidth = newValue }
            }
        )
    }

    private func splitColumns(_ items: [HubItem]) -> HubReusableColumns {
        var columns = HubReusableColumns()
        for (index, item) in items.enumerated() {
            if index.isMultiple(of: 2) {
                columns.leading.append(item)
            } else {
                columns.trailing.append(item)
            }
        }
        return columns
    }

    private func waterfallColumn(_ items: [HubItem], metrics: HubReusableGridMetrics) -> some View {
        LazyVStack(alignment: .leading, spacing: Space.md) {
            ForEach(items) { item in
                let zoomID = "\(zoomPrefix)-\(item.id)"
                NavigationLink {
                    destination(item)
                        .momZoomDestination(id: zoomID, in: activeZoomNamespace)
                } label: {
                    HubItemCard(
                        item: item,
                        referer: referer,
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
}

/// Hub 同款详情页骨架：高斯模糊封面背景、16:9 封面卡、标题/标签、玻璃播放与喜欢按钮、简介与选集。
public struct HubDetailShell<Footer: View>: View {
    private let item: HubItem
    private let referer: String
    private let descriptionText: String
    private let episodes: [HubEpisode]
    private let createdAt: String
    private let playbackBusy: Bool
    private let detailLoading: Bool
    private let detailError: String?
    private let isLiked: Bool
    private let onPlay: () -> Void
    private let onEpisodeTap: (Int) -> Void
    private let onToggleFavorite: () -> Void
    private let extraPlayTitle: String?
    private let extraPlaySymbol: String
    private let extraPlayVisible: Bool
    private let extraPlayBusy: Bool
    private let onExtraPlay: (() -> Void)?
    private let footer: () -> Footer

    @State private var coverAspectRatio: CGFloat = HubCoverRatio.fallback
    @State private var visibleEpisodeCount = 20

    public init(
        item: HubItem,
        referer: String = "",
        descriptionText: String,
        episodes: [HubEpisode],
        createdAt: String = "",
        playbackBusy: Bool,
        detailLoading: Bool,
        detailError: String?,
        isLiked: Bool,
        onPlay: @escaping () -> Void,
        onEpisodeTap: @escaping (Int) -> Void,
        onToggleFavorite: @escaping () -> Void,
        extraPlayTitle: String? = nil,
        extraPlaySymbol: String = "list.bullet",
        extraPlayVisible: Bool = true,
        extraPlayBusy: Bool = false,
        onExtraPlay: (() -> Void)? = nil,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.item = item
        self.referer = referer
        self.descriptionText = descriptionText
        self.episodes = episodes
        self.createdAt = createdAt
        self.playbackBusy = playbackBusy
        self.detailLoading = detailLoading
        self.detailError = detailError
        self.isLiked = isLiked
        self.onPlay = onPlay
        self.onEpisodeTap = onEpisodeTap
        self.onToggleFavorite = onToggleFavorite
        self.extraPlayTitle = extraPlayTitle
        self.extraPlaySymbol = extraPlaySymbol
        self.extraPlayVisible = extraPlayVisible
        self.extraPlayBusy = extraPlayBusy
        self.onExtraPlay = onExtraPlay
        self.footer = footer
        _coverAspectRatio = State(initialValue: HubCoverRatio.displayRatio(for: item.cover))
    }

    private var shouldShowEpisodes: Bool {
        episodes.count > 1 || episodes.first?.title != "第 1 集"
    }

    public var body: some View {
        ZStack {
            HubBlurredCoverBackground(urlString: item.cover, referer: referer)

            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    headerCard
                    playSection
                    if let detailError {
                        messageCard(detailError)
                    }
                    if !descriptionText.isEmpty {
                        sectionCard(title: "简介") {
                            Text(descriptionText)
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                                .lineSpacing(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if shouldShowEpisodes {
                        episodesSection
                    }
                    footer()
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.sm)
                .padding(.bottom, Space.xxl)
            }
        }
        .onChange(of: item.cover) { cover in
            coverAspectRatio = HubCoverRatio.displayRatio(for: cover)
        }
        .onChange(of: episodes.count) { _ in
            visibleEpisodeCount = 20
        }
    }

    private var headerCard: some View {
        VStack(spacing: Space.md) {
            HubRemoteImage(
                urlString: item.cover,
                referer: referer,
                aspectRatio: coverAspectRatio,
                onImageLoaded: { image in
                    if let ratio = HubCoverRatio.ratio(of: image) {
                        coverAspectRatio = ratio
                    }
                }
            )
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .stroke(Color.white.opacity(0.16), lineWidth: 0.6)
            )
            .shadow(color: Color.black.opacity(0.26), radius: 20, y: 10)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityLabel("封面")

            headerInfo
        }
    }

    private var headerInfo: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.title)
                .font(.headline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !item.cateName.isEmpty || !episodes.isEmpty || !createdAt.isEmpty {
                HStack(spacing: 10) {
                    if !item.cateName.isEmpty {
                        Text(item.cateName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                            .lineLimit(1)
                    }
                    if !episodes.isEmpty {
                        Label("共 \(episodes.count) 集", systemImage: "rectangle.stack")
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(1)
                    }
                    if !createdAt.isEmpty {
                        Text(createdAt)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }

            if !item.tags.isEmpty {
                HubTagFlow(tags: item.tags)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var playSection: some View {
        VStack(spacing: Space.xs) {
            HStack(spacing: 12) {
                Button {
                    onPlay()
                } label: {
                    HStack(spacing: 8) {
                        if playbackBusy {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Brand.onAccentControl)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.subheadline.weight(.bold))
                        }
                        Text(playbackBusy ? "正在解析…" : "播放正片")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Brand.onAccentControl)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 46)
                    .contentShape(Capsule())
                }
                .buttonStyle(HubPressStyle())
                .modifier(HubGlassCapsule(tint: Brand.accentControl))
                .disabled(playbackBusy || detailLoading)
                .accessibilityLabel("播放正片")

                if let extraPlayTitle, extraPlayVisible, let onExtraPlay {
                    Button {
                        onExtraPlay()
                    } label: {
                        HStack(spacing: 4) {
                            if extraPlayBusy {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: extraPlaySymbol)
                                    .font(.footnote.weight(.semibold))
                            }
                            Text(extraPlayTitle)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .frame(height: 46)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(HubPressStyle())
                    .modifier(HubGlassCapsule())
                    .disabled(playbackBusy || detailLoading || extraPlayBusy)
                    .accessibilityLabel(extraPlayTitle)
                }

                Button {
                    withAnimation(Motion.favorite) {
                        onToggleFavorite()
                    }
                } label: {
                    Image(systemName: isLiked ? "heart.fill" : "heart")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(isLiked ? Color.red : Color.primary)
                        .frame(width: 46, height: 46)
                        .contentShape(Circle())
                }
                .buttonStyle(HubPressStyle())
                .modifier(HubGlassCapsule())
                .accessibilityLabel(isLiked ? "取消喜欢" : "喜欢")
                .accessibilityValue(isLiked ? "已喜欢" : "未喜欢")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if detailLoading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在加载详情…")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var episodesSection: some View {
        let visible = Array(episodes.prefix(max(visibleEpisodeCount, 20)))
        return sectionCard(title: "选集") {
            VStack(spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    ForEach(visible) { episode in
                        Button {
                            onEpisodeTap(episode.index)
                        } label: {
                            Text(episode.compactTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.momRowPress)
                        .disabled(playbackBusy)
                    }
                }
                if visible.count < episodes.count {
                    Button {
                        visibleEpisodeCount = min(episodes.count, visibleEpisodeCount + 20)
                    } label: {
                        Text("加载更多（还有 \(episodes.count - visible.count) 集）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.momRowPress)
                    .accessibilityLabel("加载更多剧集，还有 \(episodes.count - visible.count) 集")
                }
            }
        }
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func messageCard(_ text: String) -> some View {
        GlassCard(radius: Radius.row, padding: Space.sm) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
                Text(text)
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                Spacer(minLength: 0)
            }
        }
    }
}