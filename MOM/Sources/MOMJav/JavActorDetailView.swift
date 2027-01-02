import SwiftUI
import MOMDesign
import MOMGate

@MainActor
final class JavActorDetailModel: ObservableObject {
    @Published var detail: JavActorDetailData?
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
            let result = try await JavRankingSiteService.shared.loadActorDetail(slug: slug, forceRefresh: forceRefresh)
            guard generation == token, !Task.isCancelled else { return }
            detail = result
            loadedSlug = slug
            isLoading = false
            var covers = [result.avatarURL]
            covers.append(contentsOf: result.works.compactMap(\.coverUrl))
            covers.append(contentsOf: result.guides.map(\.coverURL))
            JavImageLoader.shared.prefetch(covers, source: .javranking, concurrency: 10)
            MOMRuntimeLog.log("[Jav] 女优详情已加载 slug=\(slug) works=\(result.works.count) guides=\(result.guides.count)")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            isLoading = false
            if detail == nil { errorMessage = error.localizedDescription }
            MOMRuntimeLog.log("[Jav] 女优详情加载失败 slug=\(slug) error=\(error.localizedDescription)")
        }
    }
}

enum JavActorTab: String, CaseIterable, Identifiable {
    case films
    case stories
    case reviews

    var id: String { rawValue }

    var title: String {
        switch self {
        case .films: return "精选作品"
        case .stories: return "星路与八卦"
        case .reviews: return "社区评价"
        }
    }
}

struct JavActorDetailView: View {
    let slug: String
    let name: String?
    let zoomNamespace: Namespace.ID?

    @StateObject private var model = JavActorDetailModel()
    @State private var tab: JavActorTab = .films
    @State private var sort: JavCollectionSort = .rank
    @State private var filmsPage = 1
    @State private var following: Bool

    private let pageSize = 20

    init(slug: String, name: String? = nil, zoomNamespace: Namespace.ID? = nil) {
        self.slug = slug
        self.name = name
        self.zoomNamespace = zoomNamespace
        _following = State(initialValue: JavRankingFollowStore.isFollowing("actor-\(slug)"))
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

    private var filmsTotalPages: Int {
        max(1, Int(ceil(Double(sortedWorks.count) / Double(pageSize))))
    }

    private var pagedWorks: [JavRankingVideo] {
        let list = sortedWorks
        let safePage = min(max(1, filmsPage), filmsTotalPages)
        let start = (safePage - 1) * pageSize
        guard start < list.count else { return [] }
        return Array(list[start..<min(start + pageSize, list.count)])
    }

    private var displayName: String {
        if let detailName = model.detail?.name, !detailName.isEmpty { return detailName }
        if let name, !name.isEmpty { return name }
        return "女优详情"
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
                            Color.clear.frame(height: 0).id("jav-actor-works-top")
                            tabBar(detail)
                            tabContent(detail, proxy: proxy)
                        } else if model.isLoading {
                            JavRankingLoadingView(title: "正在载入女优档案与作品…")
                        } else if let errorMessage = model.errorMessage {
                            JavRankingStateView(
                                icon: "wifi.exclamationmark",
                                title: "女优详情加载失败",
                                message: errorMessage,
                                retryTitle: "重新加载",
                                retry: { Task { await model.load(slug: slug, forceRefresh: true) } }
                            )
                        } else {
                            JavRankingLoadingView(title: "正在准备女优档案…")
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

    private func profileCard(_ detail: JavActorDetailData) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(alignment: .top, spacing: Space.sm) {
                    JavCoverImage(urlString: detail.avatarURL, source: .javranking, contentMode: .fill)
                        .frame(width: 96, height: 126)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                        }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(detail.name)
                            .momScaledFont(22, weight: .black, maxScale: 1.6)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            if !detail.rankText.isEmpty {
                                JavRankingBadge(
                                    text: "女优战力榜 #\(detail.rankText)",
                                    foreground: Brand.accentText,
                                    background: Brand.accent.opacity(0.10),
                                    border: Brand.accent.opacity(0.18)
                                )
                            }
                            if !detail.scoreText.isEmpty {
                                JavRankingBadge(
                                    text: scoreDisplay(detail.scoreText),
                                    foreground: Brand.accentText,
                                    background: Brand.accent.opacity(0.10)
                                )
                            }
                        }
                        if !detail.aliases.isEmpty {
                            Text("别名：\(detail.aliases.joined(separator: " · "))")
                                .momScaledFont(12, weight: .regular, maxScale: 1.4)
                                .foregroundStyle(TextColor.secondary)
                                .lineLimit(2)
                        }
                        if !detail.status.isEmpty {
                            Text("状态：\(detail.status)")
                                .momScaledFont(12, weight: .medium, maxScale: 1.4)
                                .foregroundStyle(TextColor.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Button {
                            following = JavRankingFollowStore.toggle("actor-\(slug)")
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: following ? "checkmark" : "plus")
                                    .font(.caption.weight(.bold))
                                Text(following ? "已关注" : "关注")
                                    .momScaledFont(13.5, weight: .semibold)
                            }
                            .foregroundStyle(following ? Brand.onAccent : Brand.accentText)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .modifier(JavSelectedCapsule(selected: following))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(JavPressStyle(scale: 0.95))
                        .accessibilityLabel(following ? "取消关注 \(detail.name)" : "关注 \(detail.name)")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 126, alignment: .topLeading)
                }

                if !detail.specs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(detail.specs.enumerated()), id: \.offset) { _, spec in
                                JavRankingBadge(text: spec, foreground: .primary, background: Color.primary.opacity(0.07))
                            }
                        }
                    }
                }

                if !detail.summary.isEmpty {
                    Text(detail.summary)
                        .momScaledFont(13.5, weight: .regular, maxScale: 1.7)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func scoreDisplay(_ raw: String) -> String {
        raw.contains("分") ? raw : "\(raw) 分"
    }

    private func tabBar(_ detail: JavActorDetailData) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.xs) {
                ForEach(JavActorTab.allCases) { item in
                    JavRankingFilterChip(title: tabTitle(item, worksCount: detail.works.count), selected: tab == item, horizontalPadding: 12, verticalPadding: 8) {
                        tab = item
                    }
                }
            }
        }
    }


    private func tabTitle(_ item: JavActorTab, worksCount: Int) -> String {
        switch item {
        case .films: return "\(item.title) (\(worksCount))"
        default: return item.title
        }
    }

    @ViewBuilder
    private func tabContent(_ detail: JavActorDetailData, proxy: ScrollViewProxy) -> some View {
        switch tab {
        case .films:
            if sortedWorks.isEmpty {
                JavRankingStateView(icon: "film", title: "暂无收录作品", message: "该女优当前没有可展示的作品。")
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
                    totalPages: filmsTotalPages,
                    totalCount: sortedWorks.count,
                    pageSize: pageSize,
                    scrollProxy: proxy,
                    scrollAnchorID: "jav-actor-works-top"
                )
            }
        case .stories:
            storiesContent(detail)
        case .reviews:
            reviewsContent(detail)
        }
    }

    @ViewBuilder
    private func storiesContent(_ detail: JavActorDetailData) -> some View {
        if detail.guides.isEmpty && detail.trivia.isEmpty && detail.timeline.isEmpty {
            JavRankingStateView(icon: "sparkles", title: "暂未收录星路资料", message: "站点尚未为该女优提供必看指南、逸闻或时间线。")
        } else {
            VStack(alignment: .leading, spacing: Space.lg) {
                if !detail.guides.isEmpty {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("入坑与必看代表作")
                            .momScaledFont(18, weight: .bold, maxScale: 1.6)
                            .foregroundStyle(.primary)
                        ForEach(detail.guides) { guide in
                            JavActorGuideCard(guide: guide, zoomNamespace: zoomNamespace)
                        }
                    }
                }
                if !detail.trivia.isEmpty {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("圈内逸闻与八卦")
                            .momScaledFont(18, weight: .bold, maxScale: 1.6)
                            .foregroundStyle(.primary)
                        ForEach(detail.trivia) { item in
                            GlassCard(radius: Radius.row, padding: Space.md) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.title)
                                        .momScaledFont(15, weight: .bold, maxScale: 1.5)
                                        .foregroundStyle(.primary)
                                    Text(item.content)
                                        .momScaledFont(13.5, weight: .regular, maxScale: 1.7)
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if !item.sourceLabel.isEmpty || !item.sourceURL.isEmpty {
                                        if let url = URL(string: item.sourceURL), item.sourceURL.hasPrefix("http") {
                                            Link(destination: url) {
                                                HStack(spacing: 4) {
                                                    Text(item.sourceLabel.isEmpty ? "查看来源" : "来源：\(item.sourceLabel)")
                                                        .momScaledFont(12, weight: .semibold, maxScale: 1.4)
                                                    Image(systemName: "arrow.up.right")
                                                        .font(.caption2.weight(.bold))
                                                }
                                                .foregroundStyle(Brand.accentText)
                                                .padding(.vertical, 3)
                                            }
                                            .buttonStyle(JavPressStyle(scale: 0.96))
                                        } else if !item.sourceLabel.isEmpty {
                                            Text("来源：\(item.sourceLabel)")
                                                .momScaledFont(12, weight: .medium)
                                                .foregroundStyle(TextColor.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if !detail.timeline.isEmpty {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("星路时间线")
                            .momScaledFont(18, weight: .bold, maxScale: 1.6)
                            .foregroundStyle(.primary)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(detail.timeline.enumerated()), id: \.offset) { index, event in
                                HStack(alignment: .top, spacing: Space.sm) {
                                    VStack(spacing: 0) {
                                        Circle()
                                            .fill(Brand.accent)
                                            .frame(width: 9, height: 9)
                                            .padding(.top, 4)
                                        if index < detail.timeline.count - 1 {
                                            Rectangle()
                                                .fill(Color.primary.opacity(0.14))
                                                .frame(width: 1.5)
                                                .frame(maxHeight: .infinity)
                                        }
                                    }
                                    .frame(width: 12)
                                    VStack(alignment: .leading, spacing: 3) {
                                        if !event.date.isEmpty {
                                            Text(event.date)
                                                .momScaledFont(12, weight: .semibold)
                                                .foregroundStyle(Brand.accentText)
                                        }
                                        Text(event.event)
                                            .momScaledFont(13.5, weight: .regular, maxScale: 1.7)
                                            .foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .padding(.bottom, Space.sm)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func reviewsContent(_ detail: JavActorDetailData) -> some View {
        VStack(spacing: Space.sm) {
            JavRankingStateView(
                icon: "text.bubble",
                title: "暂无影星评价，成为第一个评价的人吧！",
                message: "站点的社区短评在页面打开后动态加载，当前接口未随 HTML 提供评价内容；原生页不编造评价数据。"
            )
            if let url = URL(string: "https://javranking.cc/zh-hans/actors/\(slug)/#reviews") {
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

private struct JavActorGuideCard: View {
    let guide: JavActorGuide
    let zoomNamespace: Namespace.ID?

    private var placeholderVideo: JavRankingVideo? {
        guard let videoId = guide.videoId else { return nil }
        return JavRankingVideo(
            videoId: videoId,
            code: guide.code,
            title: guide.code.isEmpty ? "代表作" : guide.code,
            score: nil,
            coverUrl: guide.coverURL,
            releaseDate: nil,
            actorLinks: nil,
            scope: nil
        )
    }

    var body: some View {
        Group {
            if let video = placeholderVideo {
                NavigationLink(destination: JavRankingDetailLink(video: video, namespace: zoomNamespace)) {
                    cardBody
                }
                .buttonStyle(JavPressStyle(scale: 0.97))
            } else {
                cardBody
            }
        }
    }

    private var cardBody: some View {
        GlassCard(radius: Radius.row, padding: Space.sm) {
            HStack(alignment: .top, spacing: Space.sm) {
                JavCoverImage(urlString: guide.coverURL, source: .javranking, contentMode: .fill)
                    .frame(width: 74, height: 104)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if !guide.badge.isEmpty {
                            JavRankingBadge(text: guide.badge, foreground: Brand.accentText, background: Brand.accent.opacity(0.10))
                        }
                        if !guide.code.isEmpty {
                            Text(guide.code)
                                .momScaledFont(12.5, weight: .bold)
                                .foregroundStyle(.primary)
                        }
                    }
                    Text(guide.reason)
                        .momScaledFont(13.5, weight: .regular, maxScale: 1.65)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }
}