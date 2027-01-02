import SwiftUI
import MOMDesign
import MOMGate

enum JavCollectionSort: String, CaseIterable, Identifiable {
    case rank
    case newest
    case oldest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rank: return "排名优先"
        case .newest: return "最新发行"
        case .oldest: return "最早发行"
        }
    }
}

@MainActor
final class JavRankingCollectionModel: ObservableObject {
    @Published var collection: JavCollectionData?
    @Published var isLoading = false
    @Published var errorMessage: String?

    private var generation = UUID()

    func load(slug: String, isCurated: Bool, forceRefresh: Bool = false) async {
        if !forceRefresh, collection != nil { return }
        let token = UUID()
        generation = token
        if collection == nil { isLoading = true }
        errorMessage = nil
        do {
            let result = try await JavRankingSiteService.shared.loadCollection(slug: slug, isCurated: isCurated, forceRefresh: forceRefresh)
            guard generation == token, !Task.isCancelled else { return }
            collection = result
            isLoading = false
            JavImageLoader.shared.prefetch(result.items.compactMap(\.coverUrl), source: .javranking, concurrency: 10)
            MOMRuntimeLog.log("[Jav] 合集已加载 slug=\(slug) curated=\(isCurated) count=\(result.items.count)")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            isLoading = false
            if collection == nil { errorMessage = error.localizedDescription }
            MOMRuntimeLog.log("[Jav] 合集加载失败 slug=\(slug) error=\(error.localizedDescription)")
        }
    }
}

struct JavRankingCollectionView: View {
    let slug: String
    let isCurated: Bool
    let fallbackTitle: String?
    let zoomNamespace: Namespace.ID?

    @StateObject private var model = JavRankingCollectionModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sort: JavCollectionSort = .rank
    @State private var page = 1

    private let pageSize = 20

    private var sortedItems: [JavRankingVideo] {
        let items = model.collection?.items ?? []
        let order = Dictionary(items.enumerated().map { ($0.element.displayIdentity, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return items.sorted { lhs, rhs in
            switch sort {
            case .rank:
                let lr = lhs.rank ?? Int.max
                let rr = rhs.rank ?? Int.max
                if lr != rr { return lr < rr }
                let lo = order[lhs.displayIdentity] ?? 0
                let ro = order[rhs.displayIdentity] ?? 0
                return lo < ro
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
        max(1, Int(ceil(Double(sortedItems.count) / Double(pageSize))))
    }

    private var pagedItems: [JavRankingVideo] {
        let safePage = min(max(1, page), totalPages)
        let start = (safePage - 1) * pageSize
        guard start < sortedItems.count else { return [] }
        return Array(sortedItems[start..<min(start + pageSize, sortedItems.count)])
    }

    private var titleText: String {
        guard let collection = model.collection, !collection.title.isEmpty else {
            return fallbackTitle ?? (isCurated ? "精选专栏" : "榜单")
        }
        return collection.title
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack {
                DynamicBackground().ignoresSafeArea()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.md) {
                        Color.clear.frame(height: 0).id("jav-ranking-top")
                        if let collection = model.collection {
                            header(collection)
                            sortBar
                            if pagedItems.isEmpty {
                                JavRankingStateView(
                                    icon: "film",
                                    title: "暂无收录作品",
                                    message: "该榜单当前没有可展示的作品。"
                                )
                            } else {
                                grid
                                JavRankingPagination(
                                    page: $page,
                                    totalPages: totalPages,
                                    totalCount: sortedItems.count,
                                    pageSize: pageSize,
                                    scrollProxy: proxy,
                                    scrollAnchorID: "jav-ranking-top"
                                )
                            }
                        } else if let errorMessage = model.errorMessage {
                            JavRankingStateView(
                                icon: "wifi.exclamationmark",
                                title: "内容加载失败",
                                message: errorMessage,
                                retryTitle: "重新加载",
                                retry: { Task { await model.load(slug: slug, isCurated: isCurated, forceRefresh: true) } }
                            )
                        } else {
                            JavRankingLoadingView(title: "正在载入作品列表…")
                        }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.bottom, Space.xxl)
                }
                .refreshable {
                    await model.load(slug: slug, isCurated: isCurated, forceRefresh: true)
                    page = 1
                }
            }
        }
        .navigationTitle(titleText)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.load(slug: slug, isCurated: isCurated)
        }
    }

    private func header(_ collection: JavCollectionData) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            if (collection.badge?.isEmpty == false) || collection.isCurated {
                HStack(spacing: 6) {
                    if let badge = collection.badge, !badge.isEmpty {
                        JavRankingBadge(
                            text: badge,
                            foreground: Brand.accentText,
                            background: Brand.accent.opacity(0.10),
                            border: Brand.accent.opacity(0.18)
                        )
                    }
                    if collection.isCurated {
                        JavRankingBadge(text: "精选专栏", foreground: TextColor.secondary, background: Color.primary.opacity(0.06))
                    }
                }
            }
            Text(titleText)
                .momScaledFont(25, weight: .black, maxScale: 1.65)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text("共 \(collection.items.count) 部作品 · 每页 \(pageSize) 部 · 本地排序分页")
                .momScaledFont(12.5, weight: .medium)
                .foregroundStyle(TextColor.secondary)
        }
        .padding(.top, Space.xs)
    }

    private var sortBar: some View {
        HStack(spacing: Space.xs) {
            ForEach(JavCollectionSort.allCases) { option in
                JavRankingFilterChip(title: option.title, selected: sort == option, horizontalPadding: 11, verticalPadding: 7) {
                    guard sort != option else { return }
                    sort = option
                    page = 1
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm)], alignment: .leading, spacing: Space.md) {
            ForEach(pagedItems) { video in
                JavRankingVideoCard(video: video, rank: video.rank, zoomNamespace: zoomNamespace)
            }
        }
    }
}

// MARK: - 精选专栏列表

@MainActor
final class JavCuratedListModel: ObservableObject {
    @Published var cards: [JavCuratedCard] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    private var loaded = false

    func load(forceRefresh: Bool = false) async {
        if !forceRefresh, loaded { return }
        if cards.isEmpty { isLoading = true }
        errorMessage = nil
        do {
            let result = try await JavRankingSiteService.shared.loadCuratedCards(forceRefresh: forceRefresh)
            cards = result
            loaded = true
            isLoading = false
            var covers: [String] = []
            for card in result {
                covers.append(card.heroURL)
                covers.append(card.ambientURL)
            }
            JavImageLoader.shared.prefetch(covers, source: .javranking, concurrency: 8)
            MOMRuntimeLog.log("[Jav] 精选专栏已加载 count=\(result.count)")
        } catch is CancellationError {
            return
        } catch {
            isLoading = false
            if cards.isEmpty { errorMessage = error.localizedDescription }
            MOMRuntimeLog.log("[Jav] 精选专栏加载失败 error=\(error.localizedDescription)")
        }
    }
}

struct JavCuratedListView: View {
    let zoomNamespace: Namespace.ID?

    @StateObject private var model = JavCuratedListModel()

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.md) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("精选专栏")
                            .momScaledFont(27, weight: .black, maxScale: 1.6)
                            .foregroundStyle(.primary)
                        Text("按主题与演员整理的策展片单，进入即可本地排序与分页")
                            .momScaledFont(13, weight: .regular)
                            .foregroundStyle(TextColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, Space.xs)

                    if model.isLoading && model.cards.isEmpty {
                        JavRankingLoadingView(title: "正在载入精选专栏…")
                    } else if model.cards.isEmpty, let errorMessage = model.errorMessage {
                        JavRankingStateView(
                            icon: "wifi.exclamationmark",
                            title: "精选专栏加载失败",
                            message: errorMessage,
                            retryTitle: "重新加载",
                            retry: { Task { await model.load(forceRefresh: true) } }
                        )
                    } else if model.cards.isEmpty {
                        JavRankingStateView(icon: "star.square.on.square", title: "暂无专栏", message: "站点当前没有可展示的精选专栏。")
                    } else {
                        ForEach(model.cards) { card in
                            if let route = JavRankingRoute.from(href: "/zh-hans/curated/\(card.slug)/") {
                                let sourceID = "javrank-curated-\(card.slug)"
                                NavigationLink(destination: JavRankingRouteView(route: route, zoomNamespace: zoomNamespace, zoomID: sourceID)) {
                                    JavCuratedCardView(card: card)
                                        .javRankingZoomSource(id: sourceID, namespace: zoomNamespace, cornerRadius: Radius.card)
                                }
                                .buttonStyle(JavPressStyle(scale: 0.97))
                                .accessibilityLabel("\(card.subtitle) \(card.title)")
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.bottom, Space.xxl)
            }
            .refreshable { await model.load(forceRefresh: true) }
        }
        .navigationTitle("精选专栏")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load() }
    }
}

private struct JavCuratedCardView: View {
    let card: JavCuratedCard

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            JavCoverImage(urlString: card.heroURL, source: .javranking, contentMode: .fill)
                .frame(maxWidth: .infinity)
                .frame(height: 214)
                .clipped()
            LinearGradient(
                colors: [Color.black.opacity(0.06), Color.black.opacity(0.36), Color.black.opacity(0.90)],
                startPoint: .top,
                endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: 7) {
                if !card.subtitle.isEmpty {
                    JavRankingBadge(text: card.subtitle, foreground: Brand.onAccent, background: Brand.accent)
                }
                Spacer(minLength: 0)
                Text(card.title)
                    .momScaledFont(20, weight: .black, maxScale: 1.55)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !card.codes.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(card.codes.prefix(3).enumerated()), id: \.offset) { _, item in
                            HStack(spacing: 4) {
                                Text("\(item.0)")
                                    .momScaledFont(11, weight: .black, maxScale: 1.3)
                                    .foregroundStyle(Brand.accentText)
                                Text(item.1)
                                    .momScaledFont(11, weight: .semibold, maxScale: 1.3)
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.50), in: Capsule())
                        }
                    }
                }
            }
            .padding(Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 214)
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
        }
        .shadow(color: Color.black.opacity(0.15), radius: 10, x: 0, y: 4)
    }
}