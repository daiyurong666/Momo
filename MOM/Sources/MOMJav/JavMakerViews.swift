import SwiftUI
import MOMDesign
import MOMGate

enum JavMakerViewMode: String, CaseIterable, Identifiable {
    case showcase
    case compact

    var id: String { rawValue }

    var title: String {
        switch self {
        case .showcase: return "含代表作"
        case .compact: return "紧凑模式"
        }
    }

    var pageSize: Int {
        switch self {
        case .showcase: return 10
        case .compact: return 20
        }
    }
}

@MainActor
final class JavMakerRankingModel: ObservableObject {
    @Published var region = "jav"
    @Published var data: JavRankingMakerData?
    @Published var isLoading = false
    @Published var errorMessage: String?
    private var loadedRegion = ""
    private var generation = UUID()

    func load(region: String, forceRefresh: Bool = false) async {
        if !forceRefresh, loadedRegion == region, data != nil { return }
        let token = UUID()
        generation = token
        if self.region != region {
            self.region = region
            data = nil
        }
        isLoading = data == nil
        errorMessage = nil
        do {
            let result = try await JavRankingSiteService.shared.loadMakerRanking(region: region, forceRefresh: forceRefresh)
            guard generation == token, !Task.isCancelled else { return }
            data = result
            loadedRegion = region
            isLoading = false
            var covers: [String] = []
            for maker in result.makers {
                covers.append(contentsOf: (maker.representativeVideos ?? []).compactMap(\.coverUrl))
            }
            JavImageLoader.shared.prefetch(covers, source: .javranking, concurrency: 10)
            MOMRuntimeLog.log("[Jav] 片商榜已加载 region=\(region) total=\(result.total) loaded=\(result.makers.count)")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            isLoading = false
            if data == nil { errorMessage = error.localizedDescription }
            MOMRuntimeLog.log("[Jav] 片商榜加载失败 region=\(region) error=\(error.localizedDescription)")
        }
    }
}

struct JavMakerRankingView: View {
    let initialRegion: String
    let zoomNamespace: Namespace.ID?

    @StateObject private var model = JavMakerRankingModel()
    @State private var region = "jav"
    @State private var viewMode: JavMakerViewMode = .showcase
    @State private var page = 1

    init(initialRegion: String = "jav", zoomNamespace: Namespace.ID? = nil) {
        self.initialRegion = initialRegion == "western" ? "western" : "jav"
        self.zoomNamespace = zoomNamespace
        _region = State(initialValue: initialRegion == "western" ? "western" : "jav")
    }

    private var sortedMakers: [JavRankingMaker] {
        let makers = model.data?.makers ?? []
        let indexed = makers.enumerated()
        return indexed.sorted { lhs, rhs in
            if lhs.element.rank != rhs.element.rank { return lhs.element.rank < rhs.element.rank }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private var pageSize: Int { viewMode.pageSize }

    private var totalPages: Int {
        max(1, Int(ceil(Double(sortedMakers.count) / Double(pageSize))))
    }

    private var pagedMakers: [JavRankingMaker] {
        let list = sortedMakers
        let safePage = min(max(1, page), totalPages)
        let start = (safePage - 1) * pageSize
        guard start < list.count else { return [] }
        return Array(list[start..<min(start + pageSize, list.count)])
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack {
                DynamicBackground().ignoresSafeArea()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.md) {
                        Color.clear.frame(height: 0).id("jav-ranking-top")
                        header
                        controls
                        content(proxy: proxy)
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.bottom, Space.xxl)
                }
                .refreshable {
                    await model.load(region: region, forceRefresh: true)
                }
            }
        }
        .navigationTitle("片商榜")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: region) {
            page = 1
            await model.load(region: region)
        }
        .onChange(of: viewMode) { _ in page = 1 }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text("片商榜")
                    .momScaledFont(27, weight: .black, maxScale: 1.6)
                    .foregroundStyle(.primary)
                Spacer(minLength: Space.xs)
            }
            Text("按片商战力积分与收录作品数量排序，可切换含代表作展示")
                .momScaledFont(13, weight: .regular)
                .foregroundStyle(TextColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let data = model.data, data.region == region || data.region == nil {
                Text("已载入 \(data.makers.count) 家片商 · 站点总计 \(data.total) 家")
                    .momScaledFont(12.5, weight: .medium)
                    .foregroundStyle(TextColor.secondary)
                    .padding(.top, 2)
            }
        }
        .padding(.top, Space.xs)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.xs) {
                    JavRankingFilterChip(title: "日本 JAV", selected: region == "jav", horizontalPadding: 12, verticalPadding: 7) {
                        region = "jav"
                    }
                    JavRankingFilterChip(title: "欧美 Western", selected: region == "western", horizontalPadding: 12, verticalPadding: 7) {
                        region = "western"
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.xs) {
                    ForEach(JavMakerViewMode.allCases) { mode in
                        JavRankingFilterChip(title: "\(mode.title) · 每页\(mode.pageSize)", selected: viewMode == mode, horizontalPadding: 11, verticalPadding: 7) {
                            viewMode = mode
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func content(proxy: ScrollViewProxy) -> some View {
        if model.data == nil && model.isLoading {
            JavRankingLoadingView(title: "正在载入片商榜…")
        } else if model.data == nil, let errorMessage = model.errorMessage {
            JavRankingStateView(
                icon: "wifi.exclamationmark",
                title: "片商榜加载失败",
                message: errorMessage,
                retryTitle: "重新加载",
                retry: { Task { await model.load(region: region, forceRefresh: true) } }
            )
        } else if pagedMakers.isEmpty {
            JavRankingStateView(icon: "building.2", title: "暂无片商", message: "当前地区片商榜没有返回数据。")
        } else {
            LazyVStack(spacing: Space.sm) {
                ForEach(pagedMakers, id: \.identity) { maker in
                    JavMakerCardView(maker: maker, viewMode: viewMode, zoomNamespace: zoomNamespace)
                }
            }
            JavRankingPagination(
                page: $page,
                totalPages: totalPages,
                totalCount: sortedMakers.count,
                pageSize: pageSize,
                scrollProxy: proxy,
                scrollAnchorID: "jav-ranking-top"
            )
        }
    }
}

private struct JavMakerFollowButton: View {
    let followID: String
    @State private var following: Bool

    init(followID: String) {
        self.followID = followID
        _following = State(initialValue: JavRankingFollowStore.isFollowing(followID))
    }

    var body: some View {
        Button {
            following = JavRankingFollowStore.toggle(followID)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: following ? "checkmark" : "plus")
                    .font(.caption.weight(.bold))
                Text(following ? "已关注" : "关注")
                    .momScaledFont(12.5, weight: .semibold)
                    .lineLimit(1)
            }
            .foregroundStyle(following ? Brand.onAccent : Brand.accentText)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .modifier(JavSelectedCapsule(selected: following))
            .contentShape(Capsule())
        }
        .buttonStyle(JavPressStyle(scale: 0.94))
        .accessibilityLabel(following ? "取消关注" : "关注")
    }
}

private struct JavMakerCardView: View {
    let maker: JavRankingMaker
    let viewMode: JavMakerViewMode
    let zoomNamespace: Namespace.ID?

    private var representatives: [JavRankingVideo] {
        Array((maker.representativeVideos ?? []).prefix(4))
    }

    var body: some View {
        GlassCard(radius: Radius.card, padding: Space.sm) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(alignment: .center, spacing: Space.xs) {
                    JavRankingBadge(
                        text: "#\(maker.rank)",
                        foreground: Brand.accentText,
                        background: Brand.accent.opacity(0.10),
                        border: Brand.accent.opacity(0.18)
                    )
                    Text("\(JavRankingFormat.score(maker.score)) · \(maker.rankedVideoCount) 部")
                        .momScaledFont(12.5, weight: .semibold, maxScale: 1.5)
                        .foregroundStyle(TextColor.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    JavMakerFollowButton(followID: "maker-\(maker.slug.isEmpty ? maker.name : maker.slug)")
                }

                NavigationLink(destination: JavMakerDetailView(slug: maker.slug, name: maker.name, zoomNamespace: zoomNamespace)) {
                    HStack(spacing: 6) {
                        Text(maker.name)
                            .momScaledFont(17, weight: .bold, maxScale: 1.6)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(TextColor.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(JavPressStyle(scale: 0.98))

                if !maker.topActresses.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("核心女优")
                            .momScaledFont(11.5, weight: .semibold)
                            .foregroundStyle(TextColor.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(maker.topActresses) { actress in
                                    if !actress.slug.isEmpty {
                                        NavigationLink(destination: JavActorDetailView(slug: actress.slug, name: actress.name, zoomNamespace: zoomNamespace)) {
                                            HStack(spacing: 4) {
                                                Text(actress.name)
                                                    .momScaledFont(12, weight: .medium, maxScale: 1.4)
                                                    .lineLimit(1)
                                                if let count = actress.filmCount, count > 0 {
                                                    Text("\(count)")
                                                        .momScaledFont(11, weight: .bold, maxScale: 1.3)
                                                        .foregroundStyle(TextColor.secondary)
                                                }
                                            }
                                            .foregroundStyle(Brand.accentText)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5)
                                            .background(Brand.accent.opacity(0.10), in: Capsule())
                                        }
                                        .buttonStyle(JavPressStyle(scale: 0.94))
                                    } else {
                                        Text(actress.name)
                                            .momScaledFont(12, weight: .medium, maxScale: 1.4)
                                            .lineLimit(1)
                                            .foregroundStyle(TextColor.secondary)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5)
                                            .background(Color.primary.opacity(0.06), in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                }

                if viewMode == .showcase, !representatives.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("代表作")
                            .momScaledFont(11.5, weight: .semibold)
                            .foregroundStyle(TextColor.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: Space.xs) {
                                ForEach(representatives) { video in
                                    NavigationLink(destination: JavRankingDetailLink(video: video, namespace: zoomNamespace)) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            JavCoverImage(
                                                urlString: video.coverUrl ?? "",
                                                source: .javranking,
                                                contentMode: .fit,
                                                adaptsToOriginalAspect: true,
                                                fallbackAspectRatio: JavRankingCoverAspect.ratio
                                            )
                                            .frame(width: 150)
                                            .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                                            Text(video.displayTitle)
                                                .momScaledFont(11.5, weight: .medium, maxScale: 1.4)
                                                .foregroundStyle(.primary)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                                .frame(width: 150, alignment: .leading)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(JavPressStyle(scale: 0.96))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 片商详情

enum JavMakerTab: String, CaseIterable, Identifiable {
    case films
    case reviews

    var id: String { rawValue }

    var title: String {
        switch self {
        case .films: return "收录作品"
        case .reviews: return "社区评价"
        }
    }
}

@MainActor
final class JavMakerDetailModel: ObservableObject {
    @Published var detail: JavMakerDetailData?
    @Published var isLoading = false
    @Published var errorMessage: String?
    private var loadedSlug = ""
    private var generation = UUID()

    func load(slug: String, forceRefresh: Bool = false) async {
        if !forceRefresh, loadedSlug == slug, detail != nil { return }
        let token = UUID()
        generation = token
        if loadedSlug != slug {
            detail = nil
            loadedSlug = slug
        }
        isLoading = detail == nil
        errorMessage = nil
        do {
            let result = try await JavRankingSiteService.shared.loadMakerDetail(slug: slug, forceRefresh: forceRefresh)
            guard generation == token, !Task.isCancelled else { return }
            detail = result
            loadedSlug = slug
            isLoading = false
            JavImageLoader.shared.prefetch(Array(result.works.prefix(60).compactMap(\.coverUrl)), source: .javranking, concurrency: 10)
            MOMRuntimeLog.log("[Jav] 片商详情已加载 slug=\(slug) works=\(result.works.count)")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            isLoading = false
            if detail == nil { errorMessage = error.localizedDescription }
            MOMRuntimeLog.log("[Jav] 片商详情加载失败 slug=\(slug) error=\(error.localizedDescription)")
        }
    }
}

struct JavMakerDetailView: View {
    let slug: String
    let name: String?
    let zoomNamespace: Namespace.ID?

    @StateObject private var model = JavMakerDetailModel()
    @State private var tab: JavMakerTab = .films
    @State private var sort: JavCollectionSort = .rank
    @State private var filmsPage = 1
    @State private var following: Bool

    private let pageSize = 20

    init(slug: String, name: String? = nil, zoomNamespace: Namespace.ID? = nil) {
        self.slug = slug
        self.name = name
        self.zoomNamespace = zoomNamespace
        _following = State(initialValue: JavRankingFollowStore.isFollowing("maker-\(slug)"))
    }

    private var sortedWorks: [JavRankingVideo] {
        let works = model.detail?.works ?? []
        let order = Dictionary(works.enumerated().map { ($0.element.displayIdentity, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return works.sorted { lhs, rhs in
            switch sort {
            case .rank:
                let lr = lhs.rank ?? Int.max
                let rr = rhs.rank ?? Int.max
                if lr != rr { return lr < rr }
                return (order[lhs.displayIdentity] ?? 0) < (order[rhs.displayIdentity] ?? 0)
            case .newest:
                let ld = lhs.releaseDate ?? ""
                let rd = rhs.releaseDate ?? ""
                if ld.isEmpty != rd.isEmpty { return !ld.isEmpty }
                if ld != rd { return ld > rd }
                let ls = lhs.score ?? 0
                let rs = rhs.score ?? 0
                if ls != rs { return ls > rs }
                return (order[lhs.displayIdentity] ?? 0) < (order[rhs.displayIdentity] ?? 0)
            case .oldest:
                let ld = lhs.releaseDate ?? ""
                let rd = rhs.releaseDate ?? ""
                if ld.isEmpty != rd.isEmpty { return !ld.isEmpty }
                if ld != rd { return ld < rd }
                let ls = lhs.score ?? 0
                let rs = rhs.score ?? 0
                if ls != rs { return ls > rs }
                return (order[lhs.displayIdentity] ?? 0) < (order[rhs.displayIdentity] ?? 0)
            }
        }
    }

    private var totalPages: Int {
        max(1, Int(ceil(Double(sortedWorks.count) / Double(pageSize))))
    }

    private var pagedWorks: [JavRankingVideo] {
        let list = sortedWorks
        let safePage = min(max(1, filmsPage), totalPages)
        let start = (safePage - 1) * pageSize
        guard start < list.count else { return [] }
        return Array(list[start..<min(start + pageSize, list.count)])
    }

    private var displayName: String {
        if let detailName = model.detail?.name, !detailName.isEmpty { return detailName }
        if let name, !name.isEmpty { return name }
        return "片商详情"
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack {
                DynamicBackground().ignoresSafeArea()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.md) {
                        Color.clear.frame(height: 0).id("jav-ranking-top")
                        if let detail = model.detail {
                            profileCard(detail)
                            Color.clear.frame(height: 0).id("jav-maker-works-top")
                            tabBar(detail)
                            tabContent(detail, proxy: proxy)
                        } else if model.isLoading {
                            JavRankingLoadingView(title: "正在载入片商档案与全部作品…")
                            Text("部分片商作品可达数千部，页面数据在后台解析，请稍候。")
                                .momScaledFont(12.5, weight: .regular)
                                .foregroundStyle(TextColor.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, Space.lg)
                        } else if let errorMessage = model.errorMessage {
                            JavRankingStateView(
                                icon: "wifi.exclamationmark",
                                title: "片商详情加载失败",
                                message: errorMessage,
                                retryTitle: "重新加载",
                                retry: { Task { await model.load(slug: slug, forceRefresh: true) } }
                            )
                        } else {
                            JavRankingLoadingView(title: "正在准备片商档案…")
                        }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.bottom, Space.xxl)
                }
                .refreshable {
                    await model.load(slug: slug, forceRefresh: true)
                }
            }
        }
        .navigationTitle(displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load(slug: slug) }
    }

    private func profileCard(_ detail: JavMakerDetailData) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(alignment: .center, spacing: Space.xs) {
                    JavRankingBadge(text: "片商榜", foreground: Brand.accentText, background: Brand.accent.opacity(0.10))
                    if !detail.rankText.isEmpty {
                        JavRankingBadge(
                            text: "#\(detail.rankText)",
                            foreground: Brand.accentText,
                            background: Brand.accent.opacity(0.10),
                            border: Brand.accent.opacity(0.18)
                        )
                    }
                    if !detail.scoreText.isEmpty {
                        JavRankingBadge(text: detail.scoreText.contains("分") ? detail.scoreText : "\(detail.scoreText) 分", foreground: Brand.accentText, background: Brand.accent.opacity(0.10))
                    }
                    Spacer(minLength: 0)
                    Button {
                        following = JavRankingFollowStore.toggle("maker-\(slug)")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: following ? "checkmark" : "plus")
                                .font(.caption.weight(.bold))
                            Text(following ? "已关注" : "关注")
                                .momScaledFont(12.5, weight: .semibold)
                        }
                        .foregroundStyle(following ? Brand.onAccent : Brand.accentText)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .modifier(JavSelectedCapsule(selected: following))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(JavPressStyle(scale: 0.94))
                    .accessibilityLabel(following ? "取消关注 \(detail.name)" : "关注 \(detail.name)")
                }
                Text(detail.name)
                    .momScaledFont(23, weight: .black, maxScale: 1.6)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("共收录 \(detail.works.count) 部作品 · 本地排序分页（每页 \(pageSize) 部）")
                    .momScaledFont(12.5, weight: .medium)
                    .foregroundStyle(TextColor.secondary)
            }
        }
        .padding(.top, Space.xs)
    }

    private func tabBar(_ detail: JavMakerDetailData) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.xs) {
                ForEach(JavMakerTab.allCases) { item in
                    let title = item == .films ? "\(item.title) (\(detail.works.count))" : item.title
                    JavRankingFilterChip(title: title, selected: tab == item, horizontalPadding: 12, verticalPadding: 8) {
                        tab = item
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func tabContent(_ detail: JavMakerDetailData, proxy: ScrollViewProxy) -> some View {
        switch tab {
        case .films:
            if sortedWorks.isEmpty {
                JavRankingStateView(icon: "film", title: "暂无收录作品", message: "该片商当前没有可展示的作品。")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.xs) {
                        ForEach(JavCollectionSort.allCases) { option in
                            JavRankingFilterChip(title: option.title, selected: sort == option, horizontalPadding: 11, verticalPadding: 7) {
                                guard sort != option else { return }
                                sort = option
                                filmsPage = 1
                            }
                        }
                    }
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm)], alignment: .leading, spacing: Space.md) {
                    ForEach(pagedWorks) { video in
                        JavRankingVideoCard(video: video, rank: video.rank, zoomNamespace: zoomNamespace)
                    }
                }
                JavRankingPagination(
                    page: $filmsPage,
                    totalPages: totalPages,
                    totalCount: sortedWorks.count,
                    pageSize: pageSize,
                    scrollProxy: proxy,
                    scrollAnchorID: "jav-maker-works-top"
                )
            }
        case .reviews:
            VStack(spacing: Space.sm) {
                JavRankingStateView(
                    icon: "text.bubble",
                    title: "暂无片商评价，成为第一个评价的人吧！",
                    message: "站点的社区短评在页面打开后动态加载，当前接口未随 HTML 提供评价内容；原生页不编造评价数据。"
                )
                if let url = URL(string: "https://javranking.cc/zh-hans/makers/\(slug)/#reviews") {
                    Link(destination: url) {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.pencil")
                                .font(.footnote.weight(.semibold))
                            Text("前往站点写短评")
                                .momScaledFont(14.5, weight: .semibold)
                        }
                        .foregroundStyle(Brand.onAccentControl)
                        .padding(.horizontal, Space.lg)
                        .padding(.vertical, 11)
                        .modifier(JavGlassPrimaryButton())
                    }
                    .buttonStyle(JavPressStyle(scale: 0.95))
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}