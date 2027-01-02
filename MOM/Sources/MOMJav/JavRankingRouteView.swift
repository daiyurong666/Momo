import SwiftUI
import MOMDesign

struct JavRankingRouteView: View {
    let route: JavRankingRoute
    let zoomNamespace: Namespace.ID?
    var zoomID: String? = nil

    var body: some View {
        Group {
            switch route {
            case .rankings:
                JavRankingDirectoryView(zoomNamespace: zoomNamespace)
            case .ranking(let slug):
                JavRankingCollectionView(slug: slug, isCurated: false, fallbackTitle: nil, zoomNamespace: zoomNamespace)
            case .curated:
                JavCuratedListView(zoomNamespace: zoomNamespace)
            case .curatedDetail(let slug):
                JavRankingCollectionView(slug: slug, isCurated: true, fallbackTitle: nil, zoomNamespace: zoomNamespace)
            case .awardedVideos(let region):
                JavMostAwardedVideosView(initialRegion: region, zoomNamespace: zoomNamespace)
            case .actors(let region):
                JavActorRankingView(initialRegion: region, zoomNamespace: zoomNamespace)
            case .actor(let slug):
                JavActorDetailView(slug: slug, name: nil, zoomNamespace: zoomNamespace)
            case .uhd:
                JavUHDZoneView(zoomNamespace: zoomNamespace)
            case .makers(let region):
                JavMakerRankingView(initialRegion: region, zoomNamespace: zoomNamespace)
            case .maker(let slug):
                JavMakerDetailView(slug: slug, name: nil, zoomNamespace: zoomNamespace)
            case .search(let query):
                JavRankingSearchResultsView(initialQuery: query, zoomNamespace: zoomNamespace)
            }
        }
        .modifier(JavRankingRouteZoomModifier(zoomID: zoomID, namespace: zoomNamespace))
    }
}

// MARK: - 搜索模型

/// JavRanking 搜索状态：首页内联搜索与独立搜索路由共用。
/// 每次请求持有独立 requestID，旧请求返回或取消时不会覆盖新关键词的结果。
@MainActor
final class JavRankingSearchModel: ObservableObject {
    @Published var items: [JavItem] = []
    @Published var page = 1
    @Published var hasMore = false
    @Published var isLoading = false
    @Published var errorMessage: String?

    private var activeRequestID = UUID()

    func clear() {
        activeRequestID = UUID()
        items = []
        page = 1
        hasMore = false
        isLoading = false
        errorMessage = nil
    }

    func search(query: String, reset: Bool) async {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            clear()
            return
        }
        let requestID = UUID()
        activeRequestID = requestID
        if reset {
            page = 1
            items = []
            hasMore = false
        }
        isLoading = true
        errorMessage = nil
        let target = reset ? 1 : page + 1
        do {
            let result = try await JavRankingSearchStore.shared.search(query: keyword, page: target)
            guard activeRequestID == requestID, !Task.isCancelled else { return }
            if reset {
                items = result.items
            } else {
                let existing = Set(items.map(\.id))
                items.append(contentsOf: result.items.filter { !existing.contains($0.id) })
            }
            page = result.page
            hasMore = result.hasMore
            isLoading = false
        } catch is CancellationError {
            if activeRequestID == requestID { isLoading = false }
            return
        } catch {
            guard activeRequestID == requestID else { return }
            isLoading = false
            if items.isEmpty { errorMessage = error.localizedDescription }
        }
    }
}

// MARK: - 独立搜索结果页（JavRanking 站内搜索路由）

public struct JavRankingSearchResultsView: View {
    let initialQuery: String
    let zoomNamespace: Namespace.ID?

    @StateObject private var model = JavRankingSearchModel()
    @State private var query: String

    public init(initialQuery: String, zoomNamespace: Namespace.ID?) {
        self.initialQuery = initialQuery
        self.zoomNamespace = zoomNamespace
        self._query = State(initialValue: initialQuery)
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                JavRankingSearchResultsContent(
                    model: model,
                    query: query,
                    zoomNamespace: zoomNamespace
                )
            }
            .momScrollDismissKeyboard()
        }
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "搜索番号/女优/标题"
        )
        .onSubmit(of: .search) {
            Task { await model.search(query: query, reset: true) }
        }
        .onChange(of: query) { newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.clear()
            }
        }
        .navigationTitle("搜索番号/女优/标题")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: initialQuery) {
            if query != initialQuery { query = initialQuery }
            await model.search(query: initialQuery, reset: true)
        }
    }
}

// MARK: - 搜索结果内容（首页内联 / 独立页共用）

struct JavRankingSearchResultsContent: View {
    @ObservedObject var model: JavRankingSearchModel
    let query: String
    let zoomNamespace: Namespace.ID?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Group {
            if model.isLoading && model.items.isEmpty {
                JavRankingLoadingView(title: "正在搜索全站索引（首次下载约 22MB）…")
                    .padding(.top, Space.xl)
            } else if let errorMessage = model.errorMessage, model.items.isEmpty {
                JavRankingStateView(
                    icon: "wifi.exclamationmark",
                    title: "搜索失败",
                    message: errorMessage,
                    retryTitle: "重试",
                    retry: { Task { await model.search(query: trimmedQuery, reset: true) } }
                )
                .padding(.top, Space.xl)
            } else if model.items.isEmpty && !trimmedQuery.isEmpty {
                JavRankingStateView(
                    icon: "magnifyingglass",
                    title: "未找到相关作品",
                    message: "换一个番号或关键词试试。"
                )
                .padding(.top, Space.xl)
            } else if model.items.isEmpty {
                JavRankingStateView(
                    icon: "magnifyingglass",
                    title: "搜索 JavRanking",
                    message: "输入番号、标题或演员名称开始检索。"
                )
                .padding(.top, Space.xl)
            } else {
                LazyVStack(alignment: .leading, spacing: Space.md) {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: Space.sm),
                            GridItem(.flexible(), spacing: Space.sm)
                        ],
                        alignment: .leading,
                        spacing: Space.md
                    ) {
                        ForEach(model.items) { item in
                            JavRankingSearchItemCard(item: item, namespace: zoomNamespace)
                        }
                    }
                    if model.hasMore {
                        Button {
                            Task { await model.search(query: trimmedQuery, reset: false) }
                        } label: {
                            HStack(spacing: Space.xs) {
                                if model.isLoading { ProgressView().controlSize(.small) }
                                Text(model.isLoading ? "加载中…" : "加载更多")
                                    .momScaledFont(14, weight: .semibold)
                            }
                            .foregroundStyle(Brand.accentText)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .modifier(JavGlassCapsule())
                        }
                        .buttonStyle(JavPressStyle(scale: 0.96))
                        .disabled(model.isLoading)
                    }
                }
            }
        }
        .padding(.horizontal, Space.margin)
        .padding(.vertical, Space.md)
    }
}

private struct JavRankingSearchItemCard: View {
    let item: JavItem
    let namespace: Namespace.ID?

    var body: some View {
        NavigationLink(destination: JavDetailView(item: item).modifier(JavRankingZoomModifier(item: item, namespace: namespace))) {
            VStack(alignment: .leading, spacing: 7) {
                JavCoverImage(
                    urlString: item.coverURLString,
                    source: .javranking,
                    contentMode: .fit,
                    adaptsToOriginalAspect: true,
                    fallbackAspectRatio: JavRankingCoverAspect.ratio
                )
                .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                Text(item.displayTitle)
                    .momScaledFont(14, weight: .semibold, maxScale: 1.7)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !item.score.isEmpty {
                    Text("\(item.score) 分")
                        .momScaledFont(11.5, weight: .medium)
                        .foregroundStyle(TextColor.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(JavPressStyle(scale: 0.97))
    }
}