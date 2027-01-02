import SwiftUI
import MOMDesign
import MOMGate

@MainActor
final class JavUHDZoneModel: ObservableObject {
    @Published var pageData: JavUHDZonePage?
    @Published var isLoading = false
    @Published var errorMessage: String?
    private var generation = UUID()
    private var loadedPage = 0

    func load(page: Int, forceRefresh: Bool = false) async {
        let target = max(1, page)
        if !forceRefresh, loadedPage == target, pageData != nil { return }
        let token = UUID()
        generation = token
        if pageData?.page != target { pageData = nil }
        isLoading = true
        errorMessage = nil
        do {
            let result = try await JavRankingSiteService.shared.loadUHDZone(page: target, forceRefresh: forceRefresh)
            guard generation == token, !Task.isCancelled else { return }
            pageData = result
            loadedPage = target
            isLoading = false
            JavImageLoader.shared.prefetch(result.videos.compactMap(\.coverUrl), source: .javranking, concurrency: 10)
            MOMRuntimeLog.log("[Jav] 4K 专区已加载 page=\(target) videos=\(result.videos.count) total=\(result.total)")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            isLoading = false
            if pageData == nil { errorMessage = error.localizedDescription }
            MOMRuntimeLog.log("[Jav] 4K 专区加载失败 page=\(target) error=\(error.localizedDescription)")
        }
    }
}

struct JavUHDZoneView: View {
    let zoomNamespace: Namespace.ID?

    @StateObject private var model = JavUHDZoneModel()
    @State private var page = 1

    private let pageSize = 20

    private var totalPages: Int {
        max(1, model.pageData?.totalPages ?? 1)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack {
                DynamicBackground().ignoresSafeArea()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.md) {
                        Color.clear.frame(height: 0).id("jav-ranking-top")
                        header
                        content(proxy: proxy)
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.bottom, Space.xxl)
                }
                .refreshable {
                    await model.load(page: page, forceRefresh: true)
                }
            }
        }
        .navigationTitle("4K 超清专区")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: page) {
            await model.load(page: page)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.xs) {
                Text("4K 超清专区")
                    .momScaledFont(27, weight: .black, maxScale: 1.6)
                    .foregroundStyle(.primary)
                JavRankingBadge(text: "4K", foreground: Brand.onAccent, background: Brand.accent)
            }
            Text("收录全站经过时长与码率清洗核验的真 4K / 2160p 下载资源作品，涵盖有码、无码、FC2 与 LTX 重制版本。当前按全站综合战力排序。")
                .momScaledFont(13, weight: .regular)
                .foregroundStyle(TextColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let data = model.pageData {
                Text("共 \(data.total) 部 4K 作品 · 每页 \(data.pageSize) 部 · 共 \(data.totalPages) 页")
                    .momScaledFont(12.5, weight: .semibold)
                    .foregroundStyle(TextColor.secondary)
                    .padding(.top, 2)
            }
        }
        .padding(.top, Space.xs)
    }

    @ViewBuilder
    private func content(proxy: ScrollViewProxy) -> some View {
        if model.pageData == nil && model.isLoading {
            JavRankingLoadingView(title: "正在载入 4K 专区第 \(page) 页…")
        } else if model.pageData == nil, let errorMessage = model.errorMessage {
            JavRankingStateView(
                icon: "wifi.exclamationmark",
                title: "4K 专区加载失败",
                message: errorMessage,
                retryTitle: "重新加载",
                retry: { Task { await model.load(page: page, forceRefresh: true) } }
            )
        } else if let data = model.pageData, data.videos.isEmpty {
            JavRankingStateView(icon: "4k.tv", title: "本页暂无作品", message: "4K 专区当前页没有返回作品，可返回上一页或刷新重试。")
        } else if let data = model.pageData {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm)], alignment: .leading, spacing: Space.md) {
                ForEach(data.videos) { video in
                    JavRankingVideoCard(video: video, zoomNamespace: zoomNamespace)
                }
            }
            JavRankingPagination(
                page: $page,
                totalPages: max(data.totalPages, totalPages),
                totalCount: data.total,
                pageSize: data.pageSize,
                scrollProxy: proxy,
                scrollAnchorID: "jav-ranking-top"
            )
        }
    }
}