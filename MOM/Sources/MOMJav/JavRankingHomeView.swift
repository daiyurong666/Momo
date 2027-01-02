import SwiftUI
import MOMDesign
import MOMGate

@MainActor
final class JavRankingHomeModel: ObservableObject {
    @Published var data: JavRankingHomeData?
    @Published var isLoading = false
    @Published var errorMessage: String?

    private var generation = UUID()
    private var lastLoadedAt: Date?

    /// 切换 MOM-Cloud 开关时清空首页数据并立即按新模式重新加载。
    func resetAndReload() async {
        generation = UUID()
        data = nil
        lastLoadedAt = nil
        errorMessage = nil
        isLoading = false
        await load(forceRefresh: true)
    }

    func load(forceRefresh: Bool = false) async {
        if !forceRefresh, let last = lastLoadedAt, data != nil, Date().timeIntervalSince(last) < 120 {
            return
        }
        let token = UUID()
        generation = token
        if data == nil { isLoading = true }
        errorMessage = nil
        do {
            let result = try await JavRankingSiteService.shared.loadHome(forceRefresh: forceRefresh)
            guard generation == token, !Task.isCancelled else { return }
            data = result
            lastLoadedAt = Date()
            isLoading = false
            var covers: [String] = []
            for section in result.sections { covers.append(contentsOf: section.videos.compactMap(\.coverUrl)) }
            covers.append(contentsOf: result.rankingLinks.map(\.coverURL))
            JavImageLoader.shared.prefetch(covers, source: .javranking, concurrency: 8)
            MOMRuntimeLog.log("[Jav] JavRanking 首页已加载 sections=\(result.sections.count) rankings=\(result.rankingLinks.count) actors=\(result.actorPreviews.count)")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            isLoading = false
            if data == nil {
                errorMessage = error.localizedDescription
            }
            MOMRuntimeLog.log("[Jav] JavRanking 首页加载失败 error=\(error.localizedDescription)")
        }
    }
}

struct JavRankingHomeContent: View {
    @ObservedObject var model: JavRankingHomeModel
    let zoomNamespace: Namespace.ID?

    var body: some View {
        if let data = model.data {
            VStack(alignment: .leading, spacing: Space.lg) {
                if let errorMessage = model.errorMessage {
                    inlineNotice(errorMessage)
                }
                quickEntriesGrid
                if data.sections.isEmpty && data.rankingLinks.isEmpty && data.actorPreviews.isEmpty {
                    JavRankingStateView(
                        icon: "square.grid.2x2",
                        title: "首页暂无内容",
                        message: "站点首页没有返回可展示的栏目，可下拉刷新重试。"
                    )
                }
                ForEach(data.sections) { section in
                    if section.id == "random" {
                        JavRankingRandomSectionView(section: section, zoomNamespace: zoomNamespace)
                    } else {
                        standardSection(section)
                    }
                }
                if !data.rankingLinks.isEmpty {
                    JavRankingHomeRankingStrip(links: data.rankingLinks, zoomNamespace: zoomNamespace)
                }
                if !data.actorPreviews.isEmpty {
                    JavRankingHomeActorStrip(actors: data.actorPreviews, zoomNamespace: zoomNamespace)
                }
            }
            .padding(.horizontal, Space.margin)
            .padding(.top, Space.xs)
        } else if let errorMessage = model.errorMessage {
            JavRankingStateView(
                icon: "wifi.exclamationmark",
                title: "JavRanking 加载失败",
                message: errorMessage,
                retryTitle: "重新加载",
                retry: { Task { await model.load(forceRefresh: true) } }
            )
        } else {
            JavRankingLoadingView(title: "正在加载 JavRanking 首页…")
        }
    }

    private func inlineNotice(_ message: String) -> some View {
        HStack(alignment: .top, spacing: Space.xs) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(StateColor.warning)
            Text(message)
                .momScaledFont(12.5, weight: .regular)
                .foregroundStyle(TextColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Space.sm)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
    }

    private struct QuickEntry {
        let title: String
        let icon: String
        let zoomKey: String
        let route: JavRankingRoute
    }

    private var quickEntryItems: [QuickEntry] {
        [
            QuickEntry(title: "全部榜单", icon: "trophy", zoomKey: "rankings", route: .rankings),
            QuickEntry(title: "精选专栏", icon: "star.square.on.square", zoomKey: "curated", route: .curated),
            QuickEntry(title: "神作榜", icon: "crown", zoomKey: "awarded", route: .awardedVideos(region: "jav")),
            QuickEntry(title: "女优榜", icon: "person.2", zoomKey: "actors", route: .actors(region: "jav")),
            QuickEntry(title: "4K 专区", icon: "4k.tv", zoomKey: "uhd", route: .uhd),
            QuickEntry(title: "片商榜", icon: "building.2", zoomKey: "makers", route: .makers(region: "jav")),
        ]
    }

    private var quickEntriesGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.xs), count: 3), spacing: Space.xs) {
            ForEach(quickEntryItems, id: \.title) { entry in
                let sourceID = "javrank-quick-\(entry.zoomKey)"
                NavigationLink(destination: JavRankingRouteView(route: entry.route, zoomNamespace: zoomNamespace, zoomID: sourceID)) {
                    VStack(spacing: 5) {
                        Image(systemName: entry.icon)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                            .frame(height: 18)
                        Text(entry.title)
                            .momScaledFont(11.5, weight: .semibold, maxScale: 1.4)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            .stroke(Color.primary.opacity(0.07), lineWidth: 0.5)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .javRankingZoomSource(id: sourceID, namespace: zoomNamespace, cornerRadius: Radius.control)
                }
                .buttonStyle(JavPressStyle(scale: 0.95))
                .accessibilityLabel(entry.title)
            }
        }
    }

    @ViewBuilder
    private func standardSection(_ section: JavRankingHomeSection) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            JavRankingSectionHeader(
                title: section.title,
                moreHref: section.moreHref,
                zoomNamespace: zoomNamespace,
                zoomSourceID: "javrank-section-more-\(section.id)"
            )
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm)], alignment: .leading, spacing: Space.md) {
                ForEach(section.videos) { video in
                    JavRankingVideoCard(video: video, zoomNamespace: zoomNamespace)
                }
            }
        }
    }
}

// MARK: - 首页随机推荐栏目

private struct JavRankingRandomSectionView: View {
    let section: JavRankingHomeSection
    let zoomNamespace: Namespace.ID?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var currentVideos: [JavRankingVideo] = []

    private var pool: [JavRankingVideo] {
        let source = section.shufflePool?.isEmpty == false ? (section.shufflePool ?? []) : section.videos
        return source
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(section.title)
                    .momScaledFont(19, weight: .bold, maxScale: 1.8)
                    .foregroundStyle(.primary)
                Spacer(minLength: Space.xs)
                Button {
                    shuffleNext()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.footnote.weight(.semibold))
                        Text("换一批")
                            .momScaledFont(13.5, weight: .semibold)
                    }
                    .foregroundStyle(Brand.accentText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .modifier(JavGlassCapsule())
                }
                .buttonStyle(JavPressStyle(scale: 0.94))
                .accessibilityLabel("随机换一批推荐")
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm)], alignment: .leading, spacing: Space.md) {
                ForEach(currentVideos) { video in
                    JavRankingVideoCard(video: video, zoomNamespace: zoomNamespace)
                }
            }
        }
        .onAppear {
            if currentVideos.isEmpty { currentVideos = section.videos }
        }
    }

    private func shuffleNext() {
        let all = pool
        guard !all.isEmpty else { return }
        var next: [JavRankingVideo] = all.shuffled()
        if all.count > 8 {
            let visible = Set(currentVideos.map(\.displayIdentity))
            let fresh = next.filter { !visible.contains($0.displayIdentity) }
            if fresh.count >= 8 { next = fresh }
        }
        let slice = Array(next.prefix(8))
        if reduceMotion {
            currentVideos = slice
        } else {
            withAnimation(Motion.contentFade) { currentVideos = slice }
        }
    }
}

// MARK: - 首页榜单入口条

private struct JavRankingHomeRankingStrip: View {
    let links: [JavRankingHomeRankingLink]
    let zoomNamespace: Namespace.ID?

    private let columns = [
        GridItem(.flexible(), spacing: Space.sm),
        GridItem(.flexible(), spacing: Space.sm),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            JavRankingSectionHeader(
                title: "浏览全部排行榜",
                moreHref: "/zh-hans/rankings/",
                zoomNamespace: zoomNamespace,
                zoomSourceID: "javrank-rankings-more"
            )
            LazyVGrid(columns: columns, alignment: .leading, spacing: Space.md) {
                ForEach(links) { link in
                    if let route = JavRankingRoute.from(href: "/zh-hans/rankings/\(link.slug)/") {
                        let sourceID = "javrank-strip-\(link.slug)"
                        NavigationLink(destination: JavRankingRouteView(route: route, zoomNamespace: zoomNamespace, zoomID: sourceID)) {
                            VStack(alignment: .leading, spacing: 7) {
                                JavCoverImage(
                                    urlString: link.coverURL,
                                    source: .javranking,
                                    contentMode: .fit,
                                    adaptsToOriginalAspect: true,
                                    fallbackAspectRatio: JavRankingCoverAspect.ratio
                                )
                                .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                                }
                                if let badge = link.badge, !badge.isEmpty {
                                    JavRankingBadge(text: badge, foreground: Brand.onAccent, background: Brand.accent)
                                }
                                Text(link.title)
                                    .momScaledFont(13.5, weight: .semibold, maxScale: 1.6)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .javRankingZoomSource(id: sourceID, namespace: zoomNamespace, cornerRadius: Radius.control)
                        }
                        .buttonStyle(JavPressStyle(scale: 0.96))
                    }
                }
            }
        }
    }
}

// MARK: - 首页女优战力预览

private struct JavRankingHomeActorStrip: View {
    let actors: [JavRankingHomeActorPreview]
    let zoomNamespace: Namespace.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            JavRankingSectionHeader(
                title: "女优战力总榜",
                subtitle: "按奖项积分与代表作综合排序",
                moreHref: "/zh-hans/most-awarded-actors/",
                zoomNamespace: zoomNamespace,
                zoomSourceID: "javrank-actors-more"
            )
            VStack(spacing: Space.sm) {
                ForEach(actors) { actor in
                    GlassCard(radius: Radius.row, padding: Space.sm) {
                        VStack(alignment: .leading, spacing: Space.sm) {
                            NavigationLink(destination: JavActorDetailView(slug: actor.slug, name: actor.name, zoomNamespace: zoomNamespace)) {
                                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                                    Text(actor.name)
                                        .momScaledFont(16.5, weight: .bold, maxScale: 1.6)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: Space.xs)
                                    if !actor.score.isEmpty {
                                        Text("\(actor.score) 分")
                                            .momScaledFont(13, weight: .bold)
                                            .foregroundStyle(Brand.accentText)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(TextColor.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(JavPressStyle(scale: 0.98))
                            if !actor.specs.isEmpty {
                                Text(actor.specs)
                                    .momScaledFont(12.5, weight: .medium)
                                    .foregroundStyle(TextColor.secondary)
                                    .lineLimit(1)
                            }
                            if !actor.videos.isEmpty {
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.xs), count: 4), spacing: Space.xs) {
                                    ForEach(actor.videos) { video in
                                        NavigationLink(destination: JavRankingDetailLink(video: video, namespace: zoomNamespace)) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                JavCoverImage(
                                                    urlString: video.coverUrl ?? "",
                                                    source: .javranking,
                                                    contentMode: .fit,
                                                    adaptsToOriginalAspect: true,
                                                    fallbackAspectRatio: JavRankingCoverAspect.ratio
                                                )
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                if let code = video.code, !code.isEmpty {
                                                    Text(code)
                                                        .momScaledFont(11, weight: .bold, maxScale: 1.3)
                                                        .foregroundStyle(TextColor.secondary)
                                                        .lineLimit(1)
                                                        .frame(maxWidth: .infinity, alignment: .leading)
                                                }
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
}

extension JavRankingVideo {
    var displayIdentity: String {
        if let videoId { return "id-\(videoId)" }
        return "\(code ?? "")|\(title)"
    }
}