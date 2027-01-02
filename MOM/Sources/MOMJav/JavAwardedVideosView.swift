import SwiftUI
import MOMDesign
import MOMGate

@MainActor
final class JavMostAwardedModel: ObservableObject {
    @Published var region = "jav"
    @Published var data: JavMostAwardedVideosData?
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
            let result = try await JavRankingSiteService.shared.loadMostAwardedVideos(region: region, forceRefresh: forceRefresh)
            guard generation == token, !Task.isCancelled else { return }
            data = result
            loadedRegion = region
            isLoading = false
            JavImageLoader.shared.prefetch(result.videos.compactMap(\.coverUrl), source: .javranking, concurrency: 10)
            MOMRuntimeLog.log("[Jav] 神作榜已加载 region=\(region) total=\(result.total) loaded=\(result.videos.count)")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            isLoading = false
            if data == nil { errorMessage = error.localizedDescription }
            MOMRuntimeLog.log("[Jav] 神作榜加载失败 region=\(region) error=\(error.localizedDescription)")
        }
    }
}

struct JavMostAwardedVideosView: View {
    let initialRegion: String
    let zoomNamespace: Namespace.ID?

    @StateObject private var model = JavMostAwardedModel()
    @State private var region = "jav"
    @State private var page = 1

    private let pageSize = 20

    init(initialRegion: String = "jav", zoomNamespace: Namespace.ID? = nil) {
        self.initialRegion = initialRegion == "western" ? "western" : "jav"
        self.zoomNamespace = zoomNamespace
        _region = State(initialValue: initialRegion == "western" ? "western" : "jav")
    }

    private var totalCount: Int {
        max(model.data?.total ?? 0, model.data?.videos.count ?? 0)
    }

    private var totalPages: Int {
        max(1, Int(ceil(Double(max(model.data?.videos.count ?? 0, 1)) / Double(pageSize))))
    }

    private var pagedVideos: [JavRankingVideo] {
        guard let videos = model.data?.videos else { return [] }
        let safePage = min(max(1, page), max(1, Int(ceil(Double(videos.count) / Double(pageSize)))))
        let start = (safePage - 1) * pageSize
        guard start < videos.count else { return [] }
        return Array(videos[start..<min(start + pageSize, videos.count)])
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack {
                DynamicBackground().ignoresSafeArea()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.md) {
                        Color.clear.frame(height: 0).id("jav-ranking-top")
                        header
                        regionTabs
                        if model.data == nil && model.isLoading {
                            JavRankingLoadingView(title: "正在载入神作榜…")
                        } else if model.data == nil, let errorMessage = model.errorMessage {
                            JavRankingStateView(
                                icon: "wifi.exclamationmark",
                                title: "神作榜加载失败",
                                message: errorMessage,
                                retryTitle: "重新加载",
                                retry: { Task { await model.load(region: region, forceRefresh: true) } }
                            )
                        } else if pagedVideos.isEmpty {
                            JavRankingStateView(icon: "crown", title: "暂无神作", message: "当前榜单没有返回作品数据。")
                        } else {
                            HStack(alignment: .firstTextBaseline) {
                                Text("第 \(min(max(1, page), totalPages)) / \(totalPages) 页")
                                    .momScaledFont(12.5, weight: .medium)
                                    .foregroundStyle(TextColor.secondary)
                                Spacer(minLength: 0)
                                Text("共 \(model.data?.videos.count ?? 0) 部上榜作品")
                                    .momScaledFont(12.5, weight: .medium)
                                    .foregroundStyle(TextColor.secondary)
                            }
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm)], alignment: .leading, spacing: Space.md) {
                                ForEach(pagedVideos) { video in
                                    JavRankingVideoCard(
                                        video: video,
                                        rank: model.data?.videos.firstIndex(where: { $0.id == video.id }).map { $0 + 1 },
                                        zoomNamespace: zoomNamespace
                                    )
                                }
                            }
                            JavRankingPagination(
                                page: $page,
                                totalPages: totalPages,
                                totalCount: model.data?.videos.count ?? 0,
                                pageSize: pageSize,
                                scrollProxy: proxy,
                                scrollAnchorID: "jav-ranking-top"
                            )
                        }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.bottom, Space.xxl)
                }
                .refreshable {
                    await model.load(region: region, forceRefresh: true)
                }
            }
        }
        .navigationTitle("神作榜")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: region) {
            page = 1
            await model.load(region: region)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("神作榜")
                .momScaledFont(27, weight: .black, maxScale: 1.6)
                .foregroundStyle(.primary)
            Text("按全站累计奖项积分排序的千部神作，含日本 JAV 与欧美 Western")
                .momScaledFont(13, weight: .regular)
                .foregroundStyle(TextColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Space.xs)
    }

    private var regionTabs: some View {
        HStack(spacing: Space.xs) {
            JavRankingFilterChip(title: "日本 JAV", selected: region == "jav", horizontalPadding: 13, verticalPadding: 8) {
                region = "jav"
            }
            JavRankingFilterChip(title: "欧美 Western", selected: region == "western", horizontalPadding: 13, verticalPadding: 8) {
                region = "western"
            }
            Spacer(minLength: 0)
        }
    }

    }